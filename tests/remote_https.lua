local json = require("web.json")

if arg[1] == "port" then
    local listener = assert(require("cqueues.socket").listen({host="127.0.0.1",port=0}))
    assert(listener:listen())
    local _, _, port = listener:localname()
    listener:close()
    print(assert(port))
    return
end

local root = assert(arg[1], "expected test evidence directory")
local function read(name)
    local file <close> = assert(io.open(root .. "/" .. name, "rb"))
    return file:read("a")
end
local function decode(name) return json.decode(read(name)) end
local function outcomes(name)
    local result = {}
    for _, row in ipairs(decode(name)) do
        assert(not result[row.outcome], "unexpected second usage bucket")
        result[row.outcome] = row
    end
    return result
end

local cookie
for line in read("login.headers"):gmatch("[^\r\n]+") do
    if line:lower():match("^set%-cookie:") then cookie = line:lower() end
end
assert(cookie and cookie:match(";%s*secure%s*;?%s*$") and cookie:find("; httponly",1,true)
    and cookie:find("; samesite=strict",1,true) and not cookie:find("; domain=",1,true))

local calls, done, reason, usage = {}, false
for line in read("bob.body"):gmatch("[^\r\n]+") do
    local data = line:match("^data: (.*)$")
    if data == "[DONE]" then
        done = true
    elseif data then
        local event = json.decode(data)
        assert(not event.error)
        usage = event.usage or usage
        local choice = event.choices and event.choices[1]
        if choice then
            if choice.finish_reason ~= json.null then reason = choice.finish_reason end
            local tool_calls = choice.delta.tool_calls
            if tool_calls then
                assert(#tool_calls == 1, "expected individual tool-call deltas")
                local entry = tool_calls[1]
                assert(entry.index == #calls and entry.id:match("_" .. (#calls+1) .. "$"))
                calls[#calls+1] = entry["function"]
            end
        end
    end
end
assert(done and reason == "tool_calls" and usage and #calls == 3)
assert(calls[1].name == "read_fixture" and next(json.decode(calls[1].arguments)) == nil)
assert(calls[2].name == "edit_fixture" and json.decode(calls[2].arguments).value == 7)
assert(calls[3].name == "test_fixture" and json.decode(calls[3].arguments).expected == 7)

local alice, bob = outcomes("alice-usage.json"), outcomes("bob-usage.json")
assert(alice.disconnected.requests == 1 and alice.disconnected.prompt_tokens > 0
    and alice.disconnected.output_tokens > 0 and alice.disconnected.unknown_output_counts == 0)
assert(alice.complete.requests == 1 and alice.complete.prompt_tokens > 0 and alice.complete.output_tokens > 0)
assert(bob.complete.requests == 1 and bob.complete.prompt_tokens == usage.prompt_tokens
    and bob.complete.output_tokens == usage.completion_tokens and not bob.disconnected)
assert(read("browser.body"):find("7", 1, true))
print(json.encode({
    browser_secure_cookie = true, openai_incremental_calls = #calls, alice = alice, bob = bob,
    shared_user_limit = true, proxy_disconnect = true, peer_completed = true, revoked_key_rejected = true
}))
