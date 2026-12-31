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
local function decode(s)
    local function fail() error("invalid JSON", 0) end
    if type(s) ~= "string" or not utf8.len(s) then fail() end
    local i, n = 1, #s
    local function peek() return s:sub(i, i) end
    local function ws()
        while i <= n and s:sub(i,i):match("[ \t\r\n]") do i = i + 1 end
    end
    local function hex4()
        local h = s:sub(i, i+3)
        if #h ~= 4 or not h:match("^%x%x%x%x$") then fail() end
        i = i + 4
        return tonumber(h, 16)
    end
    local escapes = {['"']='"', ['\\']='\\', ['/']='/', b='\b', f='\f', n='\n', r='\r', t='\t'}
    local function str()
        if peek() ~= '"' then fail() end
        i = i + 1
        local parts, start = {}, i
        while true do
            -- Scan ordinary bytes in one operation. Only escapes, quotes and
            -- control bytes need to be handled individually.
            i = s:find('[%z\1-\31\\"]', i)
            if not i then fail() end
            local c = peek()
            if c == '"' then
                parts[#parts+1] = s:sub(start, i-1)
                i = i + 1
                return table.concat(parts)
            elseif c == '\\' then
                parts[#parts+1] = s:sub(start, i-1)
                i = i + 1
                local e = peek()
                i = i + 1
                if e == 'u' then
                    local cp = hex4()
                    if cp >= 0xd800 and cp <= 0xdbff then
                        if s:sub(i,i+1) ~= '\\u' then fail() end
                        i = i + 2
                        local lo = hex4()
                        if lo < 0xdc00 or lo > 0xdfff then fail() end
                        cp = 0x10000 + (cp-0xd800)*0x400 + lo-0xdc00
                    elseif cp >= 0xdc00 and cp <= 0xdfff then fail() end
                    parts[#parts+1] = utf8.char(cp)
                else
                    if not escapes[e] then fail() end
                    parts[#parts+1] = escapes[e]
                end
                start = i
            else
                fail()
            end
        end
    end
    local function digit() return peek():match("^%d$") ~= nil end
    local function number()
        local start = i
        if peek() == '-' then i = i + 1 end
        if peek() == '0' then
            i = i + 1
        elseif digit() then
            repeat i = i + 1 until not digit()
        else fail() end
        if peek() == '.' then
            i = i + 1
            if not digit() then fail() end
            repeat i = i + 1 until not digit()
        end
        if peek() == 'e' or peek() == 'E' then
            i = i + 1
            if peek() == '+' or peek() == '-' then i = i + 1 end
            if not digit() then fail() end
            repeat i = i + 1 until not digit()
        end
        local v = tonumber(s:sub(start, i-1))
        if not v or math.abs(v) == math.huge then fail() end
        return v
    end
    local value
    value = function(depth)
        if depth > 64 then fail() end
        ws()
        local c = peek()
        if c == '"' then return str() end
        if c == '{' or c == '[' then
            local list = c == '['
            local close = list and ']' or '}'
            local t = list and array() or {}
            i = i + 1
            ws()
            if peek() == close then i = i + 1; return t end
            while true do
                if list then
                    t[#t+1] = value(depth+1)
                else
                    ws()
                    local key = str()
                    if t[key] ~= nil then fail() end
                    ws()
                    if peek() ~= ':' then fail() end
                    i = i + 1
                    t[key] = value(depth+1)
                end
                ws()
                if peek() == close then i = i + 1; return t end
                if peek() ~= ',' then fail() end
                i = i + 1
            end
        end
        for _, literal in ipairs({{"true",true},{"false",false},{"null",null}}) do
            if s:sub(i,i+#literal[1]-1) == literal[1] then
                i = i + #literal[1]
                return literal[2]
            end
        end
        if c == '-' or digit() then return number() end
        fail()
    end
    local result = value(0)
    ws()
    if i <= n then fail() end
    return result
end
return {encode=encode, array=array, decode=decode, null=null, is_array=is_array}
