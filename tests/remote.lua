local web = require("web")
local json = require("web.json")
local Store = require("examples.chat.store")
local Repository = require("examples.remote.repository")
local OpenAI = require("web.openai")

local filename = os.tmpname()
local store = Store.open(filename)
local owner = store:add_user("alice", "fixture password")
local other = store:add_user("bob", "fixture password")
local chat = store:create(owner).id
store.db:exec("DROP TABLE api_usage")
store.db:exec("DROP TABLE api_keys")
store.db:exec("PRAGMA user_version=2")
store:close()
store = Store.open(filename)
assert(store:get(owner, chat) and store:lookup("bob").id == other)

local now = 100000
local keys = Repository.new(store.db, function() return now end)
local key = keys:issue("alice", "workstation", 1)
local second = keys:issue("alice", "laptop", 2)
local bob = keys:issue("bob", "workstation")
local principal = assert(keys:authenticate("Bearer " .. key))
assert(principal.user_id == owner)
assert(keys:authenticate("bearer " .. bob).user_id == other)
assert(not keys:authenticate("Basic " .. key))
assert(not keys:authenticate("Bearer " .. key .. " "))
assert(not keys:authenticate("Bearer " .. key:sub(1, -2) .. (key:sub(-1) == "0" and "1" or "0")))
assert(not pcall(keys.issue, keys, "nobody", "fixture"))
local listed = keys:list("alice")
assert(#listed == 2 and not listed[1].digest)
assert(store.db:query("SELECT digest FROM api_keys WHERE id=?", {principal.key_id})[1].digest ~= key:sub(-64))

local app = web.new()
local closed, submitted, refuse = 0, 0, false
local acquire = require("web.generation_limit").new(1)
local access = require("examples.remote.access").new(keys, acquire, function() return now end)
OpenAI.mount(app, {
    model = "fixture", max_output = 6, deadline = 1, clock = function() return 0 end,
    sleep = function() end,
    prepare = function() return "fixture" end,
    submit = function()
        submitted = submitted + 1
        if refuse then return end
        local polls = 0
        return {
            poll = function()
                polls = polls + 1
                return "part", polls == 2, polls
            end,
            close = function() closed = closed + 1 end
        }, 11
    end
}, access)

local target = "/v1/chat/completions"
local body = [[{"model":"fixture","messages":[{"role":"user","content":"hello"}],"stream":true}]]
local function call(method, path, raw_key, write)
    local response = {}
    function response:start(status, headers)
        self.status, self.headers, self.started = status, headers, true
        return true
    end
    function response:send(status, output, headers)
        self.output = output
        return self:start(status, headers)
    end
    function response:write(bytes) if write then return write(bytes) end; return true end
    function response:finish() self.finished = true; return true end
    local headers = {["content-type"] = "application/json"}
    if raw_key then headers.authorization = "Bearer " .. raw_key end
    app:handle({method = method, target = path, body = body, headers = headers}, response)
    return response
end

local denied = call("POST", target)
assert(denied.status == 401 and denied.headers["www-authenticate"] == "Bearer" and submitted == 0)
assert(call("GET", "/v1/models").status == 401)
assert(call("GET", "/v1/models", key).status == 200)
local collision
local complete = call("POST", target, key, function()
    if not collision then collision = call("POST", target, second).status end
    return true
end)
assert(complete.finished and collision == 429 and closed == 1 and submitted == 1)
local disconnected = call("POST", target, bob, function(bytes) return not bytes:find("part", 1, true) end)
assert(not disconnected.finished and closed == 2)
refuse = true
assert(call("POST", target, second).status == 503)
local usage = keys:usage("alice")
assert(#usage == 2)
local outcomes = {}
for _, row in ipairs(usage) do outcomes[row.outcome] = row end
assert(outcomes.complete.requests == 1 and outcomes.complete.prompt_tokens == 11 and outcomes.complete.output_tokens == 2)
assert(outcomes.rejected.requests == 1 and outcomes.rejected.unknown_output_counts == 1)
usage = keys:usage("bob")
assert(#usage == 1 and usage[1].outcome == "disconnected" and usage[1].output_tokens == 1)

local pending = keys:begin(principal, "fixture")
assert(pending and keys:recover() == 1)
usage = keys:usage("alice")
for _, row in ipairs(usage) do outcomes[row.outcome] = row end
assert(outcomes.interrupted.unknown_output_counts == 1)
assert(not pcall(keys.finish, keys, pending, {outcome = "complete"}, 0))
assert(keys:revoke(principal.key_id) and not keys:revoke(principal.key_id))
assert(call("GET", "/v1/models", key).status == 401)
now = now + 2 * 86400
assert(call("GET", "/v1/models", second).status == 401)
assert(call("GET", "/v1/models", bob).status == 200)

store:close()
os.remove(filename)
print("HTTPS API key migration, issuance, isolation, shared limits and usage accounting passed")
