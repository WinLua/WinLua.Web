-- Qwen3 Instruct ChatML tool formatting and response parsing.
local json = require("web.json")
local M = {}

local function object(v)
    return type(v) == "table" and v ~= json.null and not json.is_array(v)
end
local function list(v)
    return type(v) == "table" and v ~= json.null and
        (json.is_array(v) or #v > 0) and v or {}
end
local function safe(s)
    assert(type(s) == "string" and utf8.len(s), "expected UTF-8 text")
    assert(not s:find("%z") and not s:find("<|", 1, true) and
        not s:find("<tool_call>", 1, true) and not s:find("</tool_call>", 1, true) and
        not s:find("<tool_response>", 1, true) and not s:find("</tool_response>", 1, true),
        "reserved Qwen control token")
    return s
end
local function definitions(tools)
    local names, defs = {}, {}
    for _, tool in ipairs(list(tools)) do
        assert(object(tool) and tool.type == "function" and object(tool["function"]), "invalid tool")
        local f = tool["function"]
        assert(type(f.name) == "string" and f.name:match("^[%w_%-]+$") and not names[f.name], "invalid tool name")
        names[f.name] = true
        local encoded = json.encode(tool)
        safe(encoded)
        defs[#defs+1] = encoded
    end
    return names, defs
end
local function arguments(value)
    local decoded = type(value) == "string" and json.decode(value) or value
    assert(object(decoded), "tool arguments must be a JSON object")
    return decoded
end
local function call_record(call, names)
    assert(object(call) and call.type == "function" and object(call["function"]), "invalid tool call")
    local f = call["function"]
    assert(type(f.name) == "string" and names[f.name], "unknown tool")
    return {name=f.name, arguments=arguments(f.arguments)}
end

function M.format(messages, tools)
    assert(type(messages) == "table" and #messages > 0, "messages required")
    local names, defs = definitions(tools)
    local out, start, system = {}, 1, ""
    if messages[1].role == "system" then
        system = safe(messages[1].content)
        start = 2
    end
    if #defs > 0 then
        if system ~= "" then system = system .. "\n\n" end
        system = system .. "# Tools\n\nYou may call one or more functions to assist with the user query.\n\n" ..
            "You are provided with function signatures within <tools></tools> XML tags:\n<tools>\n" ..
            table.concat(defs, "\n") .. "\n</tools>\n\nFor each function call, return a JSON object " ..
            "with function name and arguments within <tool_call></tool_call> XML tags:\n" ..
            "<tool_call>\n{\"name\": <function-name>, \"arguments\": <args-json-object>}\n</tool_call>"
    end
    local function turn(role, content)
        out[#out+1] = "<|im_start|>" .. role .. "\n" .. content .. "<|im_end|>\n"
    end
    if system ~= "" then turn("system", system) end
    local pending, seen = {}, {}
    local i = start
    while i <= #messages do
        local m = messages[i]
        assert(object(m), "invalid message")
        if m.role == "tool" then
            assert(next(pending), "unexpected tool response")
            local parts = {}
            while i <= #messages and messages[i].role == "tool" do
                local response = messages[i]
                local id = response.tool_call_id
                assert(type(id) == "string" and pending[id], "unmatched tool response")
                pending[id] = nil
                parts[#parts+1] = "<tool_response>\n" .. safe(response.content) .. "\n</tool_response>"
                i = i + 1
            end
            assert(not next(pending), "missing tool response")
            turn("user", table.concat(parts, "\n"))
        else
            assert(not next(pending), "missing tool response")
            assert(m.role == "user" or m.role == "assistant", "unsupported message role")
            local content = m.content
            if content == nil or content == json.null then content = "" end
            content = safe(content)
            if m.tool_calls and m.tool_calls ~= json.null then
                assert(m.role == "assistant" and #list(m.tool_calls) > 0, "invalid tool calls")
                for _, call in ipairs(m.tool_calls) do
                    local record = call_record(call, names)
                    assert(type(call.id) == "string" and call.id ~= "" and not seen[call.id], "invalid tool call ID")
                    seen[call.id], pending[call.id] = true, true
                    local encoded = json.encode(record)
                    safe(encoded)
                    if content ~= "" then content = content .. "\n" end
                    content = content .. "<tool_call>\n" .. encoded .. "\n</tool_call>"
                end
            end
            turn(m.role, content)
            i = i + 1
        end
    end
    assert(not next(pending), "missing tool response")
    out[#out+1] = "<|im_start|>assistant\n"
    return table.concat(out)
end

local opening, closing = "<tool_call>", "</tool_call>"

local function validate_call(text, names)
    local record = json.decode(text)
    assert(object(record) and type(record.name) == "string" and names[record.name], "unknown or invalid tool")
    assert(object(record.arguments), "tool arguments must be a JSON object")
    for key in pairs(record) do assert(key == "name" or key == "arguments", "unexpected tool call field") end
    return {name = record.name, arguments = json.encode(record.arguments)}
end

local Parser = {}
Parser.__index = Parser

local function append(parser, bytes)
    if parser.state == "between" then
        assert(bytes:match("^%s*$"), "unexpected text after tool call")
    elseif bytes ~= "" then
        parser.parts[#parser.parts + 1] = bytes
    end
end

local function take(parser)
    local text = table.concat(parser.parts)
    parser.parts = {}
    return text
end

local function prose(parser)
    local text = take(parser)
    assert(utf8.len(text), "invalid model output")
    return text
end

function Parser:feed(text, final)
    assert(type(text) == "string" and self.state ~= "finished", "invalid model output")
    text = self.tail .. text
    local pos, prefix, calls = 1, nil, nil
    while true do
        local open_start, open_end = text:find(opening, pos, true)
        local close_start, close_end = text:find(closing, pos, true)
        if open_start and (not close_start or open_start < close_start) then
            assert(self.state ~= "call", "malformed tool call")
            append(self, text:sub(pos, open_start - 1))
            if self.state == "prefix" then prefix = prose(self):gsub("%s+$", "") end
            self.state, pos = "call", open_end + 1
        elseif close_start then
            assert(self.state == "call", "unexpected tool closing tag")
            append(self, text:sub(pos, close_start - 1))
            calls = calls or {}
            calls[#calls + 1] = validate_call(take(self), self.names)
            self.state, pos = "between", close_end + 1
        else
            break
        end
    end
    if final then
        assert(self.state ~= "call", "incomplete tool call")
        append(self, text:sub(pos))
        if self.state == "prefix" then prefix = prose(self) end
        self.state, self.tail = "finished", ""
    else
        -- Keep enough trailing bytes for a delimiter split across pieces.
        local boundary = math.max(pos - 1, #text - #closing + 1)
        append(self, text:sub(pos, boundary))
        self.tail = text:sub(boundary + 1)
    end
    return prefix, calls
end

function M.stream_parse(tools)
    local names = definitions(tools)
    return setmetatable({names = names, state = "prefix", tail = "", parts = {}}, Parser)
end

function M.parse(text, tools)
    assert(type(text) == "string" and utf8.len(text), "invalid model output")
    local prefix, calls = M.stream_parse(tools):feed(text, true)
    return prefix or "", calls or {}
end

return M
