local json = require("web.json")
local M = {}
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
    if artifacts["run.json"] then
        local run = json.decode(artifacts["run.json"])
        return {deployment=deployment, bundle=b, training=run, build=run.runtime}
    end
    return {deployment=deployment, bundle=b, training=json.decode(artifacts["training.json"]),
        build=json.decode(artifacts["build.json"])}
end
return M
