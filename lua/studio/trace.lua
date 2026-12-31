local json = require("web.json")
local M = {}
-- Copy only named scalar fields. Registry receipts and worker manifests may
-- contain operator configuration, paths, or additional private metadata.
local function fields(source, names)
    local out = {}
    for _,key in ipairs(names) do
        local v = source and source[key]
        if type(v) == "string" or type(v) == "number" or type(v) == "boolean" then out[key] = v end
    end
    return out
end
local descriptor = {"name","media_type","length","digest","sha256"}
function M.execution(source)
    return fields(source, {"backend","runtime","deployment_id"})
end
function M.serving_build(source)
    return fields(source, {"schema","kind","backend","runtime","deployment_id","program_sha256"})
end
local function project_bundle(b)
    local out = fields(b, {"schema_version","model_id","version","run_id","operation","adapter","backend"})
    out.artifacts = json.array()
    for _,d in ipairs(b.artifacts or {}) do out.artifacts[#out.artifacts+1] = fields(d, descriptor) end
    return out
end
local function project_deployment(d)
    local out = fields(d, {"schema_version","id","model_id","version","digest","preprocessing_digest",
        "run_id","backend","adapter"})
    out.reference_replay = fields(d.reference_replay, {"passed","tolerance","outputs_digest"})
    return out
end
function M.lookup(registry, result)
    assert(type(result) == "table" and (result.outcome == "succeeded" or
        (result.outcome == "success" and result.status == "succeeded")), "successful result required")
    local pin = result.model or result
    assert(pin.deployment_id, "deployment ID required")
    local deployment = registry:deployment(pin.deployment_id)
    if result.deployment_id then
        assert(result.deployment_id == deployment.id, "execution deployment mismatch")
    end
    if result.actual_backend then
        assert(result.actual_backend == deployment.backend, "execution backend mismatch")
    end
    for _,k in ipairs({"model_id","version","digest","preprocessing_digest","backend","adapter"}) do
        assert(pin[k] == deployment[k], "result deployment mismatch: " .. k)
    end
    local b, artifacts = registry:bundle({model_id=deployment.model_id, version=deployment.version,
        digest=deployment.digest, preprocessing_digest=deployment.preprocessing_digest,
        deployment_id=deployment.id, backend=deployment.backend, adapter=deployment.adapter})
    assert(b.run_id == deployment.run_id, "deployment run mismatch")
    local projected = {deployment=project_deployment(deployment), bundle=project_bundle(b)}
    if artifacts["run.json"] then
        local run = json.decode(artifacts["run.json"])
        projected.training = fields(run, {"schema","kind","run_id","model_id"})
        projected.training.dataset_digest = run.dataset and run.dataset.artifact and run.dataset.artifact.sha256
        projected.training.preprocessing_digest = b.preprocessing_digest or deployment.preprocessing_digest
        projected.build = fields(run.runtime, {"device","backend","libsvm_version","architecture","platform",
            "adapter_sha256","compiler_sha256","xmake_sha256","libsvm_archive_sha256"})
        projected.build.code_sha256 = run.code and run.code.sha256
        projected.build.model_sha256 = run.artifacts and run.artifacts.model and run.artifacts.model.sha256
        return projected
    end
    projected.training = fields(json.decode(artifacts["training.json"]), {"run_id","dataset_digest",
        "build_digest","preprocessing_digest","code_revision","device"})
    projected.build = fields(json.decode(artifacts["build.json"]), {"build_id","kind","device",
        "adapter_sha256","compiler_sha256","program_sha256"})
    return projected
end
return M
