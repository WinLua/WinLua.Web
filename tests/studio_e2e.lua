-- Run the queue and verify phases as separate client processes. Promote B between them.
local cq = require("cqueues")
local condition = require("cqueues.condition")
local json = require("web.json")
local sha256 = require("web_native").sha256
local http = require("studio.http_client")
local equal = require("studio.bundle").equal
local fixtures = dofile("tests/fixtures/studio/model/loader.lua").load()
local phase, port = arg[1], assert(tonumber(arg[2]), "expected a Studio port")
local token = assert(os.getenv("WINLUA_JOB_TOKEN"), "Set WINLUA_JOB_TOKEN")
local client = require("studio.job_client").new({port = port, token = token})
local csv = "x\n-0.5\n0.5\n"
local function write(path, bytes)
    local file <close> = assert(io.open(path, "wb"))
    assert(file:write(bytes))
end
local function request(method, path, headers, body, streaming)
    local options = {port = port, method = method, path = path, headers = headers, body = body}
    if streaming then return http.open(options) end
    return http.request(options)
end
local function as_json(response, status)
    assert(response.status == (status or 200), ("HTTP %d: %s"):format(response.status, response.body))
    return json.decode(response.body)
end
local function enqueue(key, alias, bytes, media, name)
    local job = client:create(key, alias, "predict")
    client:upload(job.id, name, bytes, media)
    return client:submit(job.id)
end
local function completed(id)
    local deadline = cq.monotime() + 5
    repeat
        local job = client:poll(id)
        if job.status == "succeeded" then return job end
        assert(job.status == "running" or job.status == "queued", json.encode(job))
        cq.sleep(0.02)
    until cq.monotime() >= deadline
    error("job did not complete: " .. id)
end
local function verify_prediction(job, fixture, evidence, name)
    local bytes, output = client:download(job.id, "output.json")
    local prediction = json.decode(bytes)
    local trace = client:trace(job.id)
    local expected = json.decode(fixture.manifest)
    assert(job.actual_backend == "cpu" and job.deployment_id == trace.deployment.id)
    assert(trace.deployment.reference_replay.passed and job.model.digest == sha256(fixture.manifest))
    assert(trace.bundle.model_id == expected.model_id and trace.bundle.version == expected.version)
    assert(trace.training.run_id == expected.run_id and trace.build.build_id == "fixture-build-v1")
    assert(trace.deployment.preprocessing_digest == sha256(fixture.artifacts["preprocessing.json"]))
    assert(trace.training.dataset_digest == sha256(fixture.artifacts["dataset.json"]))
    assert(trace.training.build_digest == sha256(fixture.artifacts["build.json"]))
    assert(equal(expected.reference.outputs, prediction, expected.reference.tolerance))
    assert(output.digest == sha256(bytes))
    write(evidence .. "/" .. name .. "-result.json", bytes)
    write(evidence .. "/" .. name .. "-trace.json", json.encode({prediction = prediction,
        output = output, job = job, trace = trace}) .. "\n")
    return trace
end
local function browser_session()
    local login = request("POST", "/api/login", {
        origin = "http://127.0.0.1:" .. port, ["content-type"] = "application/x-www-form-urlencoded"
    }, "username=owner&password=local-fixture-password")
    local session = as_json(login)
    return {cookie = assert(login.headers["set-cookie"]:match("^[^;]+")),
        ["x-csrf-token"] = session.csrf, ["content-type"] = "application/x-www-form-urlencoded"}
end

local queue = cq.new()
if phase == "queue" then
    queue:wrap(function()
        local a = enqueue("promotion-replay", "svm", csv, "text/csv", "input.csv")
        assert(a.status == "queued" and a.model.version == "a")
        write(assert(arg[3]), a.id)
        print("Version A queued as " .. a.id)
    end)
