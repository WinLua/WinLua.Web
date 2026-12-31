-- A response encoder. Input forms use bounded URL encoding.
local array_mt = {}
local null = {}
local function array(t) return setmetatable(t or {}, array_mt) end
local function is_array(t) return type(t) == "table" and getmetatable(t) == array_mt end
local function quote(s)
    assert(utf8.len(s), "invalid UTF-8")
    return '"' .. s:gsub('[%z\1-\31\\"]', function(c)
        return ('\\u%04x'):format(c:byte())
    end) .. '"'
end
local function encode(v, seen)
    if v == null then return "null" end
    if type(v) == "string" then return quote(v) end
    if type(v) == "boolean" then return tostring(v) end
    if type(v) == "number" then
        assert(math.abs(v) < math.huge, "invalid JSON number")
        return tostring(v)
    end
    assert(type(v) == "table", "unsupported JSON type")
    seen = seen or {}
    assert(not seen[v], "cycle in JSON response")
    seen[v] = true
    local list, out = getmetatable(v) == array_mt or #v > 0, {}
    for k,item in pairs(v) do
        if list then
            assert(math.type(k) == "integer" and k >= 1 and k <= #v, "invalid array key")
            out[k] = encode(item, seen)
        else
            assert(type(k) == "string", "expected object key")
            out[#out+1] = quote(k) .. ":" .. encode(item, seen)
        end
    end
    seen[v] = nil
    if list then return "[" .. table.concat(out, ",", 1, #v) .. "]" end
    return "{" .. table.concat(out, ",") .. "}"
end
local quote_byte, escape_byte = ('"\\'):byte(1, 2)
local array_open, array_close, object_open, object_close, colon, comma = ("[]{}:,"):byte(1, 6)
local minus, plus, decimal, zero, nine, lower_e, upper_e = ("-+.09eE"):byte(1, 7)
local whitespace = {[9]=true, [10]=true, [13]=true, [32]=true}
local escapes = {['"']='"', ['\\']='\\', ['/']='/', b='\b', f='\f', n='\n', r='\r', t='\t'}
local literals = { [("t"):byte()]={"true",true}, [("f"):byte()]={"false",false}, [("n"):byte()]={"null",null} }

local function invalid_json()
    error("invalid JSON", 0)
end

local function decode(s)
    if type(s) ~= "string" or not utf8.len(s) then invalid_json() end
    local i = 1
    local function token()
        local c = s:byte(i)
        while whitespace[c] do
            i = i + 1
            c = s:byte(i)
        end
        return c
    end
    local function hex4()
        local h = s:sub(i, i+3)
        if not h:match("^%x%x%x%x$") then invalid_json() end
        i = i + 4
        return tonumber(h, 16)
    end
    local function str()
        local parts, start = nil, i+1
        while true do
            -- Short unescaped strings need no intermediate table.
            local stop = s:find('[\0-\31\\"]', start)
            if not stop then invalid_json() end
            local c = s:byte(stop)
            if c == quote_byte then
                i = stop + 1
                local tail = s:sub(start, stop-1)
                if not parts then return tail end
                parts[#parts+1] = tail
                return table.concat(parts)
            end
            if c ~= escape_byte then invalid_json() end
            parts = parts or {}
            parts[#parts+1] = s:sub(start, stop-1)
            local e = s:sub(stop+1, stop+1)
            i = stop + 2
            if e == 'u' then
                local cp = hex4()
                if cp >= 0xd800 and cp <= 0xdbff then
                    if s:sub(i,i+1) ~= '\\u' then invalid_json() end
                    i = i + 2
                    local lo = hex4()
                    if lo < 0xdc00 or lo > 0xdfff then invalid_json() end
                    cp = 0x10000 + (cp-0xd800)*0x400 + lo-0xdc00
                elseif cp >= 0xdc00 and cp <= 0xdfff then invalid_json() end
                parts[#parts+1] = utf8.char(cp)
            else
                if not escapes[e] then invalid_json() end
                parts[#parts+1] = escapes[e]
            end
            start = i
        end
    end
    local function digits(at)
        local _, last = s:find("^[0-9]+", at)
        if not last then invalid_json() end
        return last + 1
    end
    local function number(c)
        local start = i
        if c == minus then i = i + 1 end
        local first = i
        i = digits(i)
        if i > first+1 and s:byte(first) == zero then invalid_json() end
        c = s:byte(i)
        if c == decimal then
            i = digits(i+1)
            c = s:byte(i)
        end
        if c == lower_e or c == upper_e then
            i = i + 1
            c = s:byte(i)
            if c == plus or c == minus then i = i + 1 end
            i = digits(i)
        end
        -- Keeping the original lexeme lets tonumber preserve Lua integers.
        local v = tonumber(s:sub(start, i-1))
        if not v or math.abs(v) == math.huge then invalid_json() end
        return v
    end
    local value
    value = function(depth)
        if depth > 64 then invalid_json() end
        local c = token()
        if c == quote_byte then return str() end
        if c == object_open or c == array_open then
            local list = c == array_open
            local close = list and array_close or object_close
            local t = list and array() or {}
            i = i + 1
            c = token()
            if c == close then i = i + 1; return t end
            while true do
                if list then
                    t[#t+1] = value(depth+1)
                else
                    if c ~= quote_byte then invalid_json() end
                    local key = str()
                    if t[key] ~= nil then invalid_json() end
                    if token() ~= colon then invalid_json() end
                    i = i + 1
                    t[key] = value(depth+1)
                end
                c = token()
                if c == close then i = i + 1; return t end
                if c ~= comma then invalid_json() end
                i = i + 1
                if not list then c = token() end
            end
        end
        if c == minus or (c and c >= zero and c <= nine) then return number(c) end
        local literal = literals[c]
        if literal and s:sub(i,i+#literal[1]-1) == literal[1] then
            i = i + #literal[1]
            return literal[2]
        end
        invalid_json()
    end
    local result = value(0)
    if token() ~= nil then invalid_json() end
    return result
end

return {encode=encode, array=array, decode=decode, null=null, is_array=is_array}
