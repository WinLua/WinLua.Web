-- In-process gateway qualification without network or filesystem writes.
local web = require("web")
local controller = require("studio.test_controller")
local gateway = require("studio.jobs")
local client = require("studio.job_client")
-- Deterministic test double. Production injects SHA-256.
local function sha(s)
    local n = 0
    for i=1,#s do n = (n * 131 + s:byte(i)) & 0xffffffff end
    return ("%08x"):format(n):rep(8)
end
local serial, resolutions, version = 0, 0, "A"
local registry = {}
function registry:resolve(alias, op)
    resolutions = resolutions + 1
    if alias ~= "model" or op ~= "predict" then return nil, "Model unavailable" end
    return {model_id="svm", version=version, digest=sha(version), preprocessing_digest=sha("prep"),
        deployment_id="deployment-" .. version, backend="cpu", adapter="numeric"}
end
function registry:trace(result)
    assert(result.outcome == "succeeded" and result.actual_backend == "cpu")
    return result
end
local numeric = {}
function numeric:execute(pin, inputs)
    return {["output.json"]={bytes=inputs["input.json"].bytes .. pin.version, media_type="application/json"}},
        {backend="cpu", deployment_id=pin.deployment_id}
end
local ctl = controller.new({registry=registry, numeric=numeric, sha256=sha,
    id=function() serial=serial+1; return "job-" .. serial end})
local app = web.new()
gateway.mount(app, {controller=ctl, authenticate=function(ctx)
    local token = ctx.request.headers.authorization
    if token == "Bearer alice" then return "alice" end
    if token == "Bearer bob" then return "bob" end
    return nil, 401
end})
local function request(o)
    local res = {}
    function res:send(status, body, headers) self.status, self.body, self.headers = status, body, headers; return true end
    app:handle({method=o.method, target=o.path, body=o.body, headers=o.headers}, res)
    return res
end
local alice = client.new({port=1, token="alice", sha256=sha, request=request})
local bob = client.new({port=1, token="bob", sha256=sha, request=request})
local first = alice:create("key-1", "model", "predict")
assert(first.status == "staged" and resolutions == 0)
assert(alice:create("key-1", "model", "predict").id == first.id)
assert(not pcall(alice.create, alice, "key-1", "other", "predict"))
assert(not pcall(bob.poll, bob, first.id))
assert(not pcall(alice.submit, alice, first.id))
assert(not ctl:upload("alice", first.id, "input.json", "data", "application/json", sha("bad")))
alice:upload(first.id, "input.json", "data", "application/json")
local submitted = alice:submit(first.id)
assert(submitted.status == "queued" and submitted.model.version == "A" and resolutions == 1)
version = "B"
assert(alice:submit(first.id).id == first.id and resolutions == 1)
assert(alice:create("key-1", "model", "predict").model.version == "A")
assert(not pcall(alice.upload, alice, first.id, "input.json", "changed", "application/json"))
assert(alice:upload(first.id, "input.json", "data", "application/json").id == first.id)
local attempt = assert(ctl:claim(first.id))
assert(ctl:stage_output(first.id, attempt, "output.json", "dataA", "application/json"))
assert(alice:poll(first.id).status == "running" and #alice:poll(first.id).outputs == 0)
assert(not pcall(alice.download, alice, first.id, "output.json"))
assert(not ctl:finish(first.id, "stale", {"output.json"}))
assert(not ctl:finish(first.id, attempt, {"output.json", "missing"}))
assert(not ctl:finish(first.id, attempt, {"output.json"}, {backend="wrong", deployment_id="deployment-A"}))
assert(ctl:finish(first.id, attempt, {"output.json"}, {backend="cpu", deployment_id="deployment-A"}))
-- Recreate the client to simulate disconnect and later reconnect.
alice = client.new({port=1, token="alice", sha256=sha, request=request})
local bytes, descriptor = alice:download(first.id, "output.json")
assert(bytes == "dataA" and descriptor.digest == sha(bytes))
assert(alice:trace(first.id).version == "A")
assert(not pcall(bob.download, bob, first.id, "output.json"))
local small = client.new({port=1, token="alice", sha256=sha, max_output_bytes=4, request=function(o)
    assert(not o.path:match("/outputs/"), "download started before checking the descriptor length")
    return request(o)
end})
local allowed, storage_error = pcall(small.download, small, first.id, "output.json")
assert(not allowed and tostring(storage_error):find("Output exceeds Studio download limit", 1, true))
local second = alice:create("key-2", "model", "predict")
alice:upload(second.id, "input.json", "data", "application/json")
assert(alice:submit(second.id).model.version == "B")
assert(ctl:run(second.id))
assert(alice:download(second.id, "output.json") == "dataB")
local corrupt = client.new({port=1, token="alice", sha256=sha, request=function(o)
    local r = request(o)
    if o.path:match("/outputs/") then r.body = r.body .. "tampered" end
    return r
end})
assert(not pcall(corrupt.download, corrupt, first.id, "output.json"))
-- Resolution may yield while accessing a persistent registry.
local third = alice:create("key-3", "model", "predict")
alice:upload(third.id, "input.json", "data", "application/json")
local resolve = registry.resolve
function registry:resolve(alias, op)
    coroutine.yield("resolving")
    return resolve(self, alias, op)
end
local pending = coroutine.create(function() return ctl:submit("alice", third.id) end)
local ok, state = coroutine.resume(pending)
assert(ok and state == "resolving")
assert(ctl:submit("alice", third.id).status == "resolving")
assert(not ctl:upload("alice", third.id, "input.json", "new", "application/json", sha("new")))
local done, result = coroutine.resume(pending)
assert(done and result.status == "queued" and result.model.version == "B")
registry.resolve = resolve
print("studio jobs: passed")
