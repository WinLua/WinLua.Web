package.path = "lua/?.lua;lua/?/init.lua;" .. package.path
local json = require("web.json")
local native = require("web_native")
local registry = require("studio.registry")
local bundle = require("studio.bundle")
local numeric = require("studio.numeric").new()
local fixtures = dofile("tests/fixtures/studio/model/loader.lua")
local entries = fixtures.load()
local function replay(b, artifacts)
    if b.operation == "predict" then return numeric:replay(b, artifacts) end
    return {text="Hello from " .. b.version}
end
local function expect_failure(fn)
    local ok = pcall(fn)
    assert(not ok, "expected failure")
end
local function exercise(db)
    local r = registry.new({digest=native.sha256, db=db, replay=replay})
    local pins = {}
    for name, e in pairs(entries) do pins[name] = r:register(e.manifest, e.artifacts) end
    for alias, name in pairs(fixtures.defaults) do r:promote(alias, pins[name], entries[name].spec) end
    local a = assert(r:resolve("svm", "predict"))
    assert(a.version == "a")
    assert(not r:resolve("svm", "chat"))
    assert(not r:resolve("missing", "predict"))
    local a_bundle, a_artifacts = r:bundle(a)
    local first = numeric:replay(a_bundle, a_artifacts)
    assert(first.predictions[1] == -1 and first.predictions[2] == 1)
    r:promote("svm", pins["svm-b"], entries["svm-b"].spec)
    local b = assert(r:resolve("svm", "predict"))
    assert(b.version == "b" and a.digest ~= b.digest)
    local old_bundle, old_artifacts = r:bundle(a)
    local old = numeric:replay(old_bundle, old_artifacts)
    local new_bundle, new_artifacts = r:bundle(b)
    local new = numeric:replay(new_bundle, new_artifacts)
    assert(old.predictions[1] == -1 and new.predictions[1] == 1)
    local executor = require("studio.numeric").new(r)
    local input = {["input.json"]={bytes='{"rows":[[-0.5],[0.5]]}',media_type="application/json"}}
    local old_output = json.decode(executor:execute(a, input)["output.json"].bytes)
    local new_output = json.decode(executor:execute(b, input)["output.json"].bytes)
    assert(old_output.predictions[1] == -1 and new_output.predictions[1] == 1)
    local trace = r:trace({outcome="success",status="succeeded",model=a})
    assert(trace.training.run_id == "svm-run-a" and trace.deployment.id == a.deployment_id)
    assert(trace.build.build_id == "fixture-build-v1")
    assert(r:trace({outcome="succeeded",model=b}).training.run_id == "svm-run-b")
    local wrong = bundle.copy(a)
    wrong.version = "b"
    expect_failure(function() r:bundle(wrong) end)
    expect_failure(function() r:trace({outcome="succeeded",model=wrong}) end)
    wrong = bundle.copy(a)
    wrong.backend = "other"
    expect_failure(function() r:trace({outcome="succeeded",model=wrong}) end)
    local tampered = {}
    for k,v in pairs(entries["svm-a"].artifacts) do tampered[k]=v end
    tampered["model.json"] = tampered["model.json"] .. " "
    expect_failure(function() r:register(entries["svm-a"].manifest, tampered) end)
    local changed = json.decode(entries["svm-a"].manifest)
    changed.input_contract.extra = true
    expect_failure(function() r:register(changed, entries["svm-a"].artifacts) end)
    local bad = bundle.copy(entries["svm-a"].spec)
    bad.id = "bad-replay"
    bad.replay = function() return {predictions={0},scores={0}} end
    expect_failure(function() r:promote("svm", pins["svm-a"], bad) end)
    assert(r:resolve("svm", "predict").version == "b")
    local detached = r:deployment(a.deployment_id)
    detached.version = "mutated"
    a_bundle.version = "mutated"
    a_artifacts["model.json"] = "mutated"
    assert(r:bundle(a).version == "a")
    for alias,name in pairs(fixtures.defaults) do
        local pin = assert(r:resolve(alias, name:match("^chat") and "chat" or "predict"))
        local manifest, artifacts = r:bundle(pin)
        assert(bundle.equal(manifest.reference.outputs, replay(manifest, artifacts), manifest.reference.tolerance))
    end
    if db then
        local reopened = registry.new({digest=native.sha256, db=db, replay=replay})
        assert(reopened:resolve("svm", "predict").version == "b")
        assert(reopened:trace({outcome="succeeded",model=a}).training.run_id == "svm-run-a")
    end
end
exercise(nil)
local db = require("web.sqlite").open(":memory:")
exercise(db)
db:close()
print("PASS studio registry, replay, persistence, promotion and trace")
