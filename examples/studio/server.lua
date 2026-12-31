local json = require("web.json")
local native = require("web_native")
local transport = require("web.transport")
local store_module = require("examples.chat.store")
local registry_module = require("studio.registry")
local function exists(path)
    if not path then return false end
    local file = io.open(path, "rb")
    if not file then return false end
    file:close()
    return true
end
local function serve(path, port, remote_port, stop_file)
    local fixture_mode = os.getenv("WEB_STUDIO_FIXTURE_MODE")
    local durable_config = os.getenv("WEB_STUDIO_DURABLE_CONFIG")
    assert(fixture_mode == nil or fixture_mode == "1", "Invalid WEB_STUDIO_FIXTURE_MODE")
    assert((fixture_mode == "1") ~= (durable_config ~= nil and durable_config ~= ""),
        "Set exactly one of WEB_STUDIO_FIXTURE_MODE=1 or WEB_STUDIO_DURABLE_CONFIG")
    local instance = require("examples.studio.app").open({
        path=path, remote_port=remote_port, stop_file=stop_file, fixture=fixture_mode=="1",
        durable_config=durable_config, gate=os.getenv("WEB_STUDIO_FIXTURE_RUN_GATE")
    })
    local ok, failure = pcall(transport.serve, instance.app, {port=port, timeout=10,
        on_listen=function(bound)
            instance.initialize()
            print("Studio listening on 127.0.0.1:" .. bound)
            io.stdout:flush()
        end,
        should_stop=stop_file and function() return exists(stop_file) end})
    instance.close()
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
        return require("examples.studio.app").promote(registry, numeric, nil, alias, assert(entries[name]))
    end)
    store:close()
    assert(ok, receipt)
    print(json.encode(receipt))
else
    local path, port, remote_port, stop_file = arg[1], tonumber(arg[2]), tonumber(arg[3]), arg[4]
    assert(path and port and remote_port, "Usage: studio DATABASE PORT MODEL_SERVICE_PORT [STOP_FILE]")
    serve(path, port, remote_port, stop_file)
end
