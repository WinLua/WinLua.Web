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

print("OpenAI protocol, UTF-8 boundaries, tool validation and cancellation passed")
