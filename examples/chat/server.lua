local web=require("web")
local transport=require("web.transport")
local cq=require("cqueues")
local mode,path,port,stop=arg[1],arg[2],tonumber(arg[3] or 8080),arg[4]
assert((mode=="fake" or mode=="gguf") and path and port,
    "Usage: chat fake|gguf DATABASE [PORT [STOP_FILE]]")
local slots=4
local function read(name)
    return require("web_native").resource("examples/chat/"..name)
end
local store,auth=require("examples.chat.providers")({
    path=path,storage=os.getenv("WEB_STORAGE"),sessions=os.getenv("WEB_SESSIONS"),
    identity=os.getenv("WEB_IDENTITY"),
    ttl=assert(tonumber(os.getenv("WEB_SESSION_TTL") or "3600"),"invalid session lifetime")
})
local model=require("examples.chat.inference")[mode](slots)
local app=web.new({
    clock=cq.monotime,services={store=store,model=model},
    views={["index.lp"]=read("views/index.lp")},
    logger=function(event)
        if not event.ok then io.stderr:write("Request failed (",event.id,")\n") end
    end
})
app:get("/",function(ctx) return ctx:render("index.lp") end)
app:asset("/chat.js","text/javascript; charset=utf-8",read("public/chat.js"))
app:asset("/chat.css","text/css; charset=utf-8",read("public/chat.css"))
app:get("/health",function(ctx) return ctx:json({status="ok"}) end)
auth:mount(app,mode)
require("examples.chat.controller").mount(app,auth,slots*2)
transport.serve(app,{
    port=port,max_body=4096,max_connections=32,
    on_listen=function(bound)
        store:recover()
        print("Listening on http://127.0.0.1:"..bound)
        io.stdout:flush()
    end,
    should_stop=stop and function()
        local file=io.open(stop,"rb")
        if file then file:close() return true end
    end
})
store:close()
