local cq = require("cqueues")
local web = require("web")
local json = require("web.json")
local native = require("web_native")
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

local M = {promote=promote}
function M.open(options)
    local remote_port = options.remote_port
    local store, auth = require("examples.chat.providers")({path = options.path, origin = options.origin})
    local registry = registry_module.new({digest = native.sha256, db = store.db})
    local numeric = require("studio.numeric").new(registry)
    local generation = generation_module.new(registry, {
        locals = {chat = generation_module.fixture}, remotes = remote_port and {chat = {port = remote_port}} or {}
    })
    local selector = require("studio.model_selection").new(registry, options.local_only and {"local-chat"} or {"local-chat", "remote-chat"}, "local-chat")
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

    local gate = options.gate
    local function schedule(id, controller)
        assert(cq.running()):wrap(function()
            while gate and not exists(gate) do
                if exists(options.stop_file) then return end
                cq.sleep(0.02)
            end
            controller:run(id)
        end)
    end
    local controller, fixtures, entries
    if options.fixture then
        fixtures = dofile("tests/fixtures/studio/model/loader.lua")
        entries = fixtures.load()
        controller = require("studio.test_controller").new({registry = registry, numeric = numeric,
            sha256 = native.sha256, id = function() return store:random(16) end, schedule = schedule})
    else
        controller = durable_controller(store, registry, assert(options.durable_config))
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
    local function initialize()
        store:recover()
        repository:recover()
        for alias, name in pairs(options.defaults or (fixtures and fixtures.defaults) or {}) do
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
    end
    return {app=app, store=store, repository=repository, registry=registry, initialize=initialize,
        close=function() store:close() end}
end
return M
