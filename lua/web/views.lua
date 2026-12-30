-- Named templates are trusted application code. Request input never selects a file.
local function escape(value)
    return (tostring(value):gsub("[&<>\"']", {
        ["&"]="&amp;", ["<"]="&lt;", [">"]="&gt;", ['"']="&quot;", ["'"]="&#39;"
    }))
end

local function compile(name, source)
    local code = {"return function(_ENV, emit, escape, include)"}
    local pos, in_tag, quoted = 1, false, nil
    while true do
        local start, stop, block = source:find("<%?(.-)%?>", pos)
        local literal = source:sub(pos, start and start-1 or -1)
        -- Keep executable and style contexts external to the templates.
        local checked = literal:lower():gsub('<script src="/[%w_./%-]+" defer></script>', "")
        assert(not checked:find("<%s*script[%s/>]"), "only external scripts allowed")
        assert(not checked:find("<%s*style[%s/>]"), "use external stylesheets")
        for ch in literal:gmatch("[<>\"']") do
            if quoted then
                if ch == quoted then quoted = nil end
            elseif in_tag and (ch == "'" or ch == '"') then
                quoted = ch
            elseif ch == "<" or ch == ">" then
                in_tag = ch == "<"
            end
        end
        code[#code+1] = ("emit(%q)"):format(literal)
        if not start then break end
        assert(not in_tag, "template interpolation is limited to HTML text")
        if block:sub(1,1) == "=" then
            code[#code+1] = "emit(escape(" .. block:sub(2) .. "))"
        else
            assert(block:match("^lua%s"), "unknown template directive")
            code[#code+1] = block:sub(4)
        end
        pos = stop + 1
    end
    code[#code+1] = "end"
    return assert(load(table.concat(code, "\n"), "@" .. name, "t", {}))()
end

return function(templates)
    local cache = {}
    for name, text in pairs(templates) do cache[name] = compile(name, text) end
    return function(name, data)
        local active, output = {}, {}
        local function emit(text) output[#output+1] = text end
        local function include(key, values)
            assert(not active[key], "template include cycle")
            local render = assert(cache[key], "unknown view")
            active[key] = true
            local env = {ipairs=ipairs, pairs=pairs, tostring=tostring}
            for k,v in pairs(values or data or {}) do env[k] = v end
            render(env, emit, escape, function(child, vars) include(child, vars or values) end)
            active[key] = nil
        end
        include(name, data)
        return table.concat(output)
    end
end
