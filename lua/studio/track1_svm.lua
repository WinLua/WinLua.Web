local json = require("web.json")
local M = {names={"model.json","model.libsvm","preprocessing.json","reference-input.json",
    "reference-output.json","run.json","dataset.json"}}
function M.read(dir)
    local artifacts = {}
    for _,name in ipairs(M.names) do
        local f = assert(io.open(dir .. "/" .. name, "rb"))
        artifacts[name] = f:read("*a")
        f:close()
    end
    return artifacts["model.json"], artifacts
end
function M.project(raw, artifacts, digest)
    local B = require("studio.bundle")
    local m = json.decode(raw)
    assert(m.schema == 1 and m.kind == "torch-n.model-bundle", "invalid native bundle")
    assert(artifacts["model.json"] == raw, "native manifest bytes differ")
    local descriptors = {}
    for _,name in ipairs(M.names) do
        local bytes = assert(artifacts[name], "missing native artifact")
        descriptors[name] = {name=name, length=#bytes, digest=B.hash(digest, bytes),
            media_type=name == "model.libsvm" and "text/plain" or "application/json"}
    end
    for name in pairs(artifacts) do assert(descriptors[name], "unexpected native artifact") end
    local function check(d, name)
        local a = assert(descriptors[name])
        assert(type(d) == "table" and d.name == name and d.length == a.length
            and d.sha256 == a.digest and d.media_type == a.media_type, "native descriptor mismatch: " .. name)
    end
    check(m.run_manifest, "run.json")
    check(m.model_artifact, "model.libsvm")
    check(m.preprocessing, "preprocessing.json")
    check(m.reference.inputs, "reference-input.json")
    check(m.reference.outputs, "reference-output.json")
    local run = json.decode(artifacts["run.json"])
    assert(run.schema == 1 and run.kind == "torch-n.svm-run", "invalid native run")
    check(run.dataset.artifact, "dataset.json")
    check(run.artifacts.model, "model.libsvm")
    check(run.artifacts.preprocessing, "preprocessing.json")
    check(run.artifacts.reference_inputs, "reference-input.json")
    check(run.artifacts.reference_outputs, "reference-output.json")
    local function identity(parts) return B.hash(digest, table.concat(parts, "\n")) end
    local code_parts = {"torch-n.svm-code/1"}
    for i, file in ipairs(run.code.files) do
        assert(type(file.name) == "string" and B.hex(file.sha256), "invalid native code receipt")
        code_parts[i+1] = file.name .. " " .. file.sha256
    end
    assert(#code_parts > 1 and identity(code_parts) == run.code.sha256, "native code receipt mismatch")
    assert(m.reference.absolute_score_tolerance == 1e-6, "unsupported reference tolerance")
    local r = run.runtime
    local run_id = "svm:" .. identity({"torch-n.svm-run/1",run.dataset.artifact.sha256,
        run.code.sha256,r.adapter_sha256,r.xmake_sha256,r.platform,r.architecture,
        run.artifacts.model.sha256,run.artifacts.preprocessing.sha256})
    local version = "sha256:" .. identity({"torch-n.model-bundle/1",m.run_manifest.sha256,
        m.model_artifact.sha256,m.preprocessing.sha256,m.reference.inputs.sha256,m.reference.outputs.sha256})
    assert(m.run_id == run_id and run.run_id == run_id and m.model_id == run.model_id
        and m.model_version == version, "native identity mismatch")
    assert(m.runtime.device == "cpu" and m.runtime.backend == "libsvm"
        and m.runtime.libsvm_version == "v337" and m.runtime.format == "libsvm-text"
        and r.device == "cpu" and r.backend == "libsvm" and r.libsvm_version == "v337",
        "unsupported native runtime")
    assert(run.labels.positive_label == m.output.positive_label
        and run.labels.negative_label == m.output.negative_label, "native labels differ")
    local list = {}
    for _,name in ipairs(M.names) do list[#list+1] = descriptors[name] end
    local projected = {schema_version=1,model_id=m.model_id,version=version,run_id=run_id,
        operation="predict",adapter="libsvm-v337",backend="cpu",feature_order=m.feature_order,
        input_contract=m.input,output_contract=m.output,artifacts=list,
        reference={inputs=json.decode(artifacts["reference-input.json"]),
            outputs=json.decode(artifacts["reference-output.json"]),tolerance=m.reference.absolute_score_tolerance}}
    return projected, descriptors
end
return M
