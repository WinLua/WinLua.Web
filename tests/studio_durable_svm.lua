-- Usage: submit|verify PORT STATE_FILE [TORCH_N_SVM_FIXTURE_DIR]
local cq=require("cqueues")
local json=require("web.json")
local sha=require("web_native").sha256
local http=require("studio.http_client")
local phase,port,state=arg[1],assert(tonumber(arg[2])),assert(arg[3])
local root=arg[4] or "/Users/rhaley/git/WinLua/Torch-N/tests/fixtures/svm-v1"
local function read(path)
    local f <close> = assert(io.open(path,"rb"))
    return f:read("*a")
end
local function write(path,bytes)
    local f <close> = assert(io.open(path,"wb"))
    assert(f:write(bytes))
end
local input=read(root.."/request.json")
local expected=json.decode(read(root.."/bundle/reference-output.json"))
local run=json.decode(read(root.."/bundle/run.json"))
local token=assert(os.getenv("WINLUA_JOB_TOKEN"))
local client=require("studio.job_client").new({port=port,token=token})
local function submit()
    local job=client:create("native-svm-durable-1","svm-native","predict")
    client:upload(job.id,"input.json",input,"application/json")
    return client:submit(job.id)
end
local function verify()
    local id=read(state)
    local other=assert(os.getenv("WINLUA_OTHER_JOB_TOKEN"))
    local denied=http.request({port=port,method="GET",path="/api/jobs/"..id,
        headers={authorization="Bearer "..other}})
    assert(denied.status==404)
    local repeated=submit()
    assert(repeated.id==id and repeated.durable_job_id,"submission identity changed or missing")
    local deadline=cq.monotime()+30
    local job
    repeat
        job=client:poll(id)
        if job.status=="succeeded" then break end
        assert(job.status=="queued" or job.status=="running",json.encode(job))
        cq.sleep(0.05)
    until cq.monotime()>deadline
    assert(job.status=="succeeded" and job.durable_job_id==repeated.durable_job_id)
    local result=json.decode(client:download(id,"output.json"))
    assert(#result.rows==#expected.rows)
    for i,row in ipairs(expected.rows) do
        local actual=result.rows[i]
        assert(actual.id==row.id and actual.label==row.label
            and math.abs(actual.decision_score-row.decision_score)<=1e-6)
    end
    local trace=client:trace(id)
    assert(trace.training.run_id==run.run_id)
    assert(trace.bundle.model_id==run.model_id and trace.bundle.version:match("^sha256:"))
    assert(trace.build.adapter_sha256==run.runtime.adapter_sha256)
    assert(trace.deployment.backend=="cpu")
    print("Verified durable native SVM job "..id)
end
local q=cq.new()
q:wrap(function()
    if phase=="submit" then
        local job=submit()
        assert(job.durable_job_id)
        write(state,job.id)
        print("Submitted native SVM job "..job.id)
    else
        assert(phase=="verify","expected submit or verify")
        verify()
    end
end)
assert(q:loop())
