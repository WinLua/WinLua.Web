local web = require "web"
local function request(app, method, target, body, headers)
    local res = {started=false, finished=false}
    function res:send(status, data, fields)
        assert(not self.started)
        self.started, self.finished, self.status, self.body, self.headers = true, true, status, data, fields
        return true
    end
    function res:start(status, fields)
        assert(not self.started)
        self.started, self.status, self.headers, self.body = true, status, fields, ""
        return true
    end
    function res:write(chunk) self.body = self.body .. chunk; return true end
    function res:finish() self.finished = true; return true end
    app:handle({method=method, target=target, body=body or "", headers=headers or {}}, res)
    return res
end
local events, logs = {}, {}
local app = web.new({services={value=42}, clock=function() return 1 end,
    logger=function(event) logs[#logs+1] = event end,
    views={["index.lp"]="<p><?= name ?></p>"}})
app:use(function(ctx, next)
    events[#events+1] = "global"
    ctx:defer(function() events[#events+1] = "cleanup" end)
    return next()
end)
app:get("/items/:id", function(ctx) return ctx:send(200, ctx.params.id) end)
app:get("/items/new", function(ctx) return ctx:send(200, "literal") end)
assert(not pcall(function() app:get("/items/:other", function() end) end))
app:get("/view", function(ctx) return ctx:render("index.lp", {name=ctx.query.name}) end)
app:post("/form", function(ctx) return ctx:json({name=ctx:form().name}) end)
app:group("/private", function(ctx, next)
    events[#events+1] = "group"
    if ctx.query.token ~= "yes" then return ctx:error(403, "denied") end
    return next()
end, function(group)
    group:get("/:id", function(ctx)
        events[#events+1] = "handler"
        return ctx:send(200, tostring(ctx.services.value) .. ctx.params.id)
    end)
end)
app:get("/failure", function(ctx)
    ctx:defer(function() events[#events+1] = "inner cleanup" end)
    error("secret")
end)
app:get("/stream", function(ctx)
    ctx:start()
    ctx:write("a")
    ctx:write("b")
    ctx:finish()
end)
app:asset("/asset.css", "text/css", "body{}")
app:group("/outer", function(outer)
    outer:group("/inner", function(inner)
        inner:get("/", function(ctx) return ctx:redirect("/items/new?from=here") end)
    end)
end)
assert(request(app, "GET", "/items/new").body == "literal")
assert(request(app, "GET", "/items/a%20b").body == "a b")
assert(request(app, "GET", "/items/%2f").status == 400)
assert(request(app, "GET", "/items/%zz").status == 400)
assert(request(app, "GET", "/items/..").status == 400)
assert(request(app, "GET", "/items/new?x=y#fragment").status == 400)
assert(request(app, "GET", "/missing").status == 404)
local wrong = request(app, "POST", "/items/new")
assert(wrong.status == 405 and wrong.headers.allow == "GET, HEAD")
assert(request(app, "GET", "/view?name=%3Cscript%3E").body == "<p>&lt;script&gt;</p>")
assert(request(app, "GET", "/view?name=a&name=b").status == 400)
assert(request(app, "POST", "/form", "name=hello+world", {["content-type"]="application/x-www-form-urlencoded"}).body:find("hello world", 1, true))
assert(request(app, "POST", "/form", "name=%ff", {["content-type"]="application/x-www-form-urlencoded"}).status == 400)
assert(request(app, "POST", "/form", "name=a%0D%0Ab%09c", {["content-type"]="application/x-www-form-urlencoded"}).status == 200)
local redirect = request(app, "GET", "/outer/inner")
assert(redirect.status == 303 and redirect.headers.location == "/items/new?from=here")
events = {}
assert(request(app, "GET", "/private/7").status == 403)
assert(table.concat(events, ",") == "global,group,cleanup")
events = {}
assert(request(app, "GET", "/private/7?token=yes").body == "427")
assert(table.concat(events, ",") == "global,group,handler,cleanup")
events = {}
local failure = request(app, "GET", "/failure")
assert(failure.status == 500 and not failure.body:find("secret"))
assert(table.concat(events, ",") == "global,inner cleanup,cleanup")
local stream = request(app, "GET", "/stream")
assert(stream.body == "ab" and stream.finished)
local asset = request(app, "GET", "/asset.css")
assert(asset.headers["content-type"] == "text/css" and asset.headers["cache-control"] == "no-store")
assert(#logs > 0 and logs[1].id and logs[1].elapsed == 0)
print("router tests passed")

local contexts=web.new()
contexts:get("/who/:name",function(ctx)
    local before=ctx.params.name
    coroutine.yield()
    assert(before==ctx.params.name)
    ctx:send(200,before)
end)
local function run(name)
    local res=request(contexts,"GET","/who/"..name)
    assert(res.status==200 and res.body==name)
end
local first,second=coroutine.create(run),coroutine.create(run)
assert(coroutine.resume(first,"first"))
assert(coroutine.resume(second,"second"))
assert(coroutine.resume(first))
assert(coroutine.resume(second))
