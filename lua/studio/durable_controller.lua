local json = require("web.json")
local trace_projection = require("studio.trace")
local M = {}
local function fail(n,s) return nil,n,s end
local function safe(s) return type(s)=="string" and #s<=96 and s:match("^[%w][%w_.-]*$") end
local function hex(s) return type(s)=="string" and #s==64 and s:match("^[a-f0-9]+$") end
local function decode(s) return s and json.decode(s) end
local function equal(a,b)
    if type(a)~=type(b) then return false end
    if type(a)~="table" then return a==b end
    for k,v in pairs(a) do if not equal(v,b[k]) then return false end end
    for k in pairs(b) do if a[k]==nil then return false end end
    return true
end
function M.new(o)
    local db, reg, store = assert(o.db), assert(o.registry), assert(o.artifacts)
    local sha, id, scratch = assert(o.sha256), assert(o.id), assert(o.scratch)
    local request = o.request or require("jobs.http").request
    local accounts = assert(o.accounts)
    db:exec([[CREATE TABLE IF NOT EXISTS studio_jobs (
        id TEXT PRIMARY KEY, scope TEXT NOT NULL, key TEXT NOT NULL,
        model TEXT NOT NULL, operation TEXT NOT NULL, inputs TEXT NOT NULL,
        outbound TEXT, remote TEXT, UNIQUE(scope,key))]])
    local self = {}
    local function normalize(r)
        if r then
            if r.outbound==db.NULL or type(r.outbound)~="string" then r.outbound=nil end
            if r.remote==db.NULL or type(r.remote)~="string" then r.remote=nil end
        end
        return r
    end
    local function row(scope, job)
        if not accounts[scope] or not safe(job) then return end
        return normalize(db:query("SELECT * FROM studio_jobs WHERE scope=? AND id=?", {scope,job})[1])
    end
    local function view(r, remote)
        local inputs = decode(r.inputs)
        local list = json.array()
        for _,v in pairs(inputs) do list[#list+1]={name=v.name, media_type=v.media_type,
            length=v.length,digest=v.sha256} end
        table.sort(list,function(a,b) return a.name<b.name end)
        local out = {schema_version=1,id=r.id,status="staged",operation=r.operation,inputs=list,outputs=json.array()}
        if r.outbound then out.model=decode(r.outbound).pin; out.status="queued" end
        if r.outbound then
            assert(decode(r.outbound).scope==accounts[r.scope].scope,"Remote scope changed")
        end
        if r.remote then out.durable_job_id=r.remote end
        if remote then
            out.status=remote.state=="terminal" and (remote.outcome or "failed") or remote.state
            out.attempt_id=remote.attempt_id
            out.outcome=remote.outcome
            if out.status=="succeeded" then
                local manifest=assert(remote.result and remote.result.manifest)
                assert(equal(manifest,remote.result.verified),"Unverified result manifest")
                local result=store:json(manifest)
                local pin=out.model
                local expected=decode(decode(r.outbound).wire)
                local input=decode(r.inputs)["input.json"]
                assert(result.schema==1 and result.operation=="predict"
                    and result.job_id==remote.job_id and result.attempt_id==remote.attempt_id
                    and type(result.model)=="table" and type(result.input)=="table"
                    and result.input.name=="input.json" and result.input.sha256==input.sha256
                    and result.input.length==input.length and result.input.media_type==input.media_type
                    and result.execution and result.execution.backend==pin.backend
                    and result.execution.runtime=="libsvm-v337"
                    and result.execution.deployment_id==pin.deployment_id,"Result binding mismatch")
                for k,v in pairs(expected.model) do assert(result.model[k]==v,"Result model mismatch") end
                out.actual_backend=result.execution.backend
                out.deployment_id=result.execution.deployment_id
                out.execution=trace_projection.execution(result.execution)
                local seen={}
                for _,d in ipairs(assert(result.artifacts)) do
                    assert(not seen[d.name],"Duplicate result artifact")
                    seen[d.name]=true
                    store:resolve(d)
                    local media={["output.json"]="application/json",["build.json"]="application/json",
                        ["stdout.log"]="text/plain",["stderr.log"]="text/plain"}
                    assert(media[d.name]==d.media_type,"Unexpected result artifact")
                    if d.name=="build.json" then
                        local build=store:json(d)
                        assert(build.schema==1 and build.kind=="torch-n-svm-worker-build"
                            and build.backend==result.execution.backend and build.runtime==result.execution.runtime
                            and build.deployment_id==result.execution.deployment_id and hex(build.program_sha256),
                            "Serving build mismatch")
                        out.serving_build=trace_projection.serving_build(build)
                    end
                    if d.name=="output.json" then
                        out.outputs[#out.outputs+1]={name=d.name,media_type=d.media_type,length=d.length,digest=d.sha256}
                    end
                end
                assert(seen["build.json"] and seen["stdout.log"] and seen["stderr.log"],"Incomplete result")
                assert(#out.outputs>0,"Missing outputs")
            end
        end
        return out
    end
    local function cas(bytes,name,media)
        local path=scratch .. "/" .. assert(id())
        local f=assert(io.open(path,"wb"))
        local ok,err=pcall(function() assert(f:write(bytes)); assert(f:close()); return store:put(path,name,media) end)
        os.remove(path)
        if not ok then error(err,0) end
        return err
    end
    local function remote(r, method, path, body, headers)
        local account=assert(accounts[r.scope],"Unknown account")
        assert(account.scope and account.token,"Invalid account")
        assert(decode(r.outbound).scope==account.scope,"Remote scope changed")
        local status, reply=request({port=o.port,token=account.token},method,path,body,headers)
        assert(status>=200 and status<300 and type(reply)=="table","Remote job request failed")
        assert(equal(reply.request,decode(decode(r.outbound).wire)),"Remote request mismatch")
        if r.remote then assert(reply.job_id==r.remote,"Remote ID mismatch") end
        assert(reply.submitter_scope==account.scope,"Remote scope mismatch")
        return reply
    end
    function self:create(scope, req)
        if not accounts[scope] then return fail(401,"Authentication required") end
        if type(req)~="table" or req.schema_version~=1 or not safe(req.submission_key)
            or not safe(req.model) or req.operation~="predict" then return fail(400,"Invalid job request") end
        local result,status,msg
        db:transaction(function()
            local r=normalize(db:query("SELECT * FROM studio_jobs WHERE scope=? AND key=?", {scope,req.submission_key})[1])
            if r then
                if r.model~=req.model or r.operation~=req.operation then status,msg=409,"Submission key conflict"; return end
            else
                local j=assert(id())
                db:exec("INSERT INTO studio_jobs(id,scope,key,model,operation,inputs) VALUES(?,?,?,?,?,?)",
                    {j,scope,req.submission_key,req.model,req.operation,"{}"})
                r=row(scope,j)
            end
            result=view(r)
        end)
        return result,status,msg
    end
    function self:upload(scope, job, name, bytes, media, digest)
        if name~="input.json" or type(bytes)~="string" or #bytes>1048576 or not hex(digest)
            or media~="application/json" then return fail(400,"Invalid input") end
        if sha(bytes)~=digest then return fail(422,"Input digest mismatch") end
        if not row(scope,job) then return fail(404,"Job not found") end
        local result,status,msg
        db:transaction(function()
            local r=row(scope,job)
            if not r then status,msg=404,"Job not found"; return end
            local inputs=decode(r.inputs)
            if r.outbound then
                if not inputs[name] or inputs[name].sha256~=digest then
                    status,msg=409,"Submitted inputs are immutable"; return
                end
                result=view(r)
                return
            end
            if not inputs[name] or inputs[name].sha256~=digest then
                inputs[name]=cas(bytes,name,media)
            end
            db:exec("UPDATE studio_jobs SET inputs=? WHERE id=?", {json.encode(inputs),job})
            result=view(row(scope,job))
        end)
        return result,status,msg
    end
    function self:submit(scope,job)
        local r=row(scope,job)
        if not r then return fail(404,"Job not found") end
        if not r.outbound then
            local inputs=decode(r.inputs)
            if not inputs["input.json"] then return fail(409,"input.json required") end
            local pin,err=reg:resolve(r.model,r.operation)
            if not pin then return fail(404,err or "Model unavailable") end
            assert(pin.adapter=="libsvm-v337" and pin.backend=="cpu","Unsupported deployment")
            local bundle,bytes=reg:bundle(pin)
            local files=json.array()
            files[#files+1]=inputs["input.json"]
            for name,data in pairs(bytes) do
                files[#files+1]=cas(data,name,name=="model.libsvm" and "text/plain" or "application/json")
            end
            assert(#files==8,"Expected seven bundle artifacts")
            table.sort(files,function(a,b) return a.name<b.name end)
            local model_sha=sha(assert(bytes["model.json"]))
            local version=assert(pin.version:match("^sha256:(.+)$"))
            assert(hex(version) and model_sha==pin.digest,"Invalid native model pin")
            local wire={schema=1,operation="predict",profile="cpu-svm",
                model={id=pin.model_id,version=version,sha256=pin.digest,native_model_id=pin.model_id,
                    native_model_version=pin.version,deployment_id=pin.deployment_id},inputs=files}
            db:transaction(function()
                local current=row(scope,job)
                if not current.outbound then
                    assert(current.inputs==r.inputs,"Input changed during submission")
                    db:exec("UPDATE studio_jobs SET outbound=? WHERE id=?", {
                        json.encode({wire=json.encode(wire),pin=pin,scope=accounts[scope].scope}),job})
                end
            end)
        end
        r=row(scope,job)
        if not r.remote then
            local wire=decode(r.outbound).wire
            local reply=remote(r,"POST","/v1/jobs",decode(wire),{["idempotency-key"]=job})
            assert(safe(reply.job_id),"Invalid remote job ID")
            db:transaction(function()
                local current=row(scope,job)
                assert(not current.remote or current.remote==reply.job_id,"Remote ID conflict")
                db:exec("UPDATE studio_jobs SET remote=? WHERE id=?", {reply.job_id,job})
            end)
        end
        return self:get(scope,job)
    end
    function self:get(scope,job)
        local r=row(scope,job)
        if not r then return fail(404,"Job not found") end
        return view(r,r.remote and remote(r,"GET","/v1/jobs/"..r.remote) or nil)
    end
    function self:output(scope,job,name)
        local r=row(scope,job)
        if not r or not r.remote then return fail(404,"Output unavailable") end
        local reply=remote(r,"GET","/v1/jobs/"..r.remote)
        if reply.state~="terminal" or reply.outcome~="succeeded" then return fail(404,"Output unavailable") end
        local visible=view(r,reply)
        for _,d in ipairs(visible.outputs) do
            if d.name==name then
                local manifest=store:json(reply.result.manifest)
                for _,raw in ipairs(manifest.artifacts) do
                    if raw.name==name then
                        local f=assert(io.open(store:resolve(raw),"rb"))
                        local bytes=f:read("*a"); f:close()
                        assert(#bytes==d.length and sha(bytes)==d.digest,"Output verification failed")
                        return bytes,d
                    end
                end
            end
        end
        return fail(404,"Output unavailable")
    end
    function self:trace(scope,job)
        local r=row(scope,job)
        if not r or not r.remote then return fail(404,"Result unavailable") end
        local reply=remote(r,"GET","/v1/jobs/"..r.remote)
        local v=view(r,reply)
        if v.status~="succeeded" then return fail(409,"Result unavailable") end
        local p=v.model
        p.outcome="succeeded"
        p.actual_backend=v.actual_backend
        local trace=reg:trace(p)
        trace.durable_job_id=v.durable_job_id
        trace.attempt_id=v.attempt_id
        trace.execution=v.execution
        trace.serving_build=v.serving_build
        return trace
    end
    return self
end
return M
