-- A response encoder. Input forms use bounded URL encoding.
local array_mt = {}
local function array(t) return setmetatable(t or {}, array_mt) end
local function quote(s)
    assert(utf8.len(s), "invalid UTF-8")
    return '"' .. s:gsub('[%z\1-\31\\"]', function(c)
        return ('\\u%04x'):format(c:byte())
    end) .. '"'
end
local function encode(v, seen)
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
return {encode=encode, array=array}
