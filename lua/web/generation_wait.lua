-- One readiness hub per active cqueues controller.
local cq = require("cqueues")
local M = {}

function M.configure(supported)
    local mode = os.getenv("WEB_GENERATION_WAKEUP") or "auto"
    assert(mode == "auto" or mode == "timer" or mode == "wake", "Invalid WEB_GENERATION_WAKEUP")
    if mode == "timer" then return nil end

    local available, wakeup = false, nil
    if supported then available, wakeup = pcall(require, "cqueues.wakeup") end
    if not available then
        assert(mode == "auto", "Wake mode requires wake-enabled Torch-N and cqueues-n builds")
        return nil
    end

    local hubs = {}
    return function(ticket)
        local loop = assert(cq.running(), "Generation must run in a cqueues controller")
        local current = hubs[loop]
        if not current then
            current = {hub = wakeup.new(loop), count = 0}
            hubs[loop] = current
        end
        local subscription
        local function release()
            if subscription then
                subscription:close()
                subscription = nil
                current.count = current.count - 1
            end
            if current.count == 0 and hubs[loop] == current then
                hubs[loop] = nil
                current.hub:close()
            end
        end
        local ok, err = pcall(function()
            subscription = current.hub:subscribe()
            current.count = current.count + 1
            ticket:on_ready(subscription.producer)
        end)
        if not ok then
            release()
            error(err, 0)
        end
        return {
            wait = function(_, timeout) return subscription:wait(timeout) end,
            close = release
        }
    end
end

return M
