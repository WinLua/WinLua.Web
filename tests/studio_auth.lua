-- Exercise Studio's default local authentication against an upgraded database.
local Store = require "examples.chat.store"
local json = require "web.json"
local path = os.tmpname()
local store = Store.open(path)
local alice = store:add_user("alice", "existing fixture password")
local bob = store:add_user("bob", "another fixture password")
local chat = store:create(alice).id
store.db:exec("DROP TABLE api_usage")
store.db:exec("DROP TABLE api_keys")
store.db:exec("DROP TABLE turns")
store.db:exec("PRAGMA user_version=1")
store:close()

local auth
store, auth = require("examples.chat.providers")({path = path})
local app = require("examples.chat.app")(store, auth, {}, "studio", 8)
local function request(method, target, headers, body)
    local response = {}
    function response:send(status, bytes, fields)
        self.status, self.body, self.headers, self.started = status, bytes, fields, true
        return true
    end
    app:handle({method = method, target = target, headers = headers or {}, body = body or ""}, response)
    return response
end
local function login(name, password, origin)
    return request("POST", "/api/login", {host = "127.0.0.1:8080",
        origin = origin or "http://127.0.0.1:8080",
        ["content-type"] = "application/x-www-form-urlencoded"},
        "username=" .. name .. "&password=" .. password)
end
local function credentials(response)
    assert(response.status == 200, response.body)
    local cookie = assert(response.headers["set-cookie"]):match("^[^;]+")
    return {cookie = cookie, ["x-csrf-token"] = json.decode(response.body).csrf}
end
assert(store:lookup("alice").id == alice and store:lookup("bob").id == bob)
assert(login("alice", "wrong").status == 401)
assert(login("alice", "existing fixture password", "http://other.example").status == 403)
local a = credentials(login("alice", "existing fixture password"))
local b = credentials(login("bob", "another fixture password"))
assert(request("GET", "/api/session", a).status == 200)
assert(request("GET", "/api/chats/" .. chat, a).status == 200)
assert(request("GET", "/api/chats/" .. chat, b).status == 404)
assert(request("DELETE", "/api/chats/" .. chat, b).status == 404)
assert(request("DELETE", "/api/chats/" .. chat, {cookie = a.cookie}).status == 403)
assert(request("POST", "/api/logout", {cookie = a.cookie}).status == 403)
assert(request("POST", "/api/logout", a).status == 200)
assert(request("GET", "/api/session", a).status == 401)
local bid = b.cookie:match("=(.+)$")
assert(auth.sessions:get(bid)).expires = 0
assert(request("GET", "/api/session", b).status == 401)
assert(request("GET", "/api/chats/" .. chat, b).status == 401)

-- Bearer keys use the separate API authorization provider and observe revocation.
local keys = require("examples.remote.repository").new(store.db)
local access = require("examples.remote.access").new(keys, function() return true end, os.clock)
local key = keys:issue("alice", "fixture")
local ctx = {request = {headers = {authorization = "Bearer " .. key}}}
local principal = assert(access.authenticate(ctx))
assert(principal.user_id == alice)
assert(keys:revoke(principal.key_id))
assert(not access.authenticate(ctx))
assert(not access.authenticate({request = {headers = {cookie = a.cookie}}}))
store:close()
os.remove(path)
print("Studio local authentication, migration, isolation and API keys passed")

-- Exercise the real transport's Origin gate and the cookie authorization hook.
local cq = require "cqueues"
local socket = require "cqueues.socket"
local web = require "web"
local transport = require "web.transport"
local now = 100
local auth_module = require "web.auth"
local accounts = {
    lookup = function() return nil end,
    hash = function() return "fixture" end,
    verify = function() return false end
}
local serial = 0
local function random(n)
    serial = serial + 1
    return ("%0" .. (n * 2) .. "x"):format(serial)
end
local ws_auth = auth_module.new({accounts = accounts, random = random, clock = function() return now end})
local live = ws_auth.sessions:create(1, 10, random(32), "alice")
local origins, port, stop, admitted = {}, nil, false, 0
local ws_app = web.new()
ws_app:ws("/private", function(ctx) return ws_auth:authorize_upgrade(ctx) end, function(ctx, ws)
    assert(ctx.user.id == 1 and ws_auth:valid(ctx))
    admitted = admitted + 1
    ws:receive()
end, {origins = origins, idle_timeout = 1})
local function handshake(origin)
    local s = assert(socket.connect{host = "127.0.0.1", port = port})
    assert(s:connect(2))
    local message = "GET /private HTTP/1.1\r\nHost: 127.0.0.1:" .. port .. "\r\n" ..
        "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n" ..
        "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nCookie: winlua_session=" .. live .. "\r\n"
    if origin then message = message .. "Origin: " .. origin .. "\r\n" end
    assert(s:xwrite(message .. "\r\n", "bn", 2))
    local bytes = {}
    for i = 1, 8192 do
        bytes[i] = assert(s:xread(1, "b", 2))
        if i >= 4 and table.concat(bytes, "", i-3, i) == "\r\n\r\n" then
            s:close()
            return table.concat(bytes)
        end
    end
    s:close()
    error("response headers too large")
end
local queue = cq.new()
queue:wrap(function()
    transport.serve(ws_app, {port = 0, on_listen = function(p)
        port = p
        origins[1] = "http://127.0.0.1:" .. p
    end, should_stop = function() return stop end})
end)
queue:wrap(function()
    local ok, err = xpcall(function()
        local deadline = cq.monotime() + 3
        while not port and cq.monotime() < deadline do cq.sleep(0.01) end
        assert(port)
        assert(handshake(origins[1]):find(" 101 ", 1, true))
        deadline = cq.monotime() + 2
        while admitted == 0 and cq.monotime() < deadline do cq.sleep(0.01) end
        assert(admitted == 1)
        assert(handshake("http://other.invalid"):find(" 403 ", 1, true))
        assert(handshake(nil):find(" 403 ", 1, true))
        now = 110
        assert(handshake(origins[1]):find(" 401 ", 1, true))
        assert(admitted == 1)
    end, debug.traceback)
    stop = true
    if not ok then error(err, 0) end
end)
local ok, err = queue:loop(10)
assert(ok, tostring(err))
queue:close()
print("Studio cookie WebSocket admission passed")
