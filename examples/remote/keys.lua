local path, command, value, label, days = table.unpack(arg)
assert(path and value and (
    command == "issue" and (#arg == 4 or #arg == 5) or
    (command == "list" or command == "revoke" or command == "usage") and #arg == 3),
    "Usage: api_keys DATABASE issue USER LABEL [DAYS] | list USER | revoke KEY_ID | usage USER")
local store = require("examples.chat.store").open(path)
local keys = require("examples.remote.repository").new(store.db)
local json = require("web.json")
local ok, result = pcall(function()
    if command == "issue" then
        local lifetime = days and assert(tonumber(days), "invalid key lifetime")
        return keys:issue(value, label, lifetime)
    elseif command == "revoke" then
        assert(keys:revoke(value), "key already revoked or unknown")
        return "Key revoked."
    elseif command == "list" then
        return json.encode(json.array(keys:list(value)))
    else
        return json.encode(json.array(keys:usage(value)))
    end
end)
store:close()
if not ok then error(result, 0) end
print(result)
