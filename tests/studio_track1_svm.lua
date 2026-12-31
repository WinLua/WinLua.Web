package.path = "lua/?.lua;lua/?/init.lua;" .. package.path
local native = require("web_native")
local json = require("web.json")
local track = require("studio.track1_svm")
local registry = require("studio.registry")
local dir = assert(arg[1], "pass native bundle directory")
local raw, artifacts = track.read(dir)
local function failure(fn) assert(not pcall(fn), "expected failure") end
-- This test exercises registry wiring. The integration replay executes LIBSVM.
local function reference(_, a) return json.decode(a["reference-output.json"]) end
local db = require("web.sqlite").open(":memory:")
local r = registry.new({digest=native.sha256,db=db,replay=reference})
local pin = r:register(raw, artifacts)
assert(pin.digest == native.sha256(raw))
assert(pin.version == json.decode(raw).model_version)
local spec = {id="track1-deployment",backend="cpu",adapter="libsvm-v337",
    runtime="libsvm-v337",target="cpu",configuration={}}
r:promote("svm", pin, spec)
local resolved = assert(r:resolve("svm", "predict"))
local b, stored = r:bundle(resolved)
for _,name in ipairs(track.names) do assert(stored[name] == artifacts[name]) end
assert(b.version == pin.version)
local reopened = registry.new({digest=native.sha256,db=db,replay=reference})
local trace = reopened:trace({outcome="succeeded",model=resolved,actual_backend="cpu",
    deployment_id=resolved.deployment_id})
assert(trace.training.run_id == b.run_id and trace.build.backend == "libsvm")
local bad = {}
for k,v in pairs(artifacts) do bad[k]=v end
bad["model.libsvm"] = bad["model.libsvm"] .. " "
failure(function() r:register(raw,bad) end)
bad["model.libsvm"] = artifacts["model.libsvm"]
bad["run.json"] = bad["run.json"] .. " "
failure(function() r:register(raw,bad) end)
local failed = {}
for k,v in pairs(spec) do failed[k]=v end
failed.id="bad-replay"
failed.replay=function() return {} end
failure(function() r:promote("svm",pin,failed) end)
assert(r:resolve("svm","predict").deployment_id == resolved.deployment_id)
db:close()
print("PASS native Track 1 bundle registry")
