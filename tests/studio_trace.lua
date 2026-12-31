local json = require("web.json")
local trace = require("studio.trace")
local deployment = {id="dep",model_id="model",version="v1",digest="checkpoint",
    preprocessing_digest="preprocessing",run_id="run",backend="cpu",adapter="adapter",
    target="/private/host",configuration={token="secret"},reference_replay={passed=true,outputs_digest="outputs",private="secret"}}
local pin = {deployment_id="dep",model_id="model",version="v1",digest="checkpoint",
    preprocessing_digest="preprocessing",backend="cpu",adapter="adapter"}
local bundle = {model_id="model",version="v1",run_id="run",operation="predict",backend="cpu",
    adapter="adapter",reference={inputs="secret"},artifacts={{name="model.json",digest="checkpoint",
    length=10,media_type="application/json",private="secret"}}}
local artifacts = {
    ["training.json"]=json.encode({run_id="run",dataset_digest="dataset",build_digest="build",
        preprocessing_digest="preprocessing",metrics={private="secret"},private="secret"}),
    ["build.json"]=json.encode({build_id="build",compiler_sha256="compiler",private="secret"})}
local registry = {}
function registry:deployment() return deployment end
function registry:bundle() return bundle, artifacts end
local function check()
    local t = trace.lookup(registry,{outcome="succeeded",model=pin})
    assert(t.deployment.digest=="checkpoint" and t.bundle.artifacts[1].digest=="checkpoint")
    assert(not json.encode(t):find("secret",1,true) and not json.encode(t):find("/private",1,true))
    return t
end
local t = check()
assert(t.training.run_id=="run" and t.build.compiler_sha256=="compiler")
artifacts["run.json"]=json.encode({run_id="run",model_id="model",
    dataset={artifact={sha256="dataset",private="secret"}},
    runtime={adapter_sha256="adapter-sha",compiler_sha256="compiler",private="secret"},
    code={sha256="code",files={"secret"}},artifacts={model={sha256="checkpoint"}}})
t=check()
assert(t.training.dataset_digest=="dataset" and t.build.adapter_sha256=="adapter-sha"
    and t.build.compiler_sha256=="compiler" and t.build.model_sha256=="checkpoint")
assert(not trace.serving_build({program_sha256="program",private="secret"}).private)
assert(not trace.execution({backend="cpu",private="secret"}).private)
print("PASS projected Studio trace schemas")
