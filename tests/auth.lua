local web = require "web"
local auth_module = require "web.auth"
local now, serial = 100, 0
local function random(n)
    serial = serial + 1
    return ("%0" .. (n * 2) .. "x"):format(serial)
end
local accounts = {
    alice = {id = 1, username = "alice", password_hash = "hash:alice"},
    bob = {id = 2, username = "bob", password_hash = "hash:bob"}
}
function accounts:lookup(username) return self[username] end
function accounts:hash(password) return "hash:" .. password end
function accounts:verify(hash, password) return hash == "hash:" .. password end

local auth = auth_module.new({accounts = accounts, random = random, clock = function() return now end,
    ttl = 10, login_limit = 4, login_window = 30, capacity = 2})
local app = web.new()
auth:mount(app, "local")
app:post("/private", auth.required, auth.csrf, function(ctx)
    return ctx:json({id = ctx.user.id})
end)

local function request(method, path, headers, body)
    local response = {}
    function response:send(status, bytes, fields)
        self.status, self.body, self.headers = status, bytes, fields
        self.started = true
        return true
    end
    app:handle({method = method, target = path, headers = headers or {}, body = body or ""}, response)
    return response
end
local function login(name, password, origin)
    return request("POST", "/api/login", {
        host = "127.0.0.1:8080", origin = origin or "http://127.0.0.1:8080",
        ["content-type"] = "application/x-www-form-urlencoded"
    }, "username=" .. name .. "&password=" .. password)
end
local function credentials(response)
    assert(response.status == 200, response.body)
    local cookie = assert(response.headers["set-cookie"]):match("^(winlua_session=[0-9a-f]+)")
    local id = cookie:match("=(.*)")
    return cookie, assert(auth.sessions:get(id)).csrf, id
end
assert(request("GET", "/api/session").status == 401)
assert(login("alice", "alice", "http://evil.example").status == 403)
assert(login("alice", "wrong").status == 401)
local alice, csrf, id = credentials(login("alice", "alice"))
local bob, bobcsrf = credentials(login("bob", "bob"))
assert(request("GET", "/api/session", {cookie = alice}).status == 200)
assert(request("POST", "/private", {cookie = alice}).status == 403)
assert(request("POST", "/private", {cookie = alice, ["x-csrf-token"] = bobcsrf}).status == 403)
local private = request("POST", "/private", {cookie = alice, ["x-csrf-token"] = csrf})
assert(private.status == 200 and private.body:match('"id":1'))
assert(request("GET", "/api/session", {cookie = alice .. "; " .. alice}).status == 401)
assert(request("POST", "/api/logout", {cookie = alice, ["x-csrf-token"] = csrf}).status == 200)
assert(not auth.sessions:get(id))
assert(request("GET", "/api/session", {cookie = alice}).status == 401)
assert(request("GET", "/api/session", {cookie = bob}).status == 200)
auth.sessions:revoke_all(2)
assert(request("GET", "/api/session", {cookie = bob}).status == 401)
local alice2 = credentials(login("alice", "alice"))
now = now + 10
assert(request("GET", "/api/session", {cookie = alice2}).status == 401)
assert(login("alice", "bad").status == 401)
assert(login("alice", "bad").status == 429)
now = 131
assert(login("alice", "alice").status == 200)

local store = auth_module.memory(random, function() return now end, 1)
local first = store:create(1, 10, "csrf", "alice")
local second = store:create(2, 10, "csrf", "bob")
assert(not store:get(first) and store:get(second))
assert(store:refresh(second, 20).expires == now + 20)
store:revoke(second)
assert(not store:get(second))
print("authentication tests passed")

local providers=require("examples.chat.providers")
for _,config in ipairs({{storage="bad"},{sessions="bad"},{identity="bad"},{ttl=0}}) do
    assert(not pcall(providers,config))
end
local repo={}
for name in ("recover close create get delete list begin_turn finish_turn abandon"):gmatch("%S+") do
    repo[name]=function() error("unexpected call") end
end
local swapped,custom=providers({storage=repo,accounts=accounts,random=random,sessions=store,
    identity={verify=function(_,account,proof) return account==accounts.alice and proof=="another" end}})
assert(swapped==repo and custom.sessions==store)
app=web.new()
custom:mount(app,"test")
assert(login("alice","another").status==200)
assert(login("alice","alice").status==401)
print("Independent adapter and invalid configuration checks passed")

-- The transport validates the configured Origin before this cookie-only hook.
local upgrade_store = auth_module.memory(random, function() return now end, 2)
local upgrade_auth = auth_module.new({accounts = accounts, random = random, sessions = upgrade_store,
    clock = function() return now end})
local session_id = upgrade_store:create(1, 5, random(32), "alice")
local function upgrade(headers, status)
    local ctx = {request = {headers = headers}}
    function ctx:error(code) self.status = code; return true end
    local allowed = upgrade_auth:authorize_upgrade(ctx)
    assert(ctx.status == status)
    if status then assert(not allowed and not ctx.user) else
        assert(allowed and ctx.user.id == 1 and ctx.session.user_id == 1)
    end
    return ctx
end
local cookie = "winlua_session=" .. session_id
local authorized = upgrade({cookie = cookie, origin = "http://localhost:8080"})
assert(upgrade_auth:valid(authorized))
upgrade({cookie = cookie}, 403)
upgrade({cookie = cookie, origin = "null"}, 403)
upgrade({cookie = cookie, origin = "http://localhost:8080", authorization = "Bearer fixture"}, 403)
upgrade({origin = "http://localhost:8080"}, 401)
now = now + 5
assert(not upgrade_auth:valid(authorized))
upgrade({cookie = cookie, origin = "http://localhost:8080"}, 401)
local revoked = upgrade_store:create(1, 5, random(32), "alice")
upgrade_store:revoke(revoked)
upgrade({cookie = "winlua_session=" .. revoked, origin = "http://localhost:8080"}, 401)
print("Cookie upgrade authorization and expiry passed")
