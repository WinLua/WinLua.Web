-- Isolated local Studio application for the mixed-load jig.
local M = {}
function M.open(options)
    assert(type(options.path) == "string" and type(options.host) == "string" and options.id)
    local instance = require("examples.studio.app").open({
        path=options.path, fixture=true, local_only=true,
        defaults={svm="svm-a", cnn="cnn", ["local-chat"]="chat-local"}
    })
    local ok, seed = pcall(function()
        instance.initialize()
        local name = "jig-" .. tostring(options.id)
        assert(not instance.store:lookup(name), "Studio fixture requires a fresh database")
        instance.store:add_user(name, instance.store:random(32))
        local token = instance.repository:issue(name, "Local benchmark", 1)
        return {token=token, host=options.host, id=options.id}
    end)
    if not ok then instance.close(); error(seed, 0) end
    return {
        app=instance.app, seed=seed,
        verify=function()
            assert(instance.repository:authenticate("Bearer " .. seed.token), "fixture key unavailable")
            for alias, operation in pairs({svm="predict", cnn="predict", ["local-chat"]="chat"}) do
                assert(instance.registry:resolve(alias, operation), "fixture model unavailable: " .. alias)
            end
            return true
        end,
        close=instance.close
    }
end
return M
