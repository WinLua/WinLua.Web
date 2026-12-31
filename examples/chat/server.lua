local transport=require("web.transport")
local mode,path,port,stop=arg[1],arg[2],tonumber(arg[3] or 8080),arg[4]
assert((mode=="fake" or mode=="gguf") and path and port,
    "Usage: chat fake|gguf DATABASE [PORT [STOP_FILE]]")
local slots=4
local store,auth=require("examples.chat.providers")({
    path=path,storage=os.getenv("WEB_STORAGE"),sessions=os.getenv("WEB_SESSIONS"),
    identity=os.getenv("WEB_IDENTITY"),
    ttl=assert(tonumber(os.getenv("WEB_SESSION_TTL") or "3600"),"invalid session lifetime")
})
local model=require("examples.chat.inference")[mode](slots)
local app=require("examples.chat.app")(store,auth,model,mode,slots*2,nil,{sidebar_trial=os.getenv("WEB_CHAT_SIDEBAR_TRIAL")=="1"})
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
