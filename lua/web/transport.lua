-- HTTP/1.1, one request per connection. All socket operations yield to cqueues-n.
local facade = require "web.http1_socket"
local cq = require "cqueues"
local socket = require "cqueues.socket"
local http = require "http.h1_connection"
local headers = require "http.headers"
local origin = require "web.origin"
local logging = require "web.log"
local M = {}
local known_method = {GET=true, HEAD=true, POST=true, PUT=true, PATCH=true, DELETE=true,
    OPTIONS=true, CONNECT=true, TRACE=true}

local function integer(value, low, high, name)
    assert(math.type(value) == "integer" and value >= low and value <= high, "invalid " .. name)
    return value
end

local function response_for(stream, timeout, method, state)
    local response = {started = false, finished = false, bytes=0}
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
        if not seen["x-request-id"] then h:append("x-request-id", state.id) end
        local empty = method == "HEAD" or status == 204 or status == 304
        if status ~= 204 and status ~= 304 then
            if length then h:append("content-length", tostring(length))
            elseif stream.peer_version == 1.1 and not empty then h:append("transfer-encoding", "chunked") end
        end
        -- A failed write can have already sent part of the headers.
        response.started = true
        response.status = status
        local ok = stream:write_headers(h, empty, timeout)
        if not ok then response.finished = true; response.failed = true; return false end
        if empty then response.finished = true end
        return true
    end
    function response:start(status, fields)
        state.stream = true
        if state.mark_stream then state.mark_stream() end
        return begin(status, fields, nil)
    end
    function response:write(chunk)
        assert(self.started and not self.finished, "response is not writable")
        assert(type(chunk) == "string", "expected string chunk")
        local ok = stream:write_chunk(chunk, false, timeout)
        if not ok then self.finished = true; self.failed = true else self.bytes = self.bytes + #chunk end
        return not not ok
    end
    function response:finish()
        if self.finished then return false end
        assert(self.started, "response has not started")
        local ok = stream:write_chunk("", true, timeout)
        self.finished = true
        if not ok then self.failed = true end
        return not not ok
    end
    function response:send(status, body, fields)
        assert(type(body) == "string", "expected response body")
        if not begin(status, fields, #body) then return false end
        if self.finished then return true end
        local ok = stream:write_chunk(body, true, timeout)
        self.finished = true
        if not ok then self.failed = true else self.bytes = self.bytes + #body end
        return not not ok
    end
    function response:check_upgrade(settings)
        if not state.websocket then return false end
        local supplied = state.origin
        if not supplied then return settings.allow_no_origin end
        if supplied == "null" or supplied == "" then return false end
        if not settings.origins then return supplied == state.expected end
        for _, allowed in ipairs(settings.origins) do if supplied == allowed then return true end end
        return false
    end
    function response:upgrade(settings, revalidate)
        assert(not self.started and state.websocket, "invalid upgrade")
        if state.is_stopping() then self:send(503, "Server draining.\n"); return nil end
        self.started, self.status = true, 101
        local ws = require("web.websocket").accept(stream, state.key, settings, timeout, state.id, revalidate)
        self.finished = true
        if not ws then self.failed = true; return nil end
        state.ws = ws
        if not state.upgraded() then return nil end
        return ws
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

local function metric(state, name, ...)
    if state.metrics and state.metrics[name] then
        local ok, result = pcall(state.metrics[name], state.metrics, ...)
        if ok then return result end
    end
end
local function begin(state, app, method)
    if state.begun then return end
    state.begun = true
    state.app, state.metrics = app, app and app._metrics
    state.token = metric(state, "begin", method)
end
local function complete(state, outcome)
    if state.completed then return end
    state.completed = true
    local res = state.response or {}
    if res.failed then outcome = "aborted"
    elseif not outcome then
        if not res.finished then outcome = "aborted"
        elseif res.status and res.status >= 500 then outcome = "error"
        elseif res.status and res.status >= 400 then outcome = "rejected"
        else outcome = "completed" end
    end
    local elapsed = cq.monotime() - state.started
    metric(state, "finish", state.token, {status=res.status, outcome=outcome, elapsed=elapsed})
    local log = state.app and state.app._log or state.server_log
    if log then log:emit({event="http.access", level="info", id=state.id, method=state.method,
        route=state.request and state.request.route, status=res.status, bytes=res.bytes or 0,
        elapsed=elapsed, outcome=outcome, stream=state.stream or false}) end
end
local function handle(raw, app, options, authority, state)
    assert(raw:setnodelay(true))
    local connection = http.new(facade.wrap(raw), "server", 1.1)
    local stream = connection:get_next_incoming_stream(options.timeout)
    if not stream then return end
    stream.use_zlib = false
    local h, _, code = stream:get_headers(options.timeout)
    if not h then
        if stream.peer_version and (code == facade.errno.EILSEQ or code == facade.errno.E2BIG) then
            local method = stream.req_method
            state.method = known_method[method] and method or "OTHER"
            begin(state, app, state.method)
            local response = response_for(stream, options.timeout, method, state)
            state.response = response
            if code == facade.errno.E2BIG then return response:send(431, "Request headers too large.\n") end
            return response:send(400, "Bad request.\n")
        end
        return
    end
    local method, target = h:get(":method"), h:get(":path")
    state.method = known_method[method] and method or "OTHER"
    local fields = collect_headers(h)
    local site = fields and options.https_sites and options.https_sites[fields.host]
    if site then app = site.app end
    if options.https_sites and not site then app = nil end
    begin(state, app, state.method)
    local response = response_for(stream, options.timeout, method, state)
    state.response = response
    if not fields or not target or target:sub(1, 1) ~= "/" or target:sub(1, 2) == "//" then
        return response:send(400, "Bad request.\n")
    end
    local expected = site and site.origin or (not options.https_sites and fields.host == authority and "http://" .. authority)
    local upgrading = fields.upgrade or (fields.connection or ""):lower():find("upgrade", 1, true)
    if not expected or (not upgrading and fields.origin and fields.origin ~= expected) then
        return response:send(403, "Forbidden.\n")
    end
    state.expected, state.origin = expected, fields.origin
    if upgrading then
        local websocket = require "web.websocket"
        local valid, key = websocket.valid(h, fields, stream.peer_version)
        if method ~= "GET" or not valid or fields["content-length"] or fields["transfer-encoding"] then
            return response:send(400, "Invalid upgrade.\n")
        end
        state.websocket, state.key = true, key
    end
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
    local request = {id=state.id, cancelled=not not state.is_stopping(), websocket=state.websocket, method = method, target = target,
        headers = fields, body = table.concat(parts)}
    state.request = request
    local ok = pcall(app.handle, app, request, response)
    if not ok then
        state.handler_error = true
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
    local grace = options.shutdown_grace or 1
    assert(type(grace) == "number" and grace >= 0 and grace <= 30, "invalid shutdown_grace")
    local listener, err = socket.listen{host = host, port = port, backlog = 128}
    assert(listener, "listen failed: " .. tostring(err))
    assert(listener:listen())
    local _, bound_host, bound_port = listener:localname()
    local authority = (bound_host:find(":", 1, true) and "[" .. bound_host .. "]" or bound_host) .. ":" .. bound_port
    local queue, active = cq.new(), 0
    local serial, stopping, sockets, logs, tasks = 0, false, {}, {}, {}
    local shutdown_deadline
    local server_log = options.log and logging.new(options.log == true and {} or options.log)
    local function add_log(log)
        if log then logs[log] = true end
    end
    add_log(server_log)
    if app then add_log(app._log) end
    for _, site in pairs(https_sites or {}) do add_log(site.app._log) end
    local function new_state()
        serial = serial + 1
        local started = cq.monotime()
        local state = {started=started, id=("%x-%x"):format(math.floor(started * 1000000), serial),
            server_log=server_log}
        state.is_stopping = function() return stopping or (options.should_stop and options.should_stop()) end
        state.upgraded = function()
            metric(state, "upgrade", state.token)
            complete(state, "completed")
            local log = state.app and state.app._log or state.server_log
            if log then log:emit({event="websocket.upgrade", level="info", id=state.id}) end
            return true
        end
        state.mark_stream = function() metric(state, "stream", state.token) end
        return state
    end
    if next(logs) then
        queue:wrap(function()
            repeat
                for log in pairs(logs) do log:drain(1) end
                if stopping and active == 0 then
                    for log in pairs(logs) do log:discard() end
                    break
                end
                cq.sleep(0.05)
            until false
        end)
    end
    queue:wrap(function()
        if options.on_listen then options.on_listen(bound_port) end
        while not (options.should_stop and options.should_stop()) do
            local raw, code = listener:accept(0.1)
            if raw then
                if active >= settings.max_connections then
                    local state = new_state()
                    begin(state, app, "OTHER")
                    state.response = {status=503, finished=true}
                    -- Best effort, without holding up the accept loop.
                    raw:xwrite("HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\nRetry-After: 1\r\nContent-Length: 0\r\n\r\n", "bn", 0)
                    raw:close()
                    complete(state, "rejected")
                else
                    active = active + 1
                    local state = new_state()
                    local upgraded = state.upgraded
                    state.upgraded = function()
                        if state.is_stopping() then
                            upgraded()
                            state.ws.reason, state.ws.closed, state.ws.code = "drain", true, 1006
                            raw:close()
                            return false
                        end
                        sockets[raw] = state
                        return upgraded()
                    end
                    local function finish(ok, forced)
                        if not state.begun then begin(state, app, "OTHER") end
                        if state.ws then
                            local ws = state.ws
                            local failed = not ok or state.handler_error
                            if failed and not forced then
                                local log = state.app and state.app._log or state.server_log
                                if log then log:emit({event="websocket.error", level="error", id=state.id,
                                    outcome="error"}) end
                            end
                            if forced then
                                ws.closed, ws.code, ws.reason = true, 1006, ws.reason or "drain"
                            elseif not ws.closed then ws:close(failed and 1011 or 1000) end
                            metric(state, "close", state.token)
                            local log = state.app and state.app._log or state.server_log
                            if log then log:emit({event="websocket.close", level="info", id=state.id,
                                code=ws.code or 1006, outcome=ws.reason or (ok and "closed" or "error")}) end
                            sockets[raw] = nil
                        end
                        local interrupted = state.response and state.response.started and not state.response.finished
                        complete(state, forced and "aborted" or interrupted and "aborted" or not ok and "error" or state.handler_error and "error" or nil)
                        raw:close()
                        active = active - 1
                    end
                    local thread
                    thread = coroutine.create(function()
                        local ok = pcall(handle, raw, app, settings, authority, state)
                        finish(ok, false)
                        tasks[thread] = nil
                    end)
                    tasks[thread] = {raw=raw, state=state, finish=finish}
                    queue:attach(thread)
                end
            elseif code ~= require("cq_native").timedout then
                listener:close()
                error("accept failed: " .. tostring(code))
            end
        end
        stopping = true
        shutdown_deadline = cq.monotime() + grace
        for _, task in pairs(tasks) do
            if task.state.request then task.state.request.cancelled = true end
        end
        if app and app._health then pcall(app._health.drain, app._health, true) end
        for _, site in pairs(https_sites or {}) do
            if site.app._health then pcall(site.app._health.drain, site.app._health, true) end
        end
        for raw, state in pairs(sockets) do
            state.ws.reason = "drain"
            raw:close()
        end
        listener:close()
        -- The outer controller allows existing work to drain for a bounded time.
    end)
    local ok, failure = true
    while not stopping and ok do ok, failure = queue:step(0.1) end
    if ok and stopping then
        local left = shutdown_deadline - cq.monotime()
        if left > 0 then ok, failure = queue:loop(left) end
    end
    listener:close()
    -- Detach all native scheduler references before closing suspended Lua threads.
    queue:close()
    for thread, task in pairs(tasks) do
        if task.state.request then task.state.request.cancelled = true end
        task.raw:close()
        coroutine.close(thread)
        task.finish(false, true)
    end
    if next(logs) then
        -- Drain terminal events after forced retirement using the bounded sink scheduler.
        local drain = cq.new()
        drain:wrap(function()
            local deadline = cq.monotime() + 0.1
            repeat
                local count = 0
                for log in pairs(logs) do
                    if cq.monotime() >= deadline then return end
                    count = count + log:drain(1)
                end
                if count == 0 then return end
            until false
        end)
        drain:loop(0.1)
        drain:close()
        for log in pairs(logs) do log:discard() end
    end
    assert(ok, failure)
end

return M
