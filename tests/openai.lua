local web = require("web")
local json = require("web.json")
local api = require("web.openai")
local qwen = require("examples.openai.qwen")

assert(json.decode([["\ud83d\ude00"]]) == "😀")
assert(json.decode("null") == json.null and json.encode(json.null) == "null")
assert(json.is_array(json.decode("[]")) and json.encode(json.decode("[]")) == "[]")
for _, input in ipairs({'{"v":1,"v":2}', '[01]', '[1,]', '"\\uD800"', '"\\uDC00"', '1e+'}) do
    assert(not pcall(json.decode, input), "Accepted invalid JSON")
end

local app = web.new()
local closed, prep = 0, nil
api.mount(app, {
    model = "fixture", max_output = 6, clock = function() return 0 end,
    sleep = function() end, deadline = 1,
    prepare = function(messages) prep = messages; return "prepared" end,
    submit = function(prompt, limit)
        assert(prompt == "prepared" and limit == 6)
        local chunks, index = {"\240\159", "\152\128"}, 0
        return {
            poll = function()
                index = index + 1
                return chunks[index], index == #chunks, index
            end,
            close = function() closed = closed + 1 end
        }, 12
    end
})

local function request(method, path, body, cut)
    local res = {body = "", count = 0}
    function res:start(status, headers) self.status, self.headers, self.started = status, headers, true; return true end
    function res:send(status, data, headers)
        self:start(status, headers)
        self.finished, self.body = true, data
        return true
    end
    function res:write(data)
        self.count = self.count + 1
        if cut == self.count then return false end
        self.body = self.body .. data
        return true
    end
    function res:finish() self.finished = true; return true end
    app:handle({method = method, target = path, body = body,
        headers = {["content-type"] = "application/json"}}, res)
    return res
end

assert(json.decode(request("GET", "/v1/models").body).data[1].id == "fixture")
local target = "/v1/chat/completions"
local stream = [[{"model":"fixture","messages":[{"role":"developer","content":"System"},
    {"role":"user","content":[{"type":"text","text":"Hello"}]}],"stream":true,"stream_options":{"include_usage":true}}]]
local reply = request("POST", target, stream)
assert(reply.status == 200 and reply.finished and closed == 1)
assert(prep[1].role == "system" and prep[2].content == "Hello")
assert(reply.headers["content-type"]:find("text/event-stream", 1, true))
assert(reply.body:find("😀", 1, true) and reply.body:find("data: [DONE]", 1, true))
assert(reply.body:find('"total_tokens":14', 1, true))
request("POST", target, stream, 2)
assert(closed == 2, "Disconnected stream did not release the ticket")
reply = request("POST", target, stream:gsub('"stream":true', '"stream":false'))
assert(json.decode(reply.body).choices[1].message.content == "😀" and closed == 3)
assert(request("POST", target, '{"model":"fixture",').status == 400)
assert(request("POST", target, stream:gsub('"model":"fixture"', '"model":"absent"')).status == 404)
assert(request("POST", target, stream:gsub('"stream":true', '"stream":true,"max_tokens":7')).status == 400)

local tools = json.decode([[ [{"type":"function","function":{"name":"read","parameters":{"type":"object"}}}] ]])
local messages = json.decode([[ [{"role":"system","content":"Use tools"},{"role":"user","content":"Read it"},
 {"role":"assistant","tool_calls":[{"id":"call_1","type":"function","function":{"name":"read","arguments":"{}"}}]},
 {"role":"tool","tool_call_id":"call_1","content":"README contents"}] ]])
assert(qwen.format(messages, tools):find("<tool_response>\nREADME contents\n</tool_response>", 1, true))
local answer, calls = qwen.parse('<tool_call>{"name":"read","arguments":{}}</tool_call>', tools)
assert(answer == "" and calls[1].name == "read" and calls[1].arguments == "{}")
assert(not pcall(qwen.parse, '<tool_call>{"name":"run","arguments":{}}</tool_call>', tools))
assert(not pcall(qwen.parse, '<tool_call>{"name":"read","arguments":{}}', tools))

