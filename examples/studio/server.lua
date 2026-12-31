local cq = require("cqueues")
local web = require("web")
local json = require("web.json")
local native = require("web_native")
local transport = require("web.transport")
local store_module = require("examples.chat.store")
local registry_module = require("studio.registry")
local generation_module = require("studio.generation")
local models = require("examples.studio.models")
local function promote(registry, numeric, generation, alias, entry, remote_port)
    local pin = registry:register(entry.manifest, entry.artifacts)
    local spec = entry.spec
    local prediction = spec.adapter == "svm-cpu" or spec.adapter == "cnn-cpu"
    local remote = spec.adapter == "chat-remote"
    local source = prediction and "lua/studio/numeric.lua" or "lua/studio/generation.lua"
    spec.runtime = "WinLua4 " .. _VERSION
    spec.target = remote and "127.0.0.1:" .. remote_port or "Studio CPU process"
    local adapter_digest = native.sha256(native.resource(source))
    local service_digest = remote and native.sha256(native.resource("examples/studio/model_service.lua"))
    spec.configuration = {fixture = true, adapter_sha256 = adapter_digest, service_sha256 = service_digest or nil}
    spec.id = spec.id .. "-" .. native.sha256(spec.target .. adapter_digest .. (service_digest or "")):sub(1, 16)
    pin.adapter, pin.backend = spec.adapter, spec.backend
    spec.replay = function(bundle, artifacts)
        if prediction then return numeric:replay(bundle, artifacts) end
        local ticket = assert(generation:submit_messages(pin, bundle.reference.inputs.messages, 96))
        local ok, text = pcall(function()
            local parts, deadline = {}, cq.monotime() + 10
            repeat
                local part, done = ticket:poll()
                if part then parts[#parts + 1] = part end
                if done then return table.concat(parts) end
                cq.sleep(0.003)
            until cq.monotime() >= deadline
            error("generation reference replay timed out")
        end)
        ticket:close()
        assert(ok, text)
        return {text = text}
    end
    return registry:promote(alias, pin, spec)
end

local function exists(path)
    if not path then return false end
    local file = io.open(path, "rb")
    if not file then return false end
    file:close()
    return true
end

local function durable_controller(store, registry, config_path)
    local config = assert(loadfile(config_path, "t"))()
    assert(type(config) == "table", "expected a trusted Studio configuration table")
    return require("studio.durable_controller").new({
        db = store.db, registry = registry, sha256 = native.sha256,
        id = function() return store:random(16) end,
        artifacts = require("workers.artifacts").open(config.artifact_root),
        port = config.controller_port, accounts = config.accounts, scratch = config.scratch_root
    })
end

local function serve(path, port, remote_port, stop_file)
    local fixture_mode = os.getenv("WEB_STUDIO_FIXTURE_MODE")
    local durable_config = os.getenv("WEB_STUDIO_DURABLE_CONFIG")
    assert(fixture_mode == nil or fixture_mode == "1", "Invalid WEB_STUDIO_FIXTURE_MODE")
    assert((fixture_mode == "1") ~= (durable_config ~= nil and durable_config ~= ""),
        "Set exactly one of WEB_STUDIO_FIXTURE_MODE=1 or WEB_STUDIO_DURABLE_CONFIG")
    local store, auth = require("examples.chat.providers")({path = path})
    local registry = registry_module.new({digest = native.sha256, db = store.db})
    local numeric = require("studio.numeric").new(registry)
    local generation = generation_module.new(registry, {
        locals = {chat = generation_module.fixture}, remotes = {chat = {port = remote_port}}
    })
    local selector = require("studio.model_selection").new(registry, {"local-chat", "remote-chat"}, "local-chat")
    local acquire = require("web.generation_limit").new(4)
    local chat = require("examples.chat.app")(store, auth, models.new(selector, generation), "studio", 8, acquire,
        {sidebar_trial = os.getenv("WEB_CHAT_SIDEBAR_TRIAL") == "1"})
    local repository = require("examples.remote.repository").new(store.db)

    local function authenticate(ctx, write)
        if ctx.request.headers.authorization then
            local principal = repository:authenticate(ctx.request.headers.authorization)
            if principal then return tostring(principal.user_id) end
            return nil, 401, "A valid API key is required"
        end
        -- Reuse the session middleware and let the jobs route send its errors.
        local request = {request = ctx.request, error = function(_, status, message) return nil, status, message end}
        return auth.required(request, function()
            local function scope() return tostring(request.user.id) end
            if write then return auth.csrf(request, scope) end
            return scope()
        end)
    end

    local gate = os.getenv("WEB_STUDIO_FIXTURE_RUN_GATE")
    local function schedule(id, controller)
        assert(cq.running()):wrap(function()
            while gate and not exists(gate) do
                if exists(stop_file) then return end
                cq.sleep(0.02)
            end
            controller:run(id)
        end)
    end
    local controller, fixtures, entries
    if fixture_mode == "1" then
        fixtures = dofile("tests/fixtures/studio/model/loader.lua")
        entries = fixtures.load()
        controller = require("studio.test_controller").new({registry = registry, numeric = numeric,
            sha256 = native.sha256, id = function() return store:random(16) end, schedule = schedule})
    else
        controller = durable_controller(store, registry, durable_config)
    end
    require("studio.jobs").mount(chat, {controller = controller, authenticate = authenticate, browser = true})

    local coding = web.new({clock = cq.monotime})
    local engine = models.openai(selector, generation, {},
        {max_output = 128, deadline = 30, clock = cq.monotime, sleep = cq.sleep})
    require("web.openai").mount(coding, engine, require("examples.remote.access").new(repository, acquire, cq.monotime))
    local app = {handle = function(_, request, response)
        local routes = request.target:match("^/v1/") and coding or chat
        return routes:handle(request, response)
    end}

    local ok, failure = pcall(transport.serve, app, {port = port, timeout = 10,
        on_listen = function(bound)
            store:recover()
            repository:recover()
            for alias, name in pairs(fixtures and fixtures.defaults or {}) do
                local entry = assert(entries[name])
                local description = json.decode(entry.manifest)
                local pin = registry:resolve(alias, description.operation)
                if not pin then
                    promote(registry, numeric, generation, alias, entry, remote_port)
                elseif alias == "remote-chat" then
                    assert(registry:deployment(pin.deployment_id).target == "127.0.0.1:" .. remote_port,
                        "use the recorded model-service port or a fresh fixture database")
                end
            end
            print("Studio listening on 127.0.0.1:" .. bound)
            io.stdout:flush()
        end,
        should_stop = stop_file and function() return exists(stop_file) end})
    store:close()
    if not ok then error(failure, 0) end
end

local function file_bytes(path, max_size)
    local file <close> = assert(io.open(path, "rb"))
    local bytes = assert(file:read(max_size + 1), "empty file")
    assert(#bytes <= max_size, "operator input exceeds the size limit")
    return bytes
end

local function import_svm(registry, alias, directory, replay_path, solver_path, target)
    local raw, artifacts = require("studio.track1_svm").read(directory)
    local pin = registry:register(raw, artifacts)
    local replay = json.decode(file_bytes(replay_path, 1024 * 1024))
    assert(replay.model_id == pin.model_id and replay.model_version == pin.version,
        "reference replay is for a different model")
    local solver_digest = native.sha256(file_bytes(solver_path, 64 * 1024 * 1024))
    local deployment_digest = native.sha256(pin.digest .. solver_digest .. target)
    return registry:promote(alias, pin, {
        id = "deployment-libsvm-" .. deployment_digest:sub(1, 32), backend = "cpu", adapter = "libsvm-v337",
        runtime = "Torch-N LIBSVM v337", target = target,
        configuration = {solver_sha256 = solver_digest},
        replay = function()
            return {schema = replay.schema, kind = replay.kind, rows = replay.rows}
        end
    })
end

if arg[1] == "import-svm" then
    local path, alias, directory, replay, solver, target = table.unpack(arg, 2)
    assert(path and alias and directory and replay and solver and target and #arg == 7,
        "Usage: studio import-svm DATABASE ALIAS BUNDLE_DIR REPLAY_JSON SOLVER_BINARY TARGET")
    local store = store_module.open(path)
    local ok, receipt = pcall(function()
        local registry = registry_module.new({digest = native.sha256, db = store.db})
        return import_svm(registry, alias, directory, replay, solver, target)
    end)
    store:close()
    assert(ok, receipt)
    print(json.encode(receipt))
elseif arg[1] == "promote" then
    local path, alias, name = arg[2], arg[3], arg[4]
    assert(path and alias == "svm" and (name == "svm-a" or name == "svm-b"),
        "Usage: studio promote DATABASE svm svm-a|svm-b")
    local entries = dofile("tests/fixtures/studio/model/loader.lua").load()
    local store = store_module.open(path)
    local ok, receipt = pcall(function()
        local registry = registry_module.new({digest = native.sha256, db = store.db})
        local numeric = require("studio.numeric").new(registry)
        return promote(registry, numeric, nil, alias, assert(entries[name]))
    end)
    store:close()
    assert(ok, receipt)
    print(json.encode(receipt))
else
    local path, port, remote_port, stop_file = arg[1], tonumber(arg[2]), tonumber(arg[3]), arg[4]
    assert(path and port and remote_port, "Usage: studio DATABASE PORT MODEL_SERVICE_PORT [STOP_FILE]")
    serve(path, port, remote_port, stop_file)
end
