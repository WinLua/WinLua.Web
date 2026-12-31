local web = require("web")
local cq = require("cqueues")

local function read(name)
    return require("web_native").resource("examples/chat/" .. name)
end

return function(store, auth, model, mode, limit, acquire, options)
    local trial = options and options.sidebar_trial == true
    local views = {["index.lp"] = read("views/index.lp")}
    if trial then
        for _, name in ipairs({"panel", "chat-list", "chat-summary"}) do
            views["components/" .. name .. ".lp"] = read("views/components/" .. name .. ".lp")
        end
    end
    local app = web.new({
        clock = cq.monotime, services = {store = store, model = model},
        views = views,
        logger = function(event)
            if not event.ok then io.stderr:write("Request failed (", event.id, ")\n") end
        end
    })
    app:get("/", function(ctx) return ctx:render("index.lp", {trial_enabled = trial}) end)
    if trial then
        local function items(owner)
            local result = {}
            for i, chat in ipairs(store:list(owner)) do
                result[i] = {id = chat.id, title = chat.title}
            end
            return result
        end
        app:get("/ui/chats", auth.required, function(ctx)
            local chats = items(ctx.user.id)
            if not auth:valid(ctx) then return ctx:error(401, "Sign in required") end
            return ctx:render("components/chat-list.lp", {chats = chats})
        end)
        app:get("/ui/studio", auth.required, function(ctx)
            local sidebar = ctx.query.sidebar
            if sidebar ~= "fetch" and sidebar ~= "htmx" then
                return ctx:error(400, "Choose fetch or htmx.")
            end
            local chats = items(ctx.user.id)
            if not auth:valid(ctx) then return ctx:error(401, "Sign in required") end
            return ctx:render("index.lp", {
                trial_enabled = true, sidebar = sidebar, chats = chats,
                session_key = ctx.session.csrf
            })
        end)
        app:asset("/vendor/htmx-2.0.11/htmx.min.js", "text/javascript; charset=utf-8",
            read("public/vendor/htmx-2.0.11/htmx.min.js"))
    end
    app:asset("/chat.js", "text/javascript; charset=utf-8", read("public/chat.js"))
    app:asset("/chat.css", "text/css; charset=utf-8", read("public/chat.css"))
    app:get("/health", function(ctx) return ctx:json({status = "ok"}) end)
    auth:mount(app, mode)
    require("examples.chat.controller").mount(app, auth, limit, acquire)
    return app
end
