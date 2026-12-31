-- In-memory controller for gateway qualification. Track 3 owns durable state.
local M = {}
local function fail(status, message) return nil, status, message end
local function copy(t)
    local r = {}
    for k,v in pairs(t) do r[k] = type(v) == "table" and copy(v) or v end
    return r
end
local function name_ok(s)
    return type(s) == "string" and #s <= 96 and s:match("^[%w][%w_.-]*$") ~= nil
end
local function digest_ok(s)
    return type(s) == "string" and #s == 64 and s:match("^[0-9a-f]+$") ~= nil
end
local function media_ok(s)
    return type(s) == "string" and #s <= 128 and s:match("^[%w.+-]+/[%w.+-]+$") ~= nil
end
function M.new(options)
    assert(options.registry and options.numeric and options.sha256 and options.id)
    local registry, numeric, sha, new_id = options.registry, options.numeric, options.sha256, options.id
    local jobs, keys, sequence = {}, {}, 0
    local self = {}
    local function owned(scope, id)
        local j = jobs[id]
        return j and j.scope == scope and j or nil
    end
    local function public(j)
        local inputs, outputs = {}, {}
        for _,v in pairs(j.inputs) do inputs[#inputs+1] = copy(v.descriptor) end
        table.sort(inputs, function(a,b) return a.name < b.name end)
        if j.status == "succeeded" then
            for _,v in pairs(j.outputs) do outputs[#outputs+1] = copy(v.descriptor) end
            table.sort(outputs, function(a,b) return a.name < b.name end)
        end
        return {schema_version=1, id=j.id, status=j.status, operation=j.operation,
            model=j.pin and copy(j.pin) or nil, inputs=inputs, outputs=outputs, attempt_id=j.attempt_id,
            outcome=j.outcome, actual_backend=j.actual_backend, deployment_id=j.deployment_id}
    end
    function self:create(scope, req)
        if type(scope) ~= "string" or scope == "" then return fail(401, "Authentication required") end
        if type(req) ~= "table" or req.schema_version ~= 1 or not name_ok(req.submission_key)
            or not name_ok(req.model) or not name_ok(req.operation) then return fail(400, "Invalid job request") end
        for k in pairs(req) do
            if k ~= "schema_version" and k ~= "submission_key" and k ~= "model" and k ~= "operation" then
                return fail(400, "Unknown request field")
            end
        end
        keys[scope] = keys[scope] or {}
        local old = keys[scope][req.submission_key]
        if old then
            local j = jobs[old]
            if j.model ~= req.model or j.operation ~= req.operation then return fail(409, "Submission key conflict") end
            return public(j)
        end
        local id = new_id()
        assert(name_ok(id) and not jobs[id], "invalid or duplicate job ID")
        local j = {id=id, scope=scope, model=req.model, operation=req.operation,
            status="staged", inputs={}, outputs={}, pending={}}
        jobs[id], keys[scope][req.submission_key] = j, id
        return public(j)
    end
    function self:upload(scope,id,name,bytes,media,digest)
        local j = owned(scope,id)
        if not j then return fail(404, "Job not found") end
        if not name_ok(name) or type(bytes) ~= "string" or not media_ok(media) or not digest_ok(digest) then
            return fail(400, "Invalid input")
        end
        if #bytes > (options.max_artifact or 1048576) then return fail(413, "Input too large") end
        if sha(bytes) ~= digest then return fail(422, "Input digest mismatch") end
        local old = j.inputs[name]
        if old and old.descriptor.digest == digest and old.descriptor.media_type == media
            and old.descriptor.length == #bytes then return public(j) end
        if j.status ~= "staged" then return fail(409, "Submitted inputs are immutable") end
        j.inputs[name] = {bytes=bytes, descriptor={name=name, media_type=media, length=#bytes, digest=digest}}
        return public(j)
    end
    function self:submit(scope,id)
        local j = owned(scope,id)
        if not j then return fail(404, "Job not found") end
        if j.status ~= "staged" then return public(j) end
        if not next(j.inputs) then return fail(409, "At least one input is required") end
        -- Registry access may yield. Block edits and duplicate resolution during it.
        j.status = "resolving"
        local ok, pin, err = pcall(registry.resolve, registry, j.model, j.operation)
        if not ok then j.status = "staged"; error(pin, 0) end
        if not pin then j.status = "staged" end
        if not pin then return fail(404, err or "Model unavailable") end
        j.pin = copy(pin)
        j.status = "queued"
        if options.schedule then options.schedule(id, self) end
        return public(j)
    end
    function self:get(scope,id)
        local j = owned(scope,id)
        if not j then return fail(404, "Job not found") end
        return public(j)
    end
    function self:output(scope,id,name)
        local j = owned(scope,id)
        if not j or j.status ~= "succeeded" or not j.outputs[name] then return fail(404, "Output unavailable") end
        local o = j.outputs[name]
        if #o.bytes ~= o.descriptor.length or sha(o.bytes) ~= o.descriptor.digest then
            return fail(500, "Output verification failed")
        end
        return o.bytes, copy(o.descriptor)
    end
    function self:trace(scope,id)
        local j = owned(scope,id)
        if not j then return fail(404, "Job not found") end
        if j.status ~= "succeeded" then return fail(409, "Result unavailable") end
        local result = copy(j.pin)
        result.id, result.outcome = j.id, "succeeded"
        result.actual_backend, result.deployment_id = j.actual_backend, j.deployment_id
        result.outputs, result.attempt_id = public(j).outputs, j.attempt_id
        return registry:trace(result)
    end
    function self:claim(id)
        local j = jobs[id]
        if not j or j.status ~= "queued" then return nil end
        sequence = sequence + 1
        j.status, j.attempt_id = "running", "attempt-" .. sequence
        return j.attempt_id
    end
    function self:stage_output(id,attempt,name,bytes,media)
        local j = jobs[id]
        if not j or j.status ~= "running" or j.attempt_id ~= attempt then return nil end
        assert(name_ok(name) and type(bytes) == "string" and media_ok(media))
        j.pending[name] = {bytes=bytes, descriptor={name=name, media_type=media, length=#bytes, digest=sha(bytes)}}
        return true
    end
    function self:finish(id,attempt,names,execution)
        local j = jobs[id]
        if not j or j.status ~= "running" or j.attempt_id ~= attempt or type(names) ~= "table" or #names == 0 then return nil end
        if type(execution) ~= "table" or execution.backend ~= j.pin.backend
            or execution.deployment_id ~= j.pin.deployment_id then return nil end
        local out = {}
        for _,name in ipairs(names) do
            local v = j.pending[name]
            if not v or out[name] or #v.bytes ~= v.descriptor.length or sha(v.bytes) ~= v.descriptor.digest then return nil end
            out[name] = v
        end
        for name in pairs(j.pending) do if not out[name] then return nil end end
        j.actual_backend, j.deployment_id = execution.backend, execution.deployment_id
        j.outputs, j.pending, j.status, j.outcome = out, {}, "succeeded", "succeeded"
        return true
    end
    function self:run(id)
        local attempt = self:claim(id)
        if not attempt then return nil end
        local j, inputs = jobs[id], {}
        for name,v in pairs(j.inputs) do inputs[name] = {bytes=v.bytes, media_type=v.descriptor.media_type} end
        local ok, outputs, execution = pcall(numeric.execute, numeric, copy(j.pin), inputs)
        if not ok or type(outputs) ~= "table" then
            j.status, j.outcome = "failed", "execution_failed"
            return nil
        end
        if type(execution) ~= "table" or execution.backend ~= j.pin.backend or execution.deployment_id ~= j.pin.deployment_id then
            j.status, j.outcome = "failed", "execution_identity_mismatch"
            return nil
        end
        local names = {}
        for name,v in pairs(outputs) do
            self:stage_output(id, attempt, name, v.bytes, v.media_type)
            names[#names+1] = name
        end
        return self:finish(id, attempt, names, execution)
    end
    return self
end
return M
