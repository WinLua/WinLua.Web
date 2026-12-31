local M = {}

function M.new(repository, acquire, clock)
    return {
        authenticate = function(ctx)
            return repository:authenticate(ctx.request.headers.authorization)
        end,
        begin = function(ctx, principal, model, trace)
            if not acquire(ctx, principal.user_id) then return nil end
            local started = clock()
            local id = repository:begin(principal, model, trace)
            local result = {outcome = "failed"}
            ctx:defer(function()
                repository:finish(id, result, math.floor((clock() - started) * 1000))
            end)
            return result
        end
    }
end

return M
