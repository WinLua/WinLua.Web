local cq = require("cqueues")
local socket = require("cqueues.socket")
local condition = require("cqueues.condition")
local facade = require("web.http1_socket")
local client = require("studio.http_client")

local reader = facade.wrap({xread = function() error("body read before checking its size") end},
    {role = "client"})
reader:set_body_limit(2)
local ok, _, code = reader:fill(5, 0)
assert(not ok and code == facade.errno.E2BIG)

local function exchange(send, receive)
    local listener <close> = setmetatable({socket=assert(socket.listen{
        host="127.0.0.1", port=0
    })}, {__close=function(self) self.socket:close() end})
    assert(listener.socket:listen())
    local _, _, port = listener.socket:localname()
    local q = cq.new()
    q:wrap(function()
        local peer = assert(listener.socket:accept(2))
        local closed <close> = setmetatable({}, {__close=function() peer:close() end})
        for _ = 1, 20 do
            if assert(peer:readline(8192, 2)) == "\r\n" then
                return send(peer)
            end
        end
        error("fixture request headers did not end")
    end)
    q:wrap(function()
        receive({port=port, path="/fixture", timeout=2})
    end)
    local ran, failure = q:loop()
    q:close()
    assert(ran, tostring(failure))
end

local first_read = condition.new()
local delivered = false
exchange(function(peer)
    assert(peer:xwrite("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nh", "bn", 2))
    if not delivered then assert(first_read:wait(2)) end
    assert(peer:xwrite("ello", "bn", 2))
end, function(options)
    options.max_bytes = 5
    local response <close> = client.open(options)
    assert(response:read_chunk() == "h")
    delivered = true
    first_read:signal()
    assert(response:read_all() == "ello")
end)

local function limited(call, ...)
    local success, failure = pcall(call, ...)
    assert(not success and tostring(failure):find("HTTP response too large", 1, true), tostring(failure))
end

local checked_header = condition.new()
local rejected = false
exchange(function(peer)
    assert(peer:xwrite("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n", "bn", 2))
    -- Recheck the budget before the fixture releases a normal body.
    if not rejected then assert(checked_header:wait(2)) end
end, function(options)
    limited(client.request, options, 4)
    rejected = true
    checked_header:signal()
end)

local function chunked(peer)
    assert(peer:xwrite("HTTP/1.1 200 OK\r\nTransfer-Encoding: Chunked\r\n\r\n"
        .. "3\r\none\r\n3\r\ntwo\r\n0\r\n\r\n", "bn", 2))
end
exchange(chunked, function(options) assert(client.request(options, 6).body == "onetwo") end)
exchange(chunked, function(options) limited(client.request, options, 5) end)

local function close_delimited(peer)
    assert(peer:xwrite("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nhello", "bn", 2))
end
exchange(close_delimited, function(options) assert(client.request(options, 5).body == "hello") end)
exchange(close_delimited, function(options) limited(client.request, options, 4) end)

exchange(function(peer)
    assert(peer:xwrite("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n", "bn", 2))
end, function(options)
    options.method = "HEAD"
    assert(client.request(options, 0).body == "")
end)
print("Studio HTTP response budget and incremental reads passed")
