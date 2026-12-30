-- Exercise the route, controller and trusted Lua Page documented in README.md.
local file <close> = assert(io.open("README.md","r"))
local source=file:read("a")
local routes,controller=source:match("```lua\n(.-)\n```.-```lua\n(.-)\n```")
local view=assert(source:match("```html\n(.-)\n```"))
local chat=assert(load(controller,"controller","t",{}))()
local register=assert(load(routes,"routes","t",{require=function(name)
    assert(name=="controllers.chat")
    return chat
end}))()
local store={}
function store:get(owner,id)
    assert(owner==1 and id=="42")
    return {title="Private",messages={{role="user",content="<test>"}}}
end
local app=require("web").new({services={store=store},views={["chat.lp"]=view}})
register(app,{required=function(ctx,next) ctx.user={id=1} return next() end})
local response={}
function response:send(code,text) self.code,self.text,self.started=code,text,true end
app:handle({method="GET",target="/chat/42",headers={}},response)
assert(response.code==200 and response.text:find("&lt;test&gt;",1,true))
print("README route, controller and page passed")