local first = '<tool_call>{"name":"read","arguments":{"path":"α"}}</tool_call>'
local second = '<tool_call>{"name":"read","arguments":{}}</tool_call>'
local output = "Look here 😀 \n" .. first .. "\n " .. second .. "\n"
for boundary = 0, #output do
    local decoder = qwen.stream_parse(tools)
    local text, records = decoder:feed(output:sub(1, boundary), false)
    local tail, remaining = decoder:feed(output:sub(boundary + 1), true)
    assert((text or "") .. (tail or "") == "Look here 😀")
    records = records or {}
    for _, record in ipairs(remaining or {}) do records[#records+1] = record end
    assert(#records == 2 and records[1].name == "read" and records[2].name == "read")
    assert(json.decode(records[1].arguments).path == "α" and records[2].arguments == "{}")
end

for _, invalid in ipairs({
    '</tool_call>',
    '<tool_call>{"name":"run","arguments":{}}</tool_call>',
    '<tool_call>{"name":"read","arguments":[]}</tool_call>',
    '<tool_call>{"name":"read","arguments":{},"extra":true}</tool_call>',
    '<tool_call>{"name":"read","arguments":{}}',
    '<tool_call><tool_call>{"name":"read","arguments":{}}</tool_call>',
    second .. "unexpected prose"
}) do
    local decoder = qwen.stream_parse(tools)
    assert(not pcall(decoder.feed, decoder, invalid, true), "accepted malformed tool output")
end

local calls_seen, polls, releases, delivered_at, trailing = 0, 0, 0, nil, second
app = web.new()
api.mount(app, {
    model = "fixture", max_output = 3, clock = function() return 0 end,
    sleep = function() end, deadline = 1, prepare = qwen.format,
    parse = qwen.parse, stream_parse = qwen.stream_parse,
    submit = function()
        local pieces = {first:sub(1, -5), first:sub(-4), trailing}
        return {
            poll = function()
                polls = polls + 1
                if polls == 3 then delivered_at = calls_seen end
                return pieces[polls], polls == 3, polls
            end,
            close = function() releases = releases + 1 end
        }, 11
    end
})

local tool_body = json.encode({
    model = "fixture", stream = true, messages = {{role = "user", content = "Read the fixture"}},
    tools = tools, stream_options = {include_usage = true}
})
local function tool_request(disconnect)
    calls_seen, polls, delivered_at = 0, 0, nil
    local response = {events = {}, finished = false}
    function response:start(status) self.status, self.started = status, true; return true end
    function response:write(bytes)
        local payload = bytes:match("^data: (.-)\n\n$")
        if payload == "[DONE]" then self.done = true; return true end
        local event = json.decode(payload)
        self.events[#self.events+1] = event
        if event.error then self.error = event.error.code end
        local choice = event.choices and event.choices[1]
        local call = choice and choice.delta.tool_calls and choice.delta.tool_calls[1]
        if call then
            assert(call.index == calls_seen and call.id:match("_" .. (calls_seen + 1) .. "$"))
            calls_seen = calls_seen + 1
            if disconnect then return false end
        end
        return true
    end
    function response:finish() self.finished = true; return true end
    app:handle({method = "POST", target = target, body = tool_body,
        headers = {["content-type"] = "application/json"}}, response)
    return response
end

local live = tool_request(false)
assert(delivered_at == 1 and calls_seen == 2 and releases == 1 and live.done and live.finished)
assert(live.events[#live.events - 1].choices[1].finish_reason == "tool_calls")
assert(live.events[#live.events].usage.total_tokens == 14)
assert(not tool_request(true).done and polls == 2 and releases == 2)
trailing = '<tool_call>{"name":"run","arguments":{}}</tool_call>'
local invalid = tool_request(false)
assert(calls_seen == 1 and releases == 3 and invalid.done and invalid.error == "invalid_tool_output")

print("OpenAI protocol, UTF-8 boundaries, tool validation and cancellation passed")
