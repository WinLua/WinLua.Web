-- Separate loopback process for the deterministic generation qualification.
local web = require("web")
local json = require("web.json")
local cq = require("cqueues")
local generation = require("studio.generation")
local M = {}
function M.app(identity, submit)
    local app = web.new({clock=cq.monotime})
    app:post("/generate",function(ctx)
        local ok, req = pcall(json.decode, ctx.request.body)
        if not ok or type(req)~="table" or req.model_id~=identity.model_id
            or req.version~=identity.version or req.digest~=identity.digest
            or math.type(req.limit)~="integer" or req.limit<1 or req.limit>4096
            or type(req.messages)~="table" or #req.messages<1 or #req.messages>256 then
            return ctx:error(400,"Invalid generation request.")
        end
        for _, m in ipairs(req.messages) do
            if type(m)~="table" or type(m.role)~="string" or type(m.content)~="string" then
                return ctx:error(400,"Invalid message.")
            end
        end
        local ticket = (submit or generation.fixture)(req.messages, req.limit, identity)
        if not ticket then return ctx:error(503,"Model busy.") end
        ctx:defer(function() ticket:close() end)
        if not ctx:start({["content-type"]="application/x-ndjson"}) then return end
        local deadline=cq.monotime()+30
        while cq.monotime()<deadline do
            local part,done=ticket:poll()
            if part and not ctx:write(json.encode({text=part}).."\n") then return end
            if done then
                if not ctx:write(json.encode({done=true}).."\n") then return end
                return ctx:finish()
            end
            if not part then cq.sleep(0.005) end
        end
    end)
    return app
end
return M