else
    assert(phase == "verify", "usage: studio_e2e.lua queue|verify PORT ...")
    local a_id, evidence, gate = assert(arg[3]), assert(arg[4]), assert(arg[5])
    local database = assert(arg[6])
    local streams, changed = {}, condition.new()
    local after_a, evidence_record
    queue:wrap(function()
        local other = assert(os.getenv("WINLUA_OTHER_JOB_TOKEN"))
        local path = "/api/jobs/" .. a_id
        assert(request("GET", path, {authorization = "Bearer " .. other}).status == 404)
        assert(request("GET", path .. "/outputs/output.json", {authorization = "Bearer " .. token}).status == 404)
        local a = enqueue("promotion-replay", "svm", csv, "text/csv", "input.csv")
        assert(a.id == a_id and a.model.version == "a" and a.status == "queued" and #a.outputs == 0)
        after_a = enqueue("promotion-new", "svm", csv, "text/csv", "input.csv")
        assert(after_a.id ~= a.id and after_a.model.version == "b")
        changed:signal()
    end)
    for _, alias in ipairs({"local-chat", "remote-chat"}) do
        queue:wrap(function()
            local headers = browser_session()
            local created = as_json(request("POST", "/api/chats", headers, "model=" .. alias), 201)
            local path = "/api/chats/" .. created.id
            local stream <close> = request("POST", path .. "/message", headers,
                "message=check+fixture&request_id=one", true)
            assert(stream.status == 200)
            local first = assert(stream:read_chunk())
            streams[alias] = {id = created.id, ended = false}
            changed:signal()
            local text = first .. stream:read_all()
            streams[alias].ended = true
            local history = as_json(request("GET", path, headers))
            local assistant = history.messages[#history.messages]
            local target = alias == "local-chat" and "local" or "remote"
            assert(history.model_alias == alias and text == "Hello from " .. target)
            assert(assistant.status == "complete" and assistant.model_trace.version == target
                and assistant.model_trace.backend == target and #assistant.model_trace.digest == 64
                and assistant.model_trace.deployment_id)
            streams[alias].model = assistant.model_trace
        end)
    end
    queue:wrap(function()
        local deadline = cq.monotime() + 5
        while not (after_a and streams["local-chat"] and streams["remote-chat"]) do
            assert(cq.monotime() < deadline, "both chat streams and the version B job must be ready")
            changed:wait(0.05)
        end
        write(gate, "run\n")
        local a = completed(a_id)
        assert(not streams["local-chat"].ended and not streams["remote-chat"].ended,
            "SVM A must finish while both chat conversations are streaming")
        local b = completed(after_a.id)
        local trace_a = verify_prediction(a, fixtures["svm-a"], evidence, "svm-a")
        local trace_b = verify_prediction(b, fixtures["svm-b"], evidence, "svm-b")
        assert(trace_a.deployment.id ~= trace_b.deployment.id)
        local cnn = enqueue("cnn-through-outbox", "cnn", '{"rows":[[1,0,0],[-1,0,0]]}',
            "application/json", "input.json")
        cnn = completed(cnn.id)
        verify_prediction(cnn, fixtures.cnn, evidence, "cnn")

        local headers = browser_session()
        local page = request("GET", "/studio/jobs", headers)
        assert(page.status == 200 and page.body:find("/studio/jobs.js", 1, true))
        assert(request("GET", "/studio/jobs.js", headers).status == 200)
        local unauthorized = request("POST", "/api/jobs", {cookie = headers.cookie,
            ["content-type"] = "application/json"}, '{}')
        assert(unauthorized.status == 403)
        local browser_job = as_json(request("GET", "/api/jobs/" .. a.id, headers))
        assert(browser_job.id == a.id and browser_job.model.version == "a")

        local coding_headers = {authorization = "Bearer " .. token, ["content-type"] = "application/json"}
        local available = as_json(request("GET", "/v1/models", coding_headers))
        assert(#available.data == 2 and available.data[2].id == "remote-chat")
        local coding = request("POST", "/v1/chat/completions", coding_headers, json.encode({model = "remote-chat",
            messages = {{role = "user", content = "code fixture"}}, stream = true}))
        assert(coding.status == 200 and coding.body:find("data: [DONE]", 1, true))
        local db = require("web.sqlite").open(database)
        local usage = assert(db:query("SELECT outcome,model_trace FROM api_usage ORDER BY id DESC LIMIT 1")[1])
        db:close()
        local code_trace = json.decode(usage.model_trace)
        assert(usage.outcome == "complete" and code_trace.backend == "remote" and code_trace.version == "remote")
        evidence_record = {same_job_on_reconnect = a.id, new_version_job = b.id, cnn_job = cnn.id,
            svm_completed_during_two_streams = true, coding = code_trace}
    end)
    assert(queue:loop())
    assert(streams["remote-chat"].id ~= streams["local-chat"].id)
    evidence_record.conversations = streams
    write(evidence .. "/acceptance.json", json.encode(evidence_record) .. "\n")
    print("Studio end-to-end passed: A survived promotion, reconnect and two active streams; B, CNN and coding verified")
    return
end
assert(queue:loop())
