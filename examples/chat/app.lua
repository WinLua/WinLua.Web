local web = require("web")
local cq = require("cqueues")

local function read(name)
    return require("web_native").resource("examples/chat/" .. name)
end

return function(store, auth, model, mode, limit, acquire)
    local app = web.new({
        clock = cq.monotime, services = {store = store, model = model},
        views = {["index.lp"] = read("views/index.lp")},
        logger = function(event)
            if not event.ok then io.stderr:write("Request failed (", event.id, ")\n") end
        end
    })
    app:get("/", function(ctx) return ctx:render("index.lp") end)
    app:asset("/chat.js", "text/javascript; charset=utf-8", read("public/chat.js"))
    app:asset("/chat.css", "text/css; charset=utf-8", read("public/chat.css"))
    app:get("/health", function(ctx) return ctx:json({status = "ok"}) end)
    auth:mount(app, mode)
    require("examples.chat.controller").mount(app, auth, limit, acquire)
    return app
end
