-- OpenAI-compatible text chat completions over a pluggable generation queue.
local json = require("web.json")
local M = {}

local function object(value)
    return type(value) == "table" and value ~= json.null and not json.is_array(value)
end

local function problem(ctx, status, message, code, fields)
    local kind = status >= 500 and "server_error" or "invalid_request_error"
    return ctx:json({error = {message = message, type = kind, code = code}}, status, fields)
end

local function normalize(messages)
    if not json.is_array(messages) or #messages == 0 or #messages > 256 then return false end
    for _, message in ipairs(messages) do
        if not object(message) or type(message.role) ~= "string" then return false end
        if json.is_array(message.content) then
            local parts = {}
            for _, part in ipairs(message.content) do
                if not object(part) or part.type ~= "text" or type(part.text) ~= "string" then return false end
                parts[#parts+1] = part.text
            end
            message.content = table.concat(parts)
        elseif message.role == "assistant" and (message.content == nil or message.content == json.null)
            and json.is_array(message.tool_calls) then
            message.content = ""
        elseif type(message.content) ~= "string" then
            return false
        end
        if message.role == "developer" then message.role = "system" end
        if message.tool_calls ~= nil and (message.role ~= "assistant" or not json.is_array(message.tool_calls)) then return false end
    end
    return true
end

-- GGUF tokens may split a UTF-8 character across consecutive pieces.
local function split_text(bytes, final)
    local out = {}
    while bytes ~= "" do
        local n, bad = utf8.len(bytes)
        if n then out[#out+1] = bytes; bytes = ""; break end
        out[#out+1] = bytes:sub(1, bad-1)
        local tail = bytes:sub(bad)
        if not final and #tail < 4 then bytes = tail; break end
        out[#out+1] = utf8.char(0xfffd)
        bytes = tail:sub(2)
    end
    return table.concat(out), bytes
end

local function respond(ctx, engine, request, tools, ticket, prompt_tokens, limit, meter)
    ctx:defer(function() ticket:close() end)
    local subscription = engine.subscribe and engine.subscribe(ticket)
    if subscription then ctx:defer(function() subscription:close() end) end
    local id, created = "chatcmpl-" .. ctx.id, os.time()
    local stream, use_tools = request.stream == true, #tools > 0
    local function packet(kind, choices)
        return {id = id, object = kind, created = created, model = engine.model, choices = choices}
    end
    local function event(value)
        return ctx:write("data: " .. json.encode(value) .. "\n\n")
    end
    local function delta(fields, reason)
        return event(packet("chat.completion.chunk", {{index = 0, delta = fields, finish_reason = reason or json.null}}))
    end
    local function done()
        if ctx:write("data: [DONE]\n\n") then return ctx:finish() end
    end
    local function failure(code)
        if meter then meter.outcome = "failed" end
        if not stream then return problem(ctx, 500, "Generation failed.", code) end
        if event({error = {message = "Generation failed.", type = "server_error", code = code}}) then return done() end
    end
    local function tool_call(call, index)
        return {id = ("call_%s_%d"):format(ctx.id, index), type = "function",
            ["function"] = {name = call.name, arguments = call.arguments}}
    end
    if stream and (not ctx:start({["content-type"] = "text/event-stream; charset=utf-8"}) or
        not delta({role = "assistant", content = ""})) then return end

    local decoder
    if stream and use_tools and engine.stream_parse then
        local valid
        valid, decoder = pcall(engine.stream_parse, tools)
        if not valid then return failure("invalid_tool_output") end
    end
    local parts, pending, generated = {}, "", 0
    if meter then ctx:defer(function() meter.output_tokens = generated end) end
    local emitted = 0
    local started = engine.clock()
    local heartbeat, deadline = started + 2, started + engine.deadline
    while true do
        local polled, bytes, finished, token = pcall(ticket.poll, ticket)
        if not polled then return failure("generation_failed") end
        if token then generated = generated + 1 end
        local text
        text, pending = split_text(pending .. (bytes or ""), finished)
        if decoder then
            if text ~= "" or finished then
                local valid, content, selected = pcall(decoder.feed, decoder, text, finished)
                if not valid then return failure("invalid_tool_output") end
                if content and content ~= "" and not delta({content = content}) then return end
                if selected then
                    for _, call in ipairs(selected) do
                        local entry = tool_call(call, emitted + 1)
                        entry.index = emitted
                        if not delta({tool_calls = {entry}}) then return end
                        emitted = emitted + 1
                    end
                end
            end
        elseif text ~= "" then
            if stream and not use_tools then
                if not delta({content = text}) then return end
            else
                parts[#parts+1] = text
            end
        end
        if finished then break end
        local now = engine.clock()
        if now >= deadline then return failure("generation_timeout") end
        if stream and now >= heartbeat then
            if not ctx:write(": waiting\n\n") then return end
            heartbeat = now + 2
        end
        if not bytes then
            if subscription then
                local next_check = stream and math.min(heartbeat, deadline) or deadline
                local _, reason = subscription:wait(math.max(0, next_check - engine.clock()))
                if reason == "closed" then return failure("generation_failed") end
            else
                engine.sleep(0.002)
            end
        end
    end

    local text, reason, calls = table.concat(parts), generated >= limit and "length" or "stop", nil
    if emitted > 0 then reason = "tool_calls" end
    if use_tools and not decoder then
        local valid, content, selected = pcall(engine.parse, text, tools)
        if not valid then return failure("invalid_tool_output") end
        text = content
        if #selected > 0 then
            calls = {}
            for index, call in ipairs(selected) do
                calls[index] = tool_call(call, index)
            end
            reason = "tool_calls"
        end
    end
    local usage = {prompt_tokens = prompt_tokens, completion_tokens = generated,
        total_tokens = prompt_tokens + generated}
    if not stream then
        local response = packet("chat.completion", {{index = 0, finish_reason = reason,
            message = {role = "assistant", content = calls and text == "" and json.null or text, tool_calls = calls}}})
        response.usage = usage
        return ctx:json(response)
    end
    if use_tools and text ~= "" and not delta({content = text}) then return end
    if calls then
        for index, call in ipairs(calls) do call.index = index-1 end
        if not delta({tool_calls = calls}) then return end
    end
    if not delta({}, reason) then return end
    if object(request.stream_options) and request.stream_options.include_usage == true then
        local response = packet("chat.completion.chunk", json.array())
        response.usage = usage
        if not event(response) then return end
    end
    return done()
end

function M.mount(app, engine, access)
    local function protected(handler)
        if not access then return handler end
        return function(ctx)
            local principal = access.authenticate(ctx)
            if not principal then
                return problem(ctx, 401, "A valid API key is required.", "invalid_api_key",
                    {["www-authenticate"] = "Bearer"})
            end
            return handler(ctx, principal)
        end
    end
    app:get("/health", function(ctx) return ctx:json({status = "ok"}) end)
    app:get("/v1/models", protected(function(ctx)
        local data = json.array()
        for _, id in ipairs(engine.models or {engine.model}) do
            data[#data+1] = {id=id,object="model",created=0,owned_by="winlua"}
        end
        return ctx:json({object = "list", data = data})
    end))
    app:post("/v1/chat/completions", protected(function(ctx, principal)
        local mime = (ctx.request.headers["content-type"] or ""):match("^%s*([^;%s]+)")
        if not mime or mime:lower() ~= "application/json" then
            return problem(ctx, 415, "Send an application/json request.", "invalid_content_type")
        end
        local ok, request = pcall(json.decode, ctx.request.body)
        if not ok or not object(request) then return problem(ctx, 400, "Invalid JSON object.", "invalid_json") end
        local engine = engine
        if engine.select_model then
            local ok, selected = pcall(engine.select_model, request.model)
            if not ok or not selected then return problem(ctx, 404, "Unknown model.", "model_not_found") end
            engine = selected
        elseif request.model ~= engine.model then return problem(ctx, 404, "Unknown model.", "model_not_found") end
        if not normalize(request.messages) then return problem(ctx, 400, "Expected text messages.", "invalid_messages") end
        if request.stream ~= nil and type(request.stream) ~= "boolean" then
            return problem(ctx, 400, "stream must be a boolean.", "invalid_stream")
        end
        if request.n ~= nil and request.n ~= 1 then return problem(ctx, 400, "Only n=1 is supported.", "unsupported_parameter") end
        local limit = request.max_completion_tokens or request.max_tokens or engine.max_output
        if math.type(limit) ~= "integer" or limit < 1 or limit > engine.max_output then
            return problem(ctx, 400, "Requested output exceeds the server limit.", "invalid_token_limit")
        end
        local tools = request.tools or json.array()
        if not json.is_array(tools) or #tools > 32 then return problem(ctx, 400, "Expected a bounded tools array.", "invalid_tools") end
        if request.tool_choice == "none" then tools = json.array()
        elseif request.tool_choice ~= nil and request.tool_choice ~= "auto" then
            return problem(ctx, 400, "Supported tool choices are auto and none.", "unsupported_tool_choice")
        end
        if not engine.parse then
            if #tools > 0 then return problem(ctx, 400, "This model profile supports text only.", "tools_unavailable") end
            for _, message in ipairs(request.messages) do
                if message.tool_calls or message.role == "tool" then
                    return problem(ctx, 400, "This model profile supports text only.", "tools_unavailable")
                end
            end
        end
        local prepared, prompt
        if engine.submit_messages then prepared, prompt = true, request.messages
        else prepared, prompt = pcall(engine.prepare, request.messages, tools) end
        if not prepared then
            return problem(ctx, 400, "Messages or tool definitions are invalid for this model.", "invalid_prompt")
        end
        local meter
        if access then
            meter = access.begin(ctx, principal, engine.model, engine.trace)
            if not meter then
                return problem(ctx, 429, "Concurrent generation limit reached.", "concurrency_limit",
                    {["retry-after"] = "1"})
            end
        end
        local opened, ticket, prompt_tokens = pcall(engine.submit_messages or engine.submit, prompt, limit)
        if not opened then
            if tostring(ticket):find("context", 1, true) then
                if meter then meter.outcome = "rejected" end
                return problem(ctx, 400, "The prompt and reply exceed the model context.", "context_length_exceeded")
            end
            return problem(ctx, 500, "Could not start generation.", "generation_failed")
        end
        if not ticket then
            if meter then meter.outcome = "rejected" end
            return problem(ctx, 503, "Generation queue is full.", "model_busy", {["retry-after"] = "1"})
        end
        prompt_tokens = prompt_tokens or 0
        if not meter then return respond(ctx, engine, request, tools, ticket, prompt_tokens, limit) end
        meter.prompt_tokens, meter.output_tokens, meter.outcome = prompt_tokens, 0, "complete"
        local responded, result = pcall(respond, ctx, engine, request, tools, ticket, prompt_tokens, limit, meter)
        if not responded then
            meter.outcome = "failed"
            error(result, 0)
        end
        if meter.outcome == "complete" and not result then meter.outcome = "disconnected" end
        return result
    end))
end

return M
