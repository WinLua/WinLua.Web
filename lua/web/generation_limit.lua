local M = {}

function M.new(limit)
    assert(math.type(limit) == "integer" and limit > 0, "invalid per-user generation limit")
    local active = {}
    return function(ctx, user_id)
        local count = active[user_id] or 0
        if count >= limit then return false end
        active[user_id] = count + 1
        ctx:defer(function()
            local left = active[user_id] - 1
            active[user_id] = left > 0 and left or nil
        end)
        return true
    end
end

return M
