local transport = require("web.transport")
local app = require("web").new()
local sent = 0
local block = string.rep("a",16384)
app:get("/pressure",function(ctx)
    if not ctx:start() then return end
    for _=1,8192 do
        if not ctx:write(block) then return end
        sent=sent+#block
    end
    ctx:finish()
end)
app:get("/health",function(ctx) return ctx:json({bytes=sent}) end)
local stop=assert(arg[1])
transport.serve(app,{port=0,timeout=0.4,
    on_listen=function(port) print(port) io.stdout:flush() end,
    should_stop=function()
        local f=io.open(stop,"rb")
        if f then f:close() return true end
    end})
