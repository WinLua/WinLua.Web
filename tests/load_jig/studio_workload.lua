-- Authenticated end-to-end CPU prediction checks for the local Studio jig.
local json = require("web.json")
local sha = require("web_native").sha256
local M = {}
local references = {}
local function reference(model)
    if not references[model] then
        local f <close> = assert(io.open("tests/fixtures/studio/model/" .. (model == "svm" and "svm-a" or "cnn") .. "/bundle.json", "rb"))
        references[model] = json.decode(f:read("*a"))
    end
    return references[model]
end
local function compare(actual, expected, tolerance)
    assert(type(actual) == "table" and #actual == #expected, "prediction length mismatch")
    for i, value in ipairs(expected) do
        assert(type(actual[i]) == "number" and math.abs(actual[i] - value) <= tolerance, "prediction mismatch")
    end
end
function M.run(request, seed, sequence)
    assert(type(sequence) == "number" or type(sequence) == "string", "unique sequence required")
    local model = tonumber(sequence) and tonumber(sequence) % 2 == 0 and "cnn" or "svm"
    local ref = reference(model)
    local function call(method, path, body, headers, limit)
        headers = headers or {}
        headers.authorization = "Bearer " .. seed.token
        local status, bytes = request(seed.host, method, path, body, headers, limit or 1048576)
        assert(status >= 200 and status < 300, "Studio HTTP status " .. tostring(status))
        return bytes
    end
    local job = json.decode(call("POST", "/api/jobs", json.encode({
        schema_version=1, submission_key="jig-" .. tostring(sequence), model=model, operation="predict"
    }), {["content-type"]="application/json"}))
    assert(type(job.id) == "string" and job.id:match("^[%w_.-]+$"), "invalid job ID")
    local base = "/api/jobs/" .. job.id
    local input = json.encode(ref.reference.inputs)
    call("PUT", base .. "/inputs/input.json", input,
        {["content-type"]="application/json", ["x-content-sha256"]=sha(input)})
    job = json.decode(call("POST", base .. "/submit"))
    local cq = require("cqueues")
    local deadline = cq.monotime() + 30
    while job.status ~= "succeeded" do
        assert(job.status == "queued" or job.status == "running", "Studio job failed")
        assert(cq.monotime() < deadline, "Studio job timed out")
        cq.sleep(0.01)
        job = json.decode(call("GET", base))
    end
    local descriptor
    for _, d in ipairs(job.outputs) do if d.name == "output.json" then descriptor = d end end
    assert(descriptor and descriptor.media_type == "application/json", "missing output descriptor")
    local output = call("GET", base .. "/outputs/output.json", nil, nil, descriptor.length)
    assert(#output == descriptor.length and sha(output) == descriptor.digest, "output digest mismatch")
    local result = json.decode(output)
    compare(result.predictions, ref.reference.outputs.predictions, ref.reference.tolerance)
    compare(result.scores, ref.reference.outputs.scores, ref.reference.tolerance)
    local trace = json.decode(call("GET", base .. "/trace"))
    assert(job.actual_backend == "cpu" and trace.deployment.backend == "cpu"
        and trace.bundle.model_id == model and trace.bundle.version == ref.version
        and trace.deployment.id == job.deployment_id, "Studio execution identity mismatch")
    return {model=model, verified=true}
end
return M
