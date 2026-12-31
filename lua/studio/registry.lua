local json = require("web.json")
local bundle = require("studio.bundle")
local M, Registry = {}, {}
Registry.__index = Registry

local function key(id, version)
    assert(bundle.id(id) and (bundle.id(version) or
        (type(version) == "string" and version:match("^sha256:") and bundle.hex(version:sub(8)))), "invalid model identity")
    return id .. "/" .. version
end
local function get(self, kind, id)
    if self.db then
        local row = self.db:query("SELECT value FROM studio_objects WHERE kind=? AND id=?", {kind,id})[1]
        return row and row.value
    end
    return self.objects[kind .. ":" .. id]
end
local function put(self, kind, id, value, replace)
    local old = get(self, kind, id)
    if old == value then return end
    assert(not old or replace, "immutable " .. kind .. " already exists")
    if self.db then
        self.db:exec("INSERT OR REPLACE INTO studio_objects(kind,id,value) VALUES (?,?,?)", {kind,id,value})
    else
        self.objects[kind .. ":" .. id] = value
    end
end
local function atomic(self, fn)
    if self.db then return self.db:transaction(fn) end
    -- Stage writes so an error cannot leave a partially registered bundle.
    local old = self.objects
    self.objects = {}
    for k,v in pairs(old) do self.objects[k] = v end
    local result = table.pack(pcall(fn))
    if not result[1] then self.objects = old; error(result[2], 0) end
    return table.unpack(result, 2, result.n)
end
local function decode(bytes, missing)
    assert(bytes, missing)
    return json.decode(bytes)
end
local function hash(self, bytes) return bundle.hash(self.digest, bytes) end
local function load_version(self, pin)
    assert(type(pin) == "table", "invalid pin")
    local k = key(pin.model_id, pin.version)
    local raw = assert(get(self, "bundle", k), "unknown model version")
    assert(hash(self, raw) == pin.digest, "bundle digest mismatch")
    local b = json.decode(raw)
    local artifacts = {}
    if b.kind == "torch-n.model-bundle" then
        for _,name in ipairs(require("studio.track1_svm").names) do
            artifacts[name] = assert(get(self, "artifact", k .. "/" .. name), "missing artifact")
        end
    else
        for _,d in ipairs(b.artifacts) do
            artifacts[d.name] = assert(get(self, "artifact", k .. "/" .. d.name), "missing artifact")
        end
    end
    local projected, descriptors = bundle.verify(raw, artifacts, self.digest)
    b = projected
    assert(pin.preprocessing_digest == descriptors["preprocessing.json"].digest, "preprocessing digest mismatch")
    return b, artifacts
end
function M.new(options)
    assert(type(options) == "table" and type(options.digest) == "function", "SHA256 function required")
    local self = setmetatable({digest=options.digest, db=options.db, objects={}, replay=options.replay}, Registry)
    if self.db then
        self.db:exec([[CREATE TABLE IF NOT EXISTS studio_objects (
            kind TEXT NOT NULL, id TEXT NOT NULL, value BLOB NOT NULL, PRIMARY KEY(kind,id))]])
    end
    return self
end
function Registry:register(manifest, artifacts)
    local raw = type(manifest) == "string" and manifest or bundle.encode(manifest)
    assert(type(artifacts) == "table", "missing artifacts")
    local snapshot = {}
    for name, bytes in pairs(artifacts) do snapshot[name] = bytes end
    local b, descriptors = bundle.verify(raw, snapshot, self.digest)
    local k = key(b.model_id, b.version)
    local pin = {model_id=b.model_id, version=b.version, digest=hash(self, raw),
        preprocessing_digest=descriptors["preprocessing.json"].digest}
    atomic(self, function()
        put(self, "bundle", k, raw)
        for name, bytes in pairs(snapshot) do put(self, "artifact", k .. "/" .. name, bytes) end
    end)
    return pin
end
function Registry:promote(alias, pin, spec)
    assert(bundle.id(alias), "invalid alias")
    assert(type(spec) == "table" and bundle.id(spec.id), "invalid deployment ID")
    pin = bundle.copy(pin)
    local receipt_spec = {id=spec.id, runtime=spec.runtime, target=spec.target,
        configuration=bundle.copy(spec.configuration)}
    local b, artifacts = load_version(self, pin)
    assert(spec.backend == b.backend and spec.adapter == b.adapter, "deployment adapter mismatch")
    assert(type(spec.runtime) == "string" and #spec.runtime > 0 and
        type(spec.target) == "string" and #spec.target > 0 and type(spec.configuration) == "table",
        "missing deployment environment")
    local replay = spec.replay or self.replay
    assert(type(replay) == "function", "reference replay required")
    -- The callback gets detached data. Reload and verify the immutable bytes
    -- after the callback, before publishing the receipt and alias together.
    local artifact_copy = {}
    for name, bytes in pairs(artifacts) do artifact_copy[name] = bytes end
    local actual = replay(bundle.copy(b), artifact_copy)
    assert(bundle.equal(b.reference.outputs, actual, b.reference.tolerance), "reference replay failed")
    b, artifacts = load_version(self, pin)
    local receipt = {schema_version=1, id=receipt_spec.id, model_id=b.model_id, version=b.version,
        digest=pin.digest, preprocessing_digest=pin.preprocessing_digest, run_id=b.run_id,
        backend=b.backend, adapter=b.adapter, runtime=receipt_spec.runtime, target=receipt_spec.target,
        configuration=receipt_spec.configuration, reference_replay={passed=true,
            tolerance=b.reference.tolerance, outputs_digest=hash(self, bundle.encode(actual))}}
    local raw = bundle.encode(receipt)
    atomic(self, function()
        put(self, "deployment", receipt_spec.id, raw)
        put(self, "alias", alias, receipt_spec.id, true)
    end)
    return json.decode(raw)
end
function Registry:deployment(id)
    assert(bundle.id(id), "invalid deployment ID")
    return decode(get(self, "deployment", id), "unknown deployment")
end
function Registry:resolve(alias, operation)
    if not bundle.id(alias) then return nil, "invalid alias" end
    local id = get(self, "alias", alias)
    if not id then return nil, "unknown model alias" end
    local d = self:deployment(id)
    local pin = {model_id=d.model_id, version=d.version, digest=d.digest,
        preprocessing_digest=d.preprocessing_digest, deployment_id=d.id, backend=d.backend, adapter=d.adapter}
    local b = load_version(self, pin)
    if operation ~= b.operation then return nil, "unsupported operation" end
    return pin
end
function Registry:bundle(pin)
    if pin.deployment_id then
        local d = self:deployment(pin.deployment_id)
        for _,k in ipairs({"model_id","version","digest","preprocessing_digest","backend","adapter"}) do
            assert(pin[k] == d[k], "deployment pin mismatch: " .. k)
        end
    end
    return load_version(self, pin)
end
function Registry:trace(result) return require("studio.trace").lookup(self, result) end
return M
