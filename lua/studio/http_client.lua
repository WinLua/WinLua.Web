-- One HTTP/1.1 request per loopback connection, using the Web socket facade.
local facade = require("web.http1_socket")
local cq = require("cqueues")
local socket = require("cqueues.socket")
local http = require("http.h1_connection")
local headers = require("http.headers")

local M = {}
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

function Response:read_chunk()
    local chunk, failure = self.stream:get_next_chunk(remaining(self.deadline))
    if failure then error(failure, 2) end
    return chunk
end

function Response:read_all(max_bytes)
    max_bytes = max_bytes or 1024 * 1024
    local chunks, length = {}, 0
    for chunk in self.read_chunk, self do
        length = length + #chunk
        assert(length <= max_bytes, "HTTP response too large")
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

    local deadline = cq.monotime() + (options.timeout or 10)
    local raw, code = socket.connect({host = host, port = port})
    assert(raw, "HTTP connection failed: " .. tostring(code))
    local ok, response = pcall(function()
        if options.on_socket then options.on_socket(raw) end
        local connected, failure = raw:connect(remaining(deadline))
        assert(connected, "HTTP connection failed: " .. tostring(failure))
        assert(raw:setnodelay(true))
        local connection = http.new(facade.wrap(raw), "client", 1.1)
        local stream = assert(connection:new_stream())
        local empty = body == nil or #body == 0
        assert(stream:write_headers(request, empty, remaining(deadline)))
        if not empty then assert(stream:write_chunk(body, true, remaining(deadline))) end
        local h = assert(stream:get_headers(remaining(deadline)))
        local status = assert(tonumber(h:get(":status")), "invalid HTTP response status")
        while status >= 100 and status < 200 do
            assert(status ~= 101, "HTTP protocol upgrades are unsupported")
            h = assert(stream:get_headers(remaining(deadline)))
            status = assert(tonumber(h:get(":status")), "invalid HTTP response status")
        end
        local fields = {}
        for name, value in h:each() do
            if name:sub(1, 1) ~= ":" then
                fields[name] = fields[name] and (fields[name] .. ", " .. value) or value
            end
        end
        return setmetatable({status = status, headers = fields, socket = raw,
            stream = stream, deadline = deadline}, Response)
    end)
    if not ok then
        raw:close()
        error(response, 2)
    end
    return response
end

function M.request(options, max_bytes)
    local response <close> = M.open(options)
    return {status = response.status, headers = response.headers, body = response:read_all(max_bytes)}
end

return M
