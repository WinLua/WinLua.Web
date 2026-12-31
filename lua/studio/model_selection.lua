local M = {}
local Selector = {}
Selector.__index = Selector
function M.new(registry, aliases, default)
    local allowed = {}
    for _, alias in ipairs(aliases) do allowed[alias]=true end
    assert(allowed[default], "invalid default model")
    return setmetatable({registry=registry, aliases=aliases, allowed=allowed, default=default}, Selector)
end
function Selector:resolve(alias)
    alias = alias or self.default
    assert(self.allowed[alias], "unknown chat model")
    return assert(self.registry:resolve(alias, "chat"))
end
function Selector:valid(alias) return type(alias)=="string" and self.allowed[alias] == true end
return M
