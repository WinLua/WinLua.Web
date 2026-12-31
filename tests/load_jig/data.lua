-- Deterministic synthetic business records and exact-size JSON requests.
local json = require "web.json"

local M = {}
local items = {}
for id = 1, 24 do
    items[id] = ('{"id":%d,"sku":"DEMO-%04d","inventory":{"available":%d,"reserved":%d,"warehouse":"sample"},'
        .. '"flags":["synthetic","local"]}'):format(id, id, 100 + 3 * id, id)
end
local encoded_items = "[" .. table.concat(items, ",") .. "]"
local expected_items = json.decode(encoded_items)
local alphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
local fillers = {}

function M.message(sequence, bytes)
    assert(math.type(sequence) == "integer" and sequence > 0, "expected a positive sequence")
    assert(math.type(bytes) == "integer" and bytes <= 512 * 1024, "invalid request size")
    local prefix = ('{"id":%d,"items":%s,"payload":"'):format(sequence, encoded_items)
    local length = bytes - #prefix - 2
    assert(length >= 0, "request size too small for the fixture")
    local payload = fillers[length]
    if not payload then
        payload = alphabet:rep(math.ceil(length / #alphabet)):sub(1, length)
        fillers[length] = payload
    end
    return prefix .. payload .. '"}', payload, expected_items
end

return M
