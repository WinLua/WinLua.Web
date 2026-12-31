-- HTTP/1.1, one request per connection. All socket operations yield to cqueues-n.
local facade = require "web.http1_socket"
local cq = require "cqueues"
local socket = require "cqueues.socket"
local http = require "http.h1_connection"
local headers = require "http.headers"
local origin = require "web.origin"
local M = {}

local function integer(value, low, high, name)
    assert(math.type(value) == "integer" and value >= low and value <= high, "invalid " .. name)
    return value
end

local function response_for(stream, timeout, method)
    local response = {started = false, finished = false}
    local function begin(status, fields, length)
        assert(not response.started, "response already started")
        integer(status, 200, 599, "status")
        local h = headers.new()
        h:append(":status", tostring(status))
        h:append("connection", "close")
        local seen = {connection = true, ["content-length"] = true, ["transfer-encoding"] = true}
        for field, value in pairs(fields or {}) do
            assert(type(field) == "string" and field:match("^[%w!#$%%&'*+.^_`|~-]+$"), "invalid header name")
            local name = field:lower()
            assert(not seen[name], "reserved or duplicate response header")
            if name == "x-content-type-options" then assert(value == "nosniff", "invalid nosniff header") end
            seen[name] = true
            local values = type(value) == "table" and value or {value}
            for _, item in ipairs(values) do
                assert(type(item) == "string" and not item:find("[\r\n%z]"), "invalid header value")
                h:append(name, item)
            end
        end
        if not seen["x-content-type-options"] then h:append("x-content-type-options", "nosniff") end
        local empty = method == "HEAD" or status == 204 or status == 304
        if status ~= 204 and status ~= 304 then
            if length then h:append("content-length", tostring(length))
            elseif stream.peer_version == 1.1 and not empty then h:append("transfer-encoding", "chunked") end
        end
        -- A failed write can have already sent part of the headers.
        response.started = true
        local ok = stream:write_headers(h, empty, timeout)
        if not ok then response.finished = true; return false end
        if empty then response.finished = true end
        return true
    end
    function response:start(status, fields) return begin(status, fields, nil) end
    function response:write(chunk)
        assert(self.started and not self.finished, "response is not writable")
        assert(type(chunk) == "string", "expected string chunk")
        local ok = stream:write_chunk(chunk, false, timeout)
        if not ok then self.finished = true end
        return not not ok
    end
    function response:finish()
        if self.finished then return false end
        assert(self.started, "response has not started")
        local ok = stream:write_chunk("", true, timeout)
        self.finished = true
        return not not ok
    end
    function response:send(status, body, fields)
        assert(type(body) == "string", "expected response body")
        if not begin(status, fields, #body) then return false end
        if self.finished then return true end
        local ok = stream:write_chunk(body, true, timeout)
        self.finished = true
        return not not ok
    end
    return response
end

local function collect_headers(h)
    local fields = {}
    for name, value in h:each() do
        if name:sub(1, 1) ~= ":" then
            if fields[name] then
                if name == "host" or name == "content-length" or name == "origin" or
                    name == "transfer-encoding" or name == "authorization" then return nil end
                fields[name] = fields[name] .. (name == "cookie" and "; " or ", ") .. value
            else fields[name] = value end
        end
    end
    local authority, duplicate = h:get(":authority")
    if duplicate then return nil end
    fields.host = authority
    return fields
end

local function handle(raw, app, options, authority)
    assert(raw:setnodelay(true))
    local connection = http.new(facade.wrap(raw), "server", 1.1)
    local stream = connection:get_next_incoming_stream(options.timeout)
    if not stream then return end
    local h = stream:get_headers(options.timeout)
    if not h then return end
    local method, target = h:get(":method"), h:get(":path")
    local response = response_for(stream, options.timeout, method)
    local fields = collect_headers(h)
    if not fields or not target or target:sub(1, 1) ~= "/" or target:sub(1, 2) == "//" then
        return response:send(400, "Bad request.\n")
    end
    local site = options.https_sites and options.https_sites[fields.host]
    local expected = site and site.origin or (not options.https_sites and fields.host == authority and "http://" .. authority)
    if not expected or (fields.origin and fields.origin ~= expected) then
        return response:send(403, "Forbidden.\n")
    end
    if site then app = site.app end
    -- Reject ambiguous framing and unsupported transfer codings before reading a body.
    if fields["transfer-encoding"] then return response:send(400, "Unsupported transfer encoding.\n") end
    local length = fields["content-length"]
    if length and not length:match("^%d+$") then return response:send(400, "Invalid content length.\n") end
    length = length and tonumber(length) or 0
    if not length or length > options.max_body then return response:send(413, "Request too large.\n") end
    local parts, received, deadline = {}, 0, cq.monotime() + options.timeout
    while received < length do
        local remaining = deadline - cq.monotime()
        if remaining <= 0 then return response:send(408, "Request timed out.\n") end
        local chunk = stream:get_next_chunk(remaining)
        if not chunk or #chunk == 0 then return response:send(400, "Incomplete request.\n") end
        received = received + #chunk
        if received > length then return response:send(400, "Invalid request body.\n") end
        parts[#parts + 1] = chunk
    end
    local request = {method = method, target = target, headers = fields, body = table.concat(parts)}
    local ok = pcall(app.handle, app, request, response)
    if not ok then
        if not response.started then response:send(500, "Internal server error.\n") end
    elseif not response.started then
        response:send(500, "Internal server error.\n")
    elseif not response.finished then
        response:finish()
    end
end

function M.serve(app, options)
    options = options or {}
    local https_sites
    if options.https_sites then
        assert(type(options.https_sites) == "table" and next(options.https_sites), "expected HTTPS sites")
        https_sites = {}
        for url, site in pairs(options.https_sites) do
            assert(type(site) == "table" and type(site.handle) == "function", "expected application")
            https_sites[origin.https_authority(url)] = {origin = url, app = site}
        end
    else
        assert(type(app) == "table" and type(app.handle) == "function", "expected application")
    end
    local host = options.host or "127.0.0.1"
    assert(host == "127.0.0.1" or host == "::1", "only loopback listeners are supported")
    local port = integer(options.port or 8080, 0, 65535, "port")
    local settings = {
        https_sites = https_sites,
        timeout = options.timeout or 5,
        max_body = integer(options.max_body or 1048576, 0, 1073741824, "max_body"),
        max_connections = integer(options.max_connections or 64, 1, 65535, "max_connections")
    }
    assert(type(settings.timeout) == "number" and settings.timeout > 0, "invalid timeout")
    local listener, err = socket.listen{host = host, port = port, backlog = 128}
    assert(listener, "listen failed: " .. tostring(err))
    assert(listener:listen())
    local _, bound_host, bound_port = listener:localname()
    local authority = (bound_host:find(":", 1, true) and "[" .. bound_host .. "]" or bound_host) .. ":" .. bound_port
    local queue, active = cq.new(), 0
    queue:wrap(function()
        if options.on_listen then options.on_listen(bound_port) end
        while not (options.should_stop and options.should_stop()) do
            local raw, code = listener:accept(0.1)
            if raw then
                if active >= settings.max_connections then
                    -- Best effort, without holding up the accept loop.
                    raw:xwrite("HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\nRetry-After: 1\r\nContent-Length: 0\r\n\r\n", "bn", 0)
                    raw:close()
                else
                    active = active + 1
                    queue:wrap(function()
                        pcall(handle, raw, app, settings, authority)
                        raw:close()
                        active = active - 1
                    end)
                end
            elseif code ~= require("cq_native").timedout then
                listener:close()
                error("accept failed: " .. tostring(code))
            end
        end
        listener:close()
        -- Existing handlers remain scheduled until they finish.
    end)
    local ok, failure = queue:loop()
    listener:close()
    queue:close()
    assert(ok, failure)
end

return M
