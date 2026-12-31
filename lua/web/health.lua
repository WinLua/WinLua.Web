-- Health routes expose only status. Metrics require an explicit operator check.
local M = {}
local Health = {}
Health.__index = Health

function Health:drain(value)
    assert(type(value) == "boolean", "expected drain boolean")
    self._draining = value
end

function Health:is_draining()
    return self._draining
end

function Health:ready()
    if self._draining then return false end
    if not self._dependency then return true end
    local ok, ready = pcall(self._dependency)
    return ok and ready == true
end

function M.install(app, options)
    options = options or {}
    assert(options.ready == nil or type(options.ready) == "function", "expected readiness function")
    assert(options.authorize == nil or type(options.authorize) == "function", "expected authorization function")
    local health = setmetatable({_draining=false, _dependency=options.ready}, Health)
    app:get("/health/live", function(ctx)
        return ctx:json({status="alive"})
    end)
    app:get("/health/ready", function(ctx)
        if health:ready() then return ctx:json({status="ready"}) end
        return ctx:json({status="unready"}, 503)
    end)
    if options.metrics then
        app:get("/metrics", function(ctx)
            local ok, allowed = pcall(options.authorize or function() return false end, ctx)
            if not ok or allowed ~= true then return ctx:error(403, "Forbidden.\n") end
            return ctx:json(options.metrics:snapshot())
        end)
    end
    app._health = health
    return health
end

return M
