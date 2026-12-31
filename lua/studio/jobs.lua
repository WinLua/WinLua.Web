-- HTTP boundary. Authentication must enforce CSRF for cookie-authenticated writes.
local json = require("web.json")
local M = {}
local function response(ctx, value, status, message)
    if value == nil then return ctx:error(status or 500, message or "Job request failed") end
    if type(value) == "table" then
        if value.inputs then value.inputs = json.array(value.inputs) end
        if value.outputs then value.outputs = json.array(value.outputs) end
    end
    return ctx:json(value)
end
function M.mount(app, options)
    local controller = assert(options.controller)
    local authenticate = assert(options.authenticate)
    local function scope(ctx, write)
        return authenticate(ctx, write)
    end
    local function guarded(write, fn)
        return function(ctx)
            local principal, status, message = scope(ctx, write)
            if not principal then return ctx:error(status or 401, message or "Authentication required") end
            return fn(ctx, principal)
        end
    end
    app:post("/api/jobs", guarded(true, function(ctx, principal)
        if (ctx.request.headers["content-type"] or ""):lower() ~= "application/json" then
            return ctx:error(415, "Expected application/json")
        end
        local ok, body = pcall(json.decode, ctx.request.body or "")
        if not ok then return ctx:error(400, "Invalid JSON") end
        return response(ctx, controller:create(principal, body))
    end))
    app:put("/api/jobs/:id/inputs/:name", guarded(true, function(ctx, principal)
        local h = ctx.request.headers
        return response(ctx, controller:upload(principal, ctx.params.id, ctx.params.name,
            ctx.request.body or "", h["content-type"], h["x-content-sha256"]))
    end))
    app:post("/api/jobs/:id/submit", guarded(true, function(ctx, principal)
        return response(ctx, controller:submit(principal, ctx.params.id))
    end))
    app:get("/api/jobs/:id", guarded(false, function(ctx, principal)
        return response(ctx, controller:get(principal, ctx.params.id))
    end))
    app:get("/api/jobs/:id/outputs/:name", guarded(false, function(ctx, principal)
        local bytes, descriptor, message = controller:output(principal, ctx.params.id, ctx.params.name)
        if bytes == nil then return ctx:error(descriptor or 500, message or "Output unavailable") end
        return ctx:send(200, bytes, descriptor.media_type, {["x-content-sha256"]=descriptor.digest})
    end))
    app:get("/api/jobs/:id/trace", guarded(false, function(ctx, principal)
        return response(ctx, controller:trace(principal, ctx.params.id))
    end))
    if options.browser then
        local native = require("web_native")
        app:get("/studio/jobs", guarded(false, function(ctx)
            return ctx:send(200, native.resource("examples/studio/views/jobs.lp"), "text/html; charset=utf-8")
        end))
        app:asset("/studio/jobs.js", "text/javascript; charset=utf-8", native.resource("examples/studio/public/jobs.js"))
    end
    return app
end
return M
