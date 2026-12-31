-- Supply a private scratch directory as arg[1].
local json=require("web.json")
local mod=require("studio.durable_controller")
local scratch=assert(arg[1],"Provide scratch directory")
local function sha(s)
    local n=0
    for i=1,#s do n=(n*131+s:byte(i)) & 0xffffffff end
    return ("%08x"):format(n):rep(8)
end
local seq=0
local function id() seq=seq+1; return "id-"..seq end
local sqlite=require("web.sqlite")
local db=sqlite.open(scratch.."/studio.sqlite")
local blobs={}
local store={}
local puts=0
function store:put(path,name,media)
    puts=puts+1
    local f=assert(io.open(path,"rb")); local bytes=f:read("*a"); f:close()
    local h=sha(bytes)
    local target=scratch.."/blob-"..h
    f=assert(io.open(target,"wb")); f:write(bytes); f:close()
    blobs[h]=target
    return {name=name,media_type=media,length=#bytes,sha256=h,ref="sha256:"..h}
end
function store:resolve(d) return assert(blobs[d.sha256]) end
function store:json(d)
    local f=assert(io.open(self:resolve(d),"rb")); local b=f:read("*a"); f:close()
    return json.decode(b)
end
local pin={model_id="svm",version="sha256:"..sha("model"),digest=sha("model"),preprocessing_digest=sha("prep"),
    deployment_id="dep",backend="cpu",adapter="libsvm-v337"}
local files={["model.json"]="model",["preprocessing.json"]="prep",["model.libsvm"]="libsvm",
    ["reference-input.json"]="ref-in",["reference-output.json"]="ref-out",["dataset.json"]="data",["run.json"]="run"}
local reg={}
function reg:resolve() return pin end
function reg:bundle() return {},files end
function reg:trace(p) return p end
local calls,wire=0
local function request(_,method,path,body)
    calls=calls+1
    if method=="POST" then
        if not wire then wire=body; error("timeout after acceptance") end
        assert(wire.model.sha256==body.model.sha256)
    end
    return 200,{job_id="j1",submitter_scope="alice",state="queued",request=wire}
end
local options={db=db,registry=reg,artifacts=store,port=1,accounts={alice={scope="alice",token="token"},
    bob={scope="bob",token="bob-token"}},
    sha256=sha,id=id,scratch=scratch,request=request}
local c=mod.new(options)
local j=assert(c:create("alice",{schema_version=1,submission_key="key",model="alias",operation="predict"}))
assert(c:create("alice",{schema_version=1,submission_key="key",model="alias",operation="predict"}).id==j.id)
assert(not c:get("bob",j.id))
assert(c:upload("alice",j.id,"input.json","input","application/json",sha("input")))
assert(not pcall(c.submit,c,"alice",j.id))
db:close()
db=sqlite.open(scratch.."/studio.sqlite")
options.db=db
c=mod.new(options)
local resumed=assert(c:submit("alice",j.id))
assert(resumed.durable_job_id=="j1" and calls>=2)
local before=calls
local _,lookup_status=c:get("bob",j.id)
local _,output_status=c:output("bob",j.id,"output.json")
local _,trace_status=c:trace("bob",j.id)
assert(lookup_status==404 and output_status==404 and trace_status==404 and calls==before)
local previous_puts=puts
local _,rejected=c:upload("alice",j.id,"input.json","other","application/json",sha("other"))
assert(rejected==409 and puts==previous_puts)
assert(c:upload("alice",j.id,"input.json","input","application/json",sha("input")))
local _,denied=c:upload("bob",j.id,"input.json","other","application/json",sha("other"))
local _,invalid=c:upload("alice",j.id,"input.json","other","application/json",sha("input"))
assert(denied==404 and invalid==422 and puts==previous_puts)
local sent=wire
assert(#sent.inputs==8 and sent.model.sha256==sha("model") and sent.model.version==sha("model")
    and sent.model.native_model_version=="sha256:"..sha("model") and sent.profile=="cpu-svm")
local media={}
for _,d in ipairs(sent.inputs) do media[d.name]=d.media_type end
assert(media["model.libsvm"]=="text/plain" and media["input.json"]=="application/json")
options.accounts.alice.scope="rotated"
assert(not pcall(c.get,c,"alice",j.id))
options.accounts.alice.scope="alice"
db:close()
print("durable controller: passed")
