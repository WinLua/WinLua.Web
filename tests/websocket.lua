local cq = require "cqueues"
local socket = require "cqueues.socket"
local web = require "web"
local transport = require "web.transport"
local metrics = require("web.metrics").new()
local events, port, stop = {}, nil, false
local routes = web.new()
local app = web.new({metrics=metrics, log={sink=function(e) events[#events+1] = e end}})
local front_handle = app.handle
function app:handle(req, res)
    if req.target == "/delegated" then return front_handle(self, req, res) end
    return routes:handle(req, res)
end
app:get("/delegated", function(ctx) return ctx:send(200, "delegated") end)
routes:get("/health", function(ctx) return ctx:send(200, "healthy") end)
routes:get("/failure", function() error("private failure detail") end)
routes:get("/interrupted", function(ctx)
    if ctx:start() then ctx:write("partial"); error("private failure detail") end
end)
routes:get("/stream", function(ctx)
    if ctx:start() then
        for i=1,3 do
            if not ctx:write("part") then return end
            cq.sleep(0.03)
        end
        ctx:finish()
    end
end)
routes:ws("/socket", function(ctx) return ctx.request.headers.authorization == "Bearer fixture" end,
    function(_, ws)
        while true do
            local data, kind = ws:receive()
            if not data then return end
            if not ws:send(data, kind) then return end
        end
    end, {max_message=32, max_fragments=3, idle_timeout=0.3})
routes:ws("/denied", function(ctx) return ctx:error(401, "Unauthorized.\n") end,
    function() error("denied handler must not run") end)
routes:ws("/handler-error", function() return true end, function()
    error("private handler detail")
end)
routes:ws("/defer-error", function() return true end, function(ctx)
    ctx:defer(function() error("private cleanup detail") end)
end)
local parked, cleaned, draining_cleaned = false, 0, false
routes:get("/parked", function(ctx)
    ctx:defer(function() cleaned = cleaned + 1 end)
    parked = true
    require("cqueues.condition").new():wait()
end)
routes:get("/drain", function(ctx)
    ctx:defer(function() draining_cleaned = true end)
    while not ctx.cancelled do cq.sleep(0.01) end
    ctx:send(200, "drained")
end)
local session_id = string.rep("a", 64)
local session = {user_id=1, username="fixture"}
local now, expiration = 0, 10
local auth = require("web.auth").new({
    accounts={hash=function() return "fixture" end},
    random=function(n) return string.rep("b", n * 2) end,
    sessions={get=function(_, id) if id == session_id and now < expiration then return session end end},
})
local received, sent, awaiting_reply = 0, false, false
local ready_to_reply = require("cqueues.condition").new()
routes:ws("/account-socket", function(ctx) return auth:authorize_upgrade(ctx) end, function(_, ws)
    local data = ws:receive()
    if not data then return end
    received = received + 1
    if data == "wait for reply" then
        awaiting_reply = true
        assert(ready_to_reply:wait(2))
        sent = ws:send("answer")
    end
end)
local function connect()
    local s = assert(socket.connect{host="127.0.0.1", port=port})
    assert(s:connect(2))
    return s
end
local function read(s, n)
    if n == 0 then return "" end
    local data = assert(s:xread(n, "b", 2))
    assert(#data == n)
    return data
end
local function response_headers(s)
    local out = {}
    for i=1,8192 do
        out[i] = read(s, 1)
        if i >= 4 and table.concat(out, "", i-3, i) == "\r\n\r\n" then return table.concat(out) end
    end
    error("headers too large")
end
local function handshake(origin, authorization, path, cookie)
    local s = connect()
    local request = "GET "..(path or "/socket").." HTTP/1.1\r\nHost: 127.0.0.1:"..port.."\r\n"..
        "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n"..
        "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
    if origin then request = request .. "Origin: "..origin.."\r\n" end
    if authorization then request = request .. "Authorization: Bearer fixture\r\n" end
    if cookie then request = request .. "Cookie: winlua_session=" .. cookie .. "\r\n" end
    assert(s:xwrite(request.."\r\n", "bn", 2))
    return s, response_headers(s)
end
local function frame(op, data, fin)
    local mask = "\1\2\3\4"
    local bytes = {}
    for i=1,#data do bytes[i] = string.char(data:byte(i) ~ mask:byte((i-1)%4+1)) end
    return string.char((fin == false and 0 or 128) | op, 128 | #data)..mask..table.concat(bytes)
end
local function receive_frame(s)
    local a,b = read(s, 2):byte(1,2)
    assert(b < 126)
    return a & 15, read(s, b)
end
local function http(path)
    local s = connect()
    assert(s:xwrite("GET "..path.." HTTP/1.1\r\nHost: 127.0.0.1:"..port.."\r\n\r\n", "bn", 2))
    assert(response_headers(s):find(" 200 ", 1, true))
    local body = {}
    while true do
        local c = s:xread(1, "b", 2)
        if not c then break end
        body[#body+1] = c
    end
    s:close()
    return table.concat(body)
end
local function status_request(path)
    local s = connect()
    assert(s:xwrite("GET "..path.." HTTP/1.1\r\nHost: 127.0.0.1:"..port.."\r\n\r\n", "bn", 2))
    local h = response_headers(s)
    while s:xread(1, "b", 2) do end
    s:close()
    return h
end
local q = cq.new()
q:wrap(function()
    transport.serve(app, {port=0, shutdown_grace=0.3, on_listen=function(p) port=p end, should_stop=function() return stop end})
end)
q:wrap(function()
    local ok, err = xpcall(function()
        local deadline = cq.monotime()+3
        while not port and cq.monotime()<deadline do cq.sleep(0.01) end
        assert(port)
        assert(status_request("/failure"):find(" 500 ", 1, true))
        assert(status_request("/interrupted"):find(" 200 ", 1, true))
        assert(status_request("/missing?secret=private"):find(" 404 ", 1, true))
        local origin = "http://127.0.0.1:"..port
        local s,h = handshake(nil, true)
        assert(h:find(" 403 ", 1, true)); s:close()
        s,h = handshake("http://other.invalid", true)
        assert(h:find(" 403 ", 1, true)); s:close()
        s,h = handshake(origin, false)
        assert(h:find(" 403 ", 1, true)); s:close()
        s,h = handshake(origin, true, "/denied")
        assert(h:find(" 401 ", 1, true)); s:close()
        for _, path in ipairs({"/handler-error", "/defer-error"}) do
            s,h = handshake(origin, true, path)
            assert(h:find(" 101 ", 1, true))
            local opcode, payload = receive_frame(s)
            assert(opcode == 8 and string.unpack(">I2", payload) == 1011)
            s:close()
        end
        s,h = handshake(origin, true)
        assert(h:find(" 101 ", 1, true) and h:find("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", 1, true))
        assert(s:xwrite(frame(1, "hello", false)..frame(0, " world"), "bn", 2))
        local op, data = receive_frame(s)
        assert(op == 1 and data == "hello world")
        assert(s:xwrite(frame(9, "ping"), "bn", 2))
        op, data = receive_frame(s); assert(op == 10 and data == "ping")
        local streamed, healthy, delegated = false, false, false
        q:wrap(function() assert(http("/stream"):find("part", 1, true)); streamed=true end)
        q:wrap(function() assert(http("/health") == "healthy"); healthy=true end)
        q:wrap(function() assert(http("/delegated") == "delegated"); delegated=true end)
        while not streamed or not healthy or not delegated do cq.sleep(0.01) end
        assert(metrics:snapshot().active_websockets == 1)
        assert(s:xwrite(frame(8, string.pack(">I2", 1000)), "bn", 2))
        op, data = receive_frame(s); assert(op == 8); s:close()
        s,h = handshake(origin, false, "/account-socket", session_id)
        assert(h:find(" 101 ", 1, true))
        local saved = session
        session = nil
        assert(s:xwrite(frame(1, "ordinary message"), "bn", 2))
        op, data = receive_frame(s)
        assert(op == 8 and string.unpack(">I2", data) == 1008 and received == 0)
        s:close()
        session = saved
        s,h = handshake(origin, false, "/account-socket", session_id)
        assert(h:find(" 101 ", 1, true))
        assert(s:xwrite(frame(1, "wait for reply"), "bn", 2))
        deadline = cq.monotime()+2
        while not awaiting_reply and cq.monotime()<deadline do cq.sleep(0.01) end
        assert(awaiting_reply)
        now = expiration
        ready_to_reply:signal()
        op, data = receive_frame(s)
        assert(op == 8 and string.unpack(">I2", data) == 1008 and not sent and received == 1)
        s:close()
        s,h = handshake(origin, true)
        assert(h:find(" 101 ", 1, true))
        assert(s:xwrite(string.char(0x81, 0x80 | 33), "bn", 2))
        op, data = receive_frame(s); assert(op == 8 and string.unpack(">I2", data) == 1009); s:close()
        s,h = handshake(origin, true)
        assert(h:find(" 101 ", 1, true))
        assert(s:xwrite(frame(1, "", false)..frame(0, "", false)..frame(0, "", false)..frame(0, ""), "bn", 2))
        op, data = receive_frame(s); assert(op == 8 and string.unpack(">I2", data) == 1009); s:close()
        s,h = handshake(origin, true)
        assert(h:find(" 101 ", 1, true)); s:close()
        s,h = handshake(origin, true)
        assert(h:find(" 101 ", 1, true))
        cq.sleep(0.4); s:close()
        deadline = cq.monotime()+2
        while metrics:snapshot().active_websockets ~= 0 and cq.monotime()<deadline do cq.sleep(0.01) end
        assert(metrics:snapshot().active_websockets == 0)
        s,h = handshake(origin, true)
        assert(h:find(" 101 ", 1, true))
        local parked_socket = connect()
        assert(parked_socket:xwrite("GET /parked HTTP/1.1\r\nHost: 127.0.0.1:"..port.."\r\n\r\n", "bn", 2))
        local drained = false
        q:wrap(function()
            local client = connect()
            assert(client:xwrite("GET /drain HTTP/1.1\r\nHost: 127.0.0.1:"..port.."\r\n\r\n", "bn", 2))
            assert(response_headers(client):find(" 200 ", 1, true))
            drained = true
            client:close()
        end)
        deadline = cq.monotime()+2
        while not parked and cq.monotime()<deadline do cq.sleep(0.01) end
        assert(parked)
        local stopping_at = cq.monotime()
        stop = true
        deadline = cq.monotime()+2
        while (cleaned == 0 or not drained) and cq.monotime()<deadline do cq.sleep(0.01) end
        assert(cleaned == 1 and draining_cleaned and drained and cq.monotime()-stopping_at < 2)
        parked_socket:close()
        deadline = cq.monotime()+2
        while metrics:snapshot().active_websockets ~= 0 and cq.monotime()<deadline do cq.sleep(0.01) end
        assert(metrics:snapshot().active_websockets == 0)
        s:close()
    end, debug.traceback)
    stop = true
    if not ok then error(err, 0) end
end)
local ok, err = q:loop(10)
assert(ok, tostring(err))
q:close()
local access, upgrades, closes, reasons, errors = {}, {}, {}, {}, {}
local outcomes = {}
for _, e in ipairs(events) do
    assert(not e.authorization and not e.payload)
    if e.event == "http.access" then
        assert(not access[e.id]); access[e.id] = e
        if e.route then outcomes[e.route] = e.outcome end
        assert(not e.route or not e.route:find("private", 1, true))
    elseif e.event == "websocket.upgrade" then assert(not upgrades[e.id]); upgrades[e.id] = true
    elseif e.event == "websocket.error" then assert(not errors[e.id]); errors[e.id] = true
    elseif e.event == "websocket.close" then
        assert(not closes[e.id]); closes[e.id] = true; reasons[e.outcome] = true
    end
end
for id in pairs(upgrades) do assert(access[id] and access[id].status == 101 and closes[id]) end
local error_count = 0
for id in pairs(errors) do assert(upgrades[id] and closes[id]); error_count = error_count + 1 end
assert(error_count == 2)
assert(metrics:snapshot().in_flight_requests == 0 and metrics:snapshot().in_flight_streams == 0)
assert(reasons.closed and reasons.limit and reasons.disconnect and reasons.idle and reasons.drain and reasons.authorization)
assert(outcomes["/failure"] == "error" and outcomes["/interrupted"] == "aborted")
assert(outcomes["/denied"] == "rejected")
print("WebSocket and concurrent HTTP transport tests passed")
