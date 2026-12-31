local json = require("web.json")
local decode = json.decode

local long = string.rep("ordinary text 0123456789 ", 8192)
assert(decode('"' .. long .. '"') == long)
local unicode = utf8.char(0xE9, 0x4E2D, 0x1F642)
assert(decode('"' .. unicode .. '"') == unicode)
assert(decode([["\u00e9\u4e2d\ud83d\ude42"]]) == unicode)
assert(decode([["a\"b\\c\/\b\f\n\r\t"]]) == 'a"b\\c/\b\f\n\r\t')
assert(decode([["before\u0000after"]]) == "before\0after")
assert(decode('"' .. long .. '\\n' .. unicode .. '"') == long .. '\n' .. unicode)
local value = decode([[ {"key": [false, null, -12.5e+2], "empty": ""} ]])
assert(json.is_array(value.key) and value.key[1] == false and value.key[2] == json.null)
assert(value.key[3] == -1250 and value.empty == "")

local invalid = {
    '"unterminated', '"raw\nnewline"', '"raw\0nul"', '"\\q"', '"\\u123"',
    '"\\ud800"', '"\\udc00"', '"\\ud800\\u0041"',
    '"' .. string.char(0xFF) .. '"', '{"a":false,"a":1}',
    '[1,]', '{"x":1,}', '01', '1.', '1e', '1e9999', 'true false'
}
for _, input in ipairs(invalid) do
    local ok, err = pcall(decode, input)
    assert(not ok and tostring(err):find("invalid JSON", 1, true), "expected invalid JSON")
end
assert(not pcall(decode, nil))
assert(not pcall(decode, string.rep("[", 66) .. "0" .. string.rep("]", 66)))

local integers = decode("[9223372036854775807,-9223372036854775808,9007199254740993]")
for _, integer in ipairs(integers) do assert(math.type(integer) == "integer") end
assert(integers[1] == math.maxinteger and integers[2] == math.mininteger and integers[3] == 9007199254740993)
local numbers = decode("[ \t-0,\r-0.0,\n1E+2,1e-2 ]")
assert(math.type(numbers[1]) == "integer" and 1/numbers[2] == -math.huge)
assert(numbers[3] == 100 and numbers[4] == 0.01)
assert(not pcall(decode, '{"a":null,"\\u0061":0}'))
assert(not pcall(decode, '{"\\ud83d\\ude42":0,"🙂":1}'))
for _, input in ipairs({"-01", "1e+", "1e--1", "1.e2", "\v0", "0\f",
                        '"' .. string.char(0xf0, 0x80, 0x80, 0x80) .. '"'}) do
    assert(not pcall(decode, input), "expected invalid JSON")
end
