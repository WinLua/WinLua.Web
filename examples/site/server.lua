local web = require "web"
local transport = require "web.transport"
local cq = require "cqueues"
local port = assert(tonumber(arg[1] or "8080"), "invalid port")
local stop_file = arg[2]
local app = web.new({
    clock = cq.monotime,
    views = {["index.lp"] = '<!doctype html><html><head><title>WinLua.Web</title></head><body><h1>Hello, <?= name ?>!</h1></body></html>'}
})
app:get("/", function(ctx)
    return ctx:render("index.lp", {name=ctx.query.name or "world"})
end)
app:get("/health", function(ctx)
    return ctx:json({status="ok"})
end)
app:get("/stream", function(ctx)
    if not ctx:start() then return end
    for i=1,6 do
        if not ctx:write("chunk " .. i .. "\n") then return end
        if i < 6 then cq.sleep(0.1) end
    end
    ctx:finish()
end)
transport.serve(app, {
    port=port, max_body=4096,
    on_listen=function(bound)
        print("Listening on http://127.0.0.1:" .. bound)
        io.stdout:flush()
    end,
    should_stop=function()
        if not stop_file then return false end
        local f = io.open(stop_file, "rb")
        if f then f:close(); return true end
        return false
    end
})
