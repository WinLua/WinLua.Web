-- Named templates are trusted application code. Request input never selects a file.
local function escape(value)
    return (tostring(value):gsub("[&<>\"']", {
        ["&"]="&amp;", ["<"]="&lt;", [">"]="&gt;", ['"']="&quot;", ["'"]="&#39;"
    }))
end

local function chat_id(value)
    assert(type(value) == "string" and #value == 32 and value:match("^[0-9a-f]+$"),
        "invalid conversation ID")
    return escape(value)
end

local function line_at(source, pos)
    local _, count = source:sub(1, pos - 1):gsub("\n", "")
    return count + 1
end

-- Track comments and raw text solely for the typed attribute directive.
-- Ordinary Lua Pages interpolation keeps its existing scanner and behavior.
local raw_elements = {textarea=true, title=true, xmp=true, iframe=true, noembed=true,
    noframes=true, noscript=true, plaintext=true}
local function scan_typed_context(text, state)
    local lower, i = text:lower(), 1
    while i <= #text do
        if state.comment then
            local _, last = lower:find("-->", i, true)
            if not last then return end
            state.comment, i = false, last + 1
        elseif state.raw then
            if state.raw == "plaintext" then return end
            local first = lower:find("</" .. state.raw .. "[%s/>]", i)
            if not first then return end
            state.raw, i = nil, first
        else
            local ch = text:sub(i, i)
            if state.quote then
                if ch == state.quote then state.quote = nil end
            elseif state.tag then
                if ch == '"' or ch == "'" then
                    state.quote = ch
                elseif ch == ">" then
                    if raw_elements[state.tag] then
                        state.raw = state.tag
                    end
                    state.tag = nil
                end
            elseif lower:sub(i, i + 3) == "<!--" then
                state.comment, i = true, i + 3
            elseif ch == "<" then
                state.tag = lower:sub(i):match("^<([%a][%w%-]*)[%s/>]") or
                    lower:sub(i):match("^<(/[%a][%w%-]*)[%s/>]")
            end
            i = i + 1
        end
    end
end

local function compile(name, source)
    local code, lines = {}, {}
    local function add(text, line)
        code[#code + 1] = text
        lines[#lines + 1] = line
        for _ in text:gmatch("\n") do
            line = line + 1
            lines[#lines + 1] = line
        end
    end
    local function fail(pos, reason)
        error(("%s:%d: %s"):format(name, line_at(source, pos), reason), 0)
    end
    add("return function(_ENV, emit, escape, include, chat_id)", 1)
    local pos, in_tag, quoted, malformed_tag = 1, false, nil, false
    local typed_context = {}
    while true do
        local start, stop, block = source:find("<%?(.-)%?>", pos)
        local literal = source:sub(pos, start and start - 1 or -1)
        local unclosed = literal:find("<?", 1, true)
        if unclosed then fail(pos + unclosed - 1, "unterminated template directive") end
        local checked = literal:lower():gsub('<script src="/[%w_./%-]+" defer></script>', "")
        if checked:find("<%s*script[%s/>]") then fail(pos, "only external scripts allowed") end
        if checked:find("<%s*style[%s/>]") then fail(pos, "use external stylesheets") end
        for ch in literal:gmatch("[<>\"']") do
            if quoted then
                if ch == quoted then quoted = nil end
            elseif in_tag and (ch == "'" or ch == '"') then
                quoted = ch
            elseif ch == "<" then
                if in_tag then malformed_tag = true end
                in_tag = true
            elseif ch == ">" then
                in_tag, malformed_tag = false, false
            end
        end
        scan_typed_context(literal, typed_context)
        add(("emit(%q)"):format(literal), line_at(source, pos))
        if not start then break end
        local id_expr = block:match("^chat%-id%s+(.+)$")
        if id_expr then
            -- The directive must fill the entire quoted attribute on this exact tag.
            if typed_context.comment or typed_context.raw or typed_context.tag ~= "button" or
                not in_tag or malformed_tag or quoted ~= '"' or
                not literal:match('<button%s+data%-chat%-id="$') or
                not source:sub(stop + 1):match('^"%s*>') then
                fail(start, "chat-id requires a button data-chat-id attribute")
            end
            add("emit(chat_id(" .. id_expr .. "))", line_at(source, start))
        else
            if in_tag then fail(start, "template interpolation is limited to HTML text") end
            if block:sub(1, 1) == "=" then
                add("emit(escape(" .. block:sub(2) .. "))", line_at(source, start))
            else
                if not block:match("^lua%s") then fail(start, "unknown template directive") end
                add(block:sub(4), line_at(source, start))
            end
        end
        pos = stop + 1
    end
    add("end", line_at(source, #source + 1))
    local chunk, err = load(table.concat(code, "\n"), "@" .. name, "t", {})
    if not chunk then
        local generated = tonumber(err:match(":(%d+):"))
        error(("%s:%d: template compilation failed"):format(name, lines[generated] or 1), 0)
    end
    return {render = chunk(), lines = lines}
end

return function(templates)
    local cache, sources = {}, {}
    for name, text in pairs(templates) do
        cache[name] = compile(name, text)
        sources["@" .. name] = cache[name].lines
    end
    local cycle, unknown = {}, {}
    return function(name, data)
        local active, output, chain = {}, {}, {}
        local function emit(text) output[#output + 1] = text end
        local function include(key, values)
            if active[key] then error(cycle, 0) end
            local view = cache[key]
            if not view then error(unknown, 0) end
            active[key] = true
            chain[#chain + 1] = key
            local env = {ipairs=ipairs, pairs=pairs, tostring=tostring, assert=assert, type=type}
            for k, v in pairs(values or data or {}) do env[k] = v end
            view.render(env, emit, escape, function(child, vars)
                include(child, vars or values)
            end, chat_id)
            chain[#chain] = nil
            active[key] = nil
        end
        local function diagnose(err)
            local locations = {}
            local level = 2
            while true do
                local info = debug.getinfo(level, "Sl")
                if not info then break end
                local map = sources[info.source]
                if map and map[info.currentline] then
                    locations[#locations + 1] = info.source:sub(2) .. ":" .. map[info.currentline]
                end
                level = level + 1
            end
            local reason = err == cycle and "template include cycle" or
                err == unknown and "unknown view" or "template execution failed"
            if #locations > 0 then reason = locations[1] .. ": " .. reason end
            if #chain > 0 then reason = reason .. " (include chain: " .. table.concat(chain, " -> ") .. ")" end
            return reason
        end
        local ok, err = xpcall(function() include(name, data) end, diagnose)
        if not ok then error(err, 0) end
        return table.concat(output)
    end
end
