-- The composition root is the only place that selects production adapters.
-- A site may inject another repository, identity verifier or session store.
local function contract(provider, methods)
    assert(type(provider)=="table","provider must be an object")
    for name in methods:gmatch("%S+") do
        assert(type(provider[name])=="function","missing provider method "..name)
    end
    return provider
end

return function(options)
    local storage = options.storage or "sqlite"
    local session = options.sessions or "memory"
    local identity = options.identity or "password"
    local ttl = options.ttl or 3600
    assert(math.type(ttl)=="integer" and ttl>0,"invalid session lifetime")
    assert(storage=="sqlite" or type(storage)=="table","unknown storage provider")
    if session~="memory" then contract(session,"create get refresh revoke revoke_all") end
    if identity~="password" then contract(identity,"verify") end
    local store = storage=="sqlite" and require("examples.chat.store").open(options.path) or storage
    contract(store,"recover close create get delete list begin_turn finish_turn abandon")
    local accounts=contract(options.accounts or store,"lookup verify hash")
    local random=options.random or function(n) return store:random(n) end
    local config={accounts=accounts,random=random,ttl=ttl,origin=options.origin}
    if session~="memory" then config.sessions=session end
    if identity~="password" then config.identity=identity end
    return store,require("web.auth").new(config)
end
