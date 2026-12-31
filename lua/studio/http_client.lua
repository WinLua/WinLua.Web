-- One HTTP/1.1 request per loopback connection, using the Web socket facade.
local facade = require("web.http1_socket")
local cq = require("cqueues")
local socket = require("cqueues.socket")
local http = require("http.h1_connection")
local headers = require("http.headers")

local M = {}
local DEFAULT_MAX_BYTES = 1024 * 1024
local MAX_RESPONSE_BYTES = 64 * 1024 * 1024
local MAX_INFORMATIONAL_RESPONSES = 8
local Response = {}
Response.__index = Response

local function remaining(deadline)
    local seconds = deadline - cq.monotime()
    assert(seconds > 0, "HTTP request timed out")
    return seconds
end

function Response:close()
    self.socket:close()
end
Response.__close = Response.close

local function byte_limit(value)
    assert(math.type(value) == "integer" and value >= 0 and value <= MAX_RESPONSE_BYTES,
        "invalid HTTP response byte limit")
    return value
end

local function response_too_large(self)
    self:close()
    error("HTTP response too large", 0)
end

local function read_chunk(self, requested)
    local available = math.min(self.max_bytes - self.received, requested)
    if self.length and self.length - self.received > available then response_too_large(self) end
    self.facade:set_body_limit(available)
    local chunk, failure, code = self.stream:get_next_chunk(remaining(self.deadline))
    if code == facade.errno.E2BIG or (chunk and #chunk > available) then response_too_large(self) end
    if failure then self:close(); error(failure, 2) end
    if chunk then self.received = self.received + #chunk end
    return chunk
end

function Response:read_chunk()
    return read_chunk(self, self.max_bytes)
end

function Response:read_all(max_bytes)
    max_bytes = max_bytes == nil and self.max_bytes or byte_limit(max_bytes)
    local chunks, length = {}, 0
    while true do
        local chunk = read_chunk(self, max_bytes - length)
        if not chunk then break end
        length = length + #chunk
        chunks[#chunks + 1] = chunk
    end
    return table.concat(chunks)
end

function M.open(options)
    local host, port = options.host or "127.0.0.1", options.port
    assert(host == "127.0.0.1" or host == "::1", "HTTP client requires a loopback host")
    local method, path = options.method or "GET", options.path
    assert(method:match("^[A-Z]+$") and method ~= "CONNECT", "invalid HTTP method")
    assert(type(path) == "string" and path:sub(1, 1) == "/" and path:sub(1, 2) ~= "//"
        and not path:find("[%c%s#]"), "invalid HTTP path")
    local body = options.body
    assert(body == nil or type(body) == "string", "invalid HTTP body")
    local max_bytes = options.max_bytes == nil and DEFAULT_MAX_BYTES or byte_limit(options.max_bytes)
    local timeout = options.timeout or 10
    assert(type(timeout) == "number" and timeout > 0 and timeout < math.huge, "invalid HTTP timeout")

    local request = headers.new()
    request:append(":method", method)
    request:append(":path", path)
    request:append(":scheme", "http")
    request:append(":authority", (host == "::1" and "[::1]" or host) .. ":" .. port)
    request:append("connection", "close")
    if body then request:append("content-length", tostring(#body)) end
    for field, value in pairs(options.headers or {}) do
        local name = field:lower()
        assert(name:match("^[%w!#$%%&'*+.^_`|~-]+$") and not request:has(name)
            and name ~= "host" and name ~= "content-length" and name ~= "transfer-encoding",
            "invalid or duplicate HTTP header name")
        assert(type(value) == "string" and not value:find("[\r\n%z]"), "invalid HTTP header value")
        request:append(name, value)
    end

    local deadline = cq.monotime() + timeout
    local raw, code = socket.connect({host = host, port = port})
    assert(raw, "HTTP connection failed: " .. tostring(code))
    local ok, response = pcall(function()
        if options.on_socket then options.on_socket(raw) end
        local connected, failure = raw:connect(remaining(deadline))
        assert(connected, "HTTP connection failed: " .. tostring(failure))
        assert(raw:setnodelay(true))
        local reader = facade.wrap(raw, {role = "client"})
        local connection = http.new(reader, "client", 1.1)
        local stream = assert(connection:new_stream())
        stream.use_zlib = false
        local empty = body == nil or #body == 0
        assert(stream:write_headers(request, empty, remaining(deadline)))
        if not empty then assert(stream:write_chunk(body, true, remaining(deadline))) end
        local h = assert(stream:get_headers(remaining(deadline)))
        local status = assert(tonumber(h:get(":status")), "invalid HTTP response status")
        local informational = 0
        while status >= 100 and status < 200 do
            assert(status ~= 101, "HTTP protocol upgrades are unsupported")
            informational = informational + 1
            assert(informational <= MAX_INFORMATIONAL_RESPONSES, "Too many informational HTTP responses")
            h = assert(stream:get_headers(remaining(deadline)))
            status = assert(tonumber(h:get(":status")), "invalid HTTP response status")
        end
        local fields = {}
        for name, value in h:each() do
            if name:sub(1, 1) ~= ":" then
                fields[name] = fields[name] and (fields[name] .. ", " .. value) or value
            end
        end
        local length
        if method == "HEAD" or status == 204 or status == 304 then
            length = 0
        elseif fields["content-length"] then
            local value = fields["content-length"]
            assert(value:match("^%d+$"), "invalid HTTP response content length")
            length = tonumber(value)
            assert(math.type(length) == "integer" and length <= max_bytes, "HTTP response too large")
        end
        return setmetatable({status = status, headers = fields, socket = raw,
            stream = stream, facade = reader, deadline = deadline, length = length,
            max_bytes = max_bytes, received = 0}, Response)
    end)
    if not ok then
        raw:close()
        error(response, 2)
    end
    return response
end

function M.request(options, max_bytes)
    if max_bytes ~= nil then
        local request = {}
        for key, value in pairs(options) do request[key] = value end
        request.max_bytes = math.min(byte_limit(max_bytes),
            request.max_bytes == nil and MAX_RESPONSE_BYTES or byte_limit(request.max_bytes))
        options = request
    end
    local response <close> = M.open(options)
    return {status = response.status, headers = response.headers, body = response:read_all()}
end

return M
