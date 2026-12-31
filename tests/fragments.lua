-- Exercise the real Studio routes with in-memory accounts, sessions and chat data.
local web_auth = require "web.auth"
local now, serial = 100, 0
local function random(n)
    serial = serial + 1
    return ("%0" .. (n * 2) .. "x"):format(serial)
end
local accounts = {
    alice = {id = 1, username = "alice", password_hash = "hash:alice"},
    bob = {id = 2, username = "bob", password_hash = "hash:bob"}
}
function accounts:lookup(name) return self[name] end
function accounts:hash(password) return "hash:" .. password end
function accounts:verify(hash, password) return hash == "hash:" .. password end
local auth = web_auth.new({accounts = accounts, random = random, clock = function() return now end, ttl = 10})
local alice_id, bob_id = string.rep("a", 32), string.rep("b", 32)
local rows = {
    [1] = {{id = alice_id, title = 'A <img src=x> & "é"'}},
    [2] = {{id = bob_id, title = "Bob's private chat"}}
}
local queries = {}
local on_list
local store = {}
function store:list(owner)
    queries[#queries + 1] = owner
    if on_list then on_list(owner) end
    return rows[owner] or {}
end
-- Load the actual embedded resources from source without a native build.
local previous_native = package.loaded.web_native
package.loaded.web_native = {resource = function(path)
    assert(path:match("^examples/chat/[%w_./%-]+$") and not path:find("..", 1, true))
    local file = assert(io.open(path, "rb"))
    local bytes = file:read("*a")
    file:close()
    return bytes
end}
local factory = require "examples.chat.app"
local app = factory(store, auth, {}, "test", 1, nil, {sidebar_trial = true})
local baseline = factory(store, auth, {}, "test", 1)
package.loaded.web_native = previous_native

local function request(method, target, headers, body, target_app)
    local response = {}
    function response:send(status, bytes, fields)
        self.started, self.status, self.body, self.headers = true, status, bytes, fields
        return true
    end
    (target_app or app):handle({method = method, target = target, headers = headers or {}, body = body or ""}, response)
    return response
end
local function login(name)
    local response = request("POST", "/api/login", {
        host = "127.0.0.1:8080", origin = "http://127.0.0.1:8080",
        ["content-type"] = "application/x-www-form-urlencoded"
    }, "username=" .. name .. "&password=" .. name)
    assert(response.status == 200, response.body)
    local cookie = assert(response.headers["set-cookie"]):match("^(winlua_session=[0-9a-f]+)")
    local session = assert(auth.sessions:get(cookie:match("=(.*)")))
    return {cookie = cookie}, session.csrf
end
local function private_headers(response)
    assert(response.headers["cache-control"] == "no-store")
    assert(response.headers["content-security-policy"]:find("script-src 'self'", 1, true))
    assert(response.headers["content-type"] == "text/html; charset=utf-8")
end

assert(request("GET", "/ui/chats", nil, nil, baseline).status == 404)
assert(request("GET", "/ui/studio?sidebar=fetch", nil, nil, baseline).status == 404)
assert(request("GET", "/vendor/htmx-2.0.11/htmx.min.js", nil, nil, baseline).status == 404)
assert(request("GET", "/ui/chats").status == 401)
assert(request("GET", "/ui/studio?sidebar=fetch").status == 401)
assert(#queries == 0)
local alice, csrf = login("alice")
local bob, bob_csrf = login("bob")
local fragment = request("GET", "/ui/chats", alice)
assert(fragment.status == 200)
private_headers(fragment)
assert(fragment.body:find(alice_id, 1, true))
assert(fragment.body:find("&lt;img src=x&gt; &amp; &quot;é&quot;", 1, true))
assert(not fragment.body:find("<img src=x>", 1, true))
assert(not fragment.body:find(bob_id, 1, true))
local page = request("GET", "/ui/studio?sidebar=fetch", alice)
assert(page.status == 200, page.body)
private_headers(page)
assert(page.body:find(fragment.body, 1, true), "parent and direct fragment must match")
local htmx_page = request("GET", "/ui/studio?sidebar=htmx", alice)
assert(htmx_page.status == 200 and htmx_page.body:find(fragment.body, 1, true))
private_headers(htmx_page)
assert(htmx_page.body:find('/vendor/htmx-2.0.11/htmx.min.js', 1, true))
assert(request("GET", "/ui/studio?sidebar=unknown", alice).status == 400)
local other = request("GET", "/ui/chats?owner=1", bob)
assert(other.status == 200 and other.body:find(bob_id, 1, true))
assert(not other.body:find(alice_id, 1, true))
assert(queries[#queries] == 2)
local saved_bob = rows[2]
rows[2] = {}
local empty = request("GET", "/ui/chats", bob)
assert(empty.status == 200 and empty.body:find("No saved conversations", 1, true))
rows[2] = saved_bob
local json = request("GET", "/api/chats", alice)
assert(json.status == 200 and json.headers["content-type"] == "application/json; charset=utf-8")
local decoded = require("web.json").decode(json.body)
assert(#decoded == 1 and decoded[1].id == alice_id and decoded[1].title == rows[1][1].title)
assert(request("POST", "/api/chats", alice).status == 403)
assert(request("POST", "/api/chats", {cookie = alice.cookie, ["x-csrf-token"] = bob_csrf}).status == 403)
local logout = request("POST", "/api/logout", {cookie = alice.cookie, ["x-csrf-token"] = csrf})
assert(logout.status == 200)
local before = #queries
assert(request("GET", "/ui/chats", alice).status == 401 and #queries == before)
now = now + 10
assert(request("GET", "/ui/chats", bob).status == 401 and #queries == before)

-- A store lookup may yield after admission. Revocation or expiry while it
-- is in progress must prevent the private response from being rendered.
local revocable = login("alice")
local session_id = revocable.cookie:match("=(.*)")
on_list = function(owner)
    assert(owner == 1)
    auth.sessions:revoke(session_id)
end
local revoked = request("GET", "/ui/chats", revocable)
assert(revoked.status == 401 and not revoked.body:find(alice_id, 1, true))
assert(not revoked.body:find("&lt;img", 1, true) and revoked.headers["cache-control"] == "no-store")

local expiring = login("bob")
on_list = function(owner)
    assert(owner == 2)
    now = now + 10
end
local expired = request("GET", "/ui/studio?sidebar=htmx", expiring)
assert(expired.status == 401 and not expired.body:find(bob_id, 1, true))
assert(not expired.body:find("Bob", 1, true) and expired.headers["cache-control"] == "no-store")
on_list = nil
print("HTML fragment integration tests passed")
