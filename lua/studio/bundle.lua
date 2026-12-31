local json = require("web.json")
local M = {}
function M.encode(value)
    local function encode(v, seen)
        if type(v) ~= "table" or v == json.null then return json.encode(v) end
        assert(not seen[v], "cyclic value")
        seen[v] = true
        local parts = {}
        if json.is_array(v) or #v > 0 then
            local count = 0
            for k in pairs(v) do
                assert(math.type(k) == "integer" and k >= 1 and k <= #v, "invalid array")
                count = count + 1
            end
            assert(count == #v, "sparse array")
            for i = 1, #v do parts[i] = encode(v[i], seen) end
            seen[v] = nil
            return "[" .. table.concat(parts, ",") .. "]"
        end
        local keys = {}
        for k in pairs(v) do
            assert(type(k) == "string", "invalid object key")
            keys[#keys+1] = k
        end
        table.sort(keys)
        for i,k in ipairs(keys) do parts[i] = json.encode(k) .. ":" .. encode(v[k], seen) end
        seen[v] = nil
        return "{" .. table.concat(parts, ",") .. "}"
    end
    return encode(value, {})
end
function M.copy(v) return json.decode(M.encode(v)) end
function M.id(v)
    return type(v) == "string" and #v > 0 and #v <= 128 and v:match("^[%w][%w_.-]*$") ~= nil
end
function M.hex(v)
    return type(v) == "string" and #v == 64 and v:match("^[0-9a-f]+$") ~= nil
end
function M.hash(digest, bytes)
    assert(type(bytes) == "string", "expected bytes")
    local h = digest(bytes)
    assert(M.hex(h), "expected lowercase SHA256")
    return h
end
function M.verify(raw, artifacts, digest)
    local b = type(raw) == "string" and json.decode(raw) or M.copy(raw)
    if b.kind == "torch-n.model-bundle" then
        return require("studio.track1_svm").project(raw, artifacts, digest)
    end
    assert(type(b) == "table" and b.schema_version == 1, "unsupported bundle schema")
    for _, k in ipairs({"model_id","version","run_id","adapter","backend"}) do
        assert(M.id(b[k]), "invalid bundle " .. k)
    end
    assert(b.operation == "predict" or b.operation == "chat", "invalid operation")
    assert(type(b.input_contract) == "table" and type(b.output_contract) == "table", "missing contract")
    assert(type(b.feature_order) == "table", "missing feature order")
    assert(type(b.reference) == "table" and b.reference.inputs ~= nil and b.reference.outputs ~= nil,
        "missing reference")
    local tol = b.reference.tolerance
    assert(type(tol) == "number" and tol >= 0 and tol < math.huge, "invalid reference tolerance")
    assert(type(b.artifacts) == "table" and #b.artifacts > 0 and type(artifacts) == "table", "missing artifacts")
    local descriptors = {}
    for _, d in ipairs(b.artifacts) do
        assert(type(d) == "table" and M.id(d.name) and not descriptors[d.name], "invalid artifact name")
        assert(type(d.media_type) == "string" and #d.media_type > 0, "invalid media type")
        assert(math.type(d.length) == "integer" and d.length >= 0 and M.hex(d.digest), "invalid descriptor")
        local bytes = artifacts[d.name]
        assert(type(bytes) == "string" and #bytes == d.length and M.hash(digest, bytes) == d.digest,
            "artifact mismatch: " .. d.name)
        descriptors[d.name] = d
    end
    for name in pairs(artifacts) do assert(descriptors[name], "undeclared artifact") end
    for _, name in ipairs({"model.json","preprocessing.json","training.json","build.json"}) do
        assert(descriptors[name], "missing " .. name)
    end
    local training = json.decode(artifacts["training.json"])
    local build = json.decode(artifacts["build.json"])
    assert(training.run_id == b.run_id, "training run mismatch")
    assert(type(build.build_id) == "string" and #build.build_id > 0, "missing build ID")
    assert(training.build_digest == descriptors["build.json"].digest, "training build mismatch")
    assert(training.preprocessing_digest == descriptors["preprocessing.json"].digest, "training preprocessing mismatch")
    if descriptors["dataset.json"] then
        assert(training.dataset_digest == descriptors["dataset.json"].digest, "training dataset mismatch")
    end
    return b, descriptors
end
function M.equal(expected, actual, tolerance)
    if type(expected) ~= type(actual) then return false end
    if type(expected) == "number" then
        return expected == expected and actual == actual and math.abs(expected - actual) <= tolerance
    end
    if type(expected) ~= "table" then return expected == actual end
    for k,v in pairs(expected) do
        if not M.equal(v, actual[k], tolerance) then return false end
    end
    for k in pairs(actual) do if expected[k] == nil then return false end end
    return true
end
return M
