local cq = require("cqueues")
local array = require("web.json").array
local M = {}

local function valid_prefix(s)
    local _,bad=utf8.len(s)
    return bad and s:sub(1,bad-1) or s
end

function M.mount(app,auth,limit,acquire)
    local store,model = app.services.store,app.services.model
    local active,count={},0
    local preparing,ready=0,require("cqueues.condition").new()
    -- One SQLite writer prepares turns serially. If another request is already
    -- preparing, allow a short window to submit the group to one decode batch.
    local function prepared(job)
        if job.preparing then
            job.preparing=false
            preparing=preparing-1
            if preparing==0 then ready:signal() end
        end
    end
    local function busy(ctx)
        return ctx:error(503,"Model busy. Try again shortly.",{["retry-after"]="1"})
    end
    local function generate(ctx)
        local owner,id,form=ctx.user.id,ctx.params.id,ctx:form()
        local prompt,key=form.message,form.request_id
        if not prompt or not prompt:find("%S") or not key or #key>100 or not key:match("^[%w_%-]+$") then
            return ctx:error(400,"Expected a message and request ID.")
        end
        if #prompt>768 then return ctx:error(413,"Message exceeds 768 UTF-8 bytes.") end
        if count>=limit then return busy(ctx) end
        local scope=owner.."/"..id
        if active[scope] then return ctx:error(409,"Another reply is in progress.") end
        if acquire and not acquire(ctx,owner) then
            return ctx:error(429,"Concurrent generation limit reached.",{["retry-after"]="1"})
        end
        local job={key=key,preparing=true}
        preparing=preparing+1
        active[scope],count=job,count+1
        ctx:defer(function()
            prepared(job)
            active[scope],count=nil,count-1
            if job.ticket then job.ticket:close() end
        end)
        local history,code,replay=store:begin_turn(owner,id,key,prompt)
        prepared(job)
        if not history then
            if code==200 then return ctx:send(200,replay) end
            return ctx:error(code,code==404 and "Chat not found." or "That turn already exists.")
        end
        local pin
        if model.selector then
            local chat=store:get(owner,id)
            local resolved,value=pcall(model.selector.resolve,model.selector,chat.model_alias)
            if not resolved then
                store:finish_turn(owner,id,key,"","failed")
                return ctx:error(503,"Selected model is unavailable.")
            end
            pin=value
            if not store:trace_turn(owner,id,key,pin) then
                store:finish_turn(owner,id,key,"","failed")
                return ctx:error(500,"Could not record model selection.")
            end
        end
        local parts,tokens={},0
        local function stream()
            if preparing>0 then ready:wait(0.008) end
            if job.stop or not auth:valid(ctx) then return "interrupted" end
            local ticket
            if pin then ticket=model:submit_pinned(pin,history,96)
            else ticket=model:submit_messages(history,96) end
            if not ticket then return "busy" end
            job.ticket=ticket
            local subscription=not pin and model.subscribe and model.subscribe(ticket)
            if subscription then ctx:defer(function() subscription:close() end) end
            if job.stop or not auth:valid(ctx) or not ctx:start() then return "interrupted" end
            local deadline=cq.monotime()+120
            while not job.stop and auth:valid(ctx) and cq.monotime()<deadline do
                local chunk,done,token=ticket:poll()
                if token then tokens=tokens+1 end
                if done and ticket.queue_ms and os.getenv("TORCH_N_CHAT_METRICS")=="1" then
                    io.stderr:write(("chat-metrics %.6f %d\n"):format(ticket:queue_ms(),tokens))
                end
                if chunk and #chunk>0 then
                    if not ctx:write(chunk) then return "interrupted" end
                    parts[#parts+1]=chunk
                end
                if done then return "complete" end
                if not chunk then
                    if subscription then
                        local _,reason=subscription:wait(math.max(0,math.min(1,deadline-cq.monotime())))
                        if reason=="closed" then return "interrupted" end
                    else
                        cq.sleep(0.001)
                    end
                end
            end
            return "interrupted"
        end
        local ok,result=pcall(stream)
        if job.ticket then job.ticket:close() job.ticket=nil end
        local status=ok and result~="busy" and result or "failed"
        if not ok and ctx.response.started then status="interrupted" end
        if result=="busy" then
            store:abandon(owner,id,key)
            return busy(ctx)
        end
        store:finish_turn(owner,id,key,valid_prefix(table.concat(parts)),status)
        if not ok then
            if ctx.response.started then error("stream interrupted") end
            if tostring(result):find("context",1,true) then return ctx:error(422,"Message exceeds model context.") end
            return ctx:error(500,"Could not generate a reply.")
        end
        if ctx.response.started then return ctx:finish() end
        return ctx:error(409,"Reply cancelled.")
    end

    app:group("/api/chats",auth.required,auth.csrf,function(routes)
        routes:get("/",function(ctx) return ctx:json(array(store:list(ctx.user.id))) end)
        routes:post("/",function(ctx)
            local alias
            if model.selector and ctx.request.body and #ctx.request.body>0 then alias=ctx:form().model end
            if model.selector and alias and not model.selector:valid(alias) then return ctx:error(400,"Unknown model.") end
            return ctx:json(store:create(ctx.user.id,model.selector and (alias or model.selector.default) or nil),201)
        end)
        if model.selector then
            routes:get("/models",function(ctx)
                return ctx:json(array(model.selector.aliases))
            end)
            routes:post("/:id/model",function(ctx)
                local alias=ctx:form().model
                if not model.selector:valid(alias) then return ctx:error(400,"Unknown model.") end
                if not store:select_model(ctx.user.id,ctx.params.id,alias) then return ctx:error(409,"Chat unavailable or busy.") end
                return ctx:json({model_alias=alias})
            end)
        end
        routes:get("/:id",function(ctx)
            local before=tonumber(ctx.query.before)
            if ctx.query.before and (math.type(before)~="integer" or before<1) then
                return ctx:error(400,"Invalid history cursor.")
            end
            local chat=store:get(ctx.user.id,ctx.params.id,before)
            if not chat then return ctx:error(404,"Chat not found.") end
            chat.messages=array(chat.messages)
            return ctx:json(chat)
        end)
        routes:post("/:id/message",generate)
        routes:post("/:id/stop",function(ctx)
            local job=active[ctx.user.id.."/"..ctx.params.id]
            if not job or job.key~=ctx:form().request_id then return ctx:error(404,"No matching reply.") end
            job.stop=true
            if job.ticket then job.ticket:close() end
            return ctx:json({ok=true})
        end)
        routes:delete("/:id",function(ctx)
            local job=active[ctx.user.id.."/"..ctx.params.id]
            if job then
                job.stop=true
                if job.ticket then job.ticket:close() end
            end
            if not store:delete(ctx.user.id,ctx.params.id) then return ctx:error(404,"Chat not found.") end
            return ctx:json({ok=true})
        end)
    end)
end
return M
