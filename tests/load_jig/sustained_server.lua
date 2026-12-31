-- Disposable multi-host Web process. Each fixture owns a separate SQLite file.
local cq = require "cqueues"
local json = require "web.json"
local transport = require "web.transport"
local data = require "tests.load_jig.data"
local fixture = require "tests.load_jig.fixture"
local studio_fixture = require "tests.load_jig.studio_fixture"

local dir, db_count, studio_count, rate, seconds, bytes, rows, row_bytes = ...
local function integer(value, lo, hi)
    local number = tonumber(value)
    assert(math.type(number) == "integer" and number >= lo and number <= hi, "invalid case argument")
    return number
end

assert(dir and dir ~= "", "missing case directory")
db_count, studio_count = integer(db_count, 1, 128), integer(studio_count, 0, 2)
assert(studio_count ~= 1, "select either zero or two Studio apps")
rate, seconds = integer(rate, 1, 225), integer(seconds, 4, 300)
bytes, rows, row_bytes = integer(bytes, 4096, 524288), integer(rows, 256, 8192), integer(row_bytes, 64, 4096)
assert(db_count * rows * row_bytes <= 192 * 1024 * 1024, "case exceeds the seed data budget")
assert(math.ceil(rate * seconds / 4) * bytes <= 9 * 1024 * 1024 * 1024, "case exceeds the journal budget")

local function write(name, contents)
    local dest = dir .. "/" .. name
    local f = assert(io.open(dest .. ".partial", "wb"))
    assert(f:write(contents))
    assert(f:close())
    assert(os.rename(dest .. ".partial", dest))
end

local stop_path = dir .. "/stop"
local function stop_requested()
    local file <close> = io.open(stop_path, "rb")
    return file ~= nil
end

local dbs, studios, sites, seeds = {}, {}, {}, {}
local checked_dbs, checked_studios = {}, {}
local queue = cq.new()
local function sample_loop()
    local output <close> = assert(io.open(dir .. "/server-samples.csv", "wb"))
    assert(output:write("elapsed_seconds,cpu_seconds,lag_ms\n"))
    local origin
    while not stop_requested() do
        if not origin then
            local marker <close> = io.open(dir .. "/measure-start", "rb")
            if marker then origin = tonumber(marker:read("*l")) end
        end
        local due = cq.monotime() + .05
        cq.sleep(.05)
        local now = cq.monotime()
        if origin and now >= origin + seconds + 1 then break end
        if origin and now >= origin and now < origin + seconds then
            assert(output:write(("%.6f,%.6f,%.3f\n"):format(now-origin, os.clock(), math.max(0, now-due)*1000)))
        end
    end
end
queue:wrap(function()
    local started = cq.monotime()
    for id = 1, db_count do
        local name = ("db-%03d"):format(id)
        local inst = fixture.open({path = dir .. "/" .. name .. ".sqlite", id = id, rows = rows, row_bytes = row_bytes})
        dbs[id] = inst
        sites["https://" .. name .. ".jig.invalid"] = inst.app
    end
    for id = 1, studio_count do
        local name = ("studio-%02d"):format(id)
        local host = name .. ".jig.invalid"
        local inst = studio_fixture.open({path = dir .. "/" .. name .. ".sqlite", host = host, id = id})
        studios[id], seeds[id], sites["https://" .. host] = inst, inst.seed, inst.app
    end
    write("sample-request.json", (data.message(1, bytes)))
    local deadline = cq.monotime() + seconds + 90
    transport.serve(nil, {
        host = "127.0.0.1", port = 0, https_sites = sites, max_body = 1024 * 1024,
        max_connections = 64, timeout = 5, shutdown_grace = 1,
        on_listen = function(port)
            local controller = assert(cq.running(), "missing transport controller")
            controller:wrap(sample_loop)
            write("ready.json", json.encode({port = port, studios = json.array(seeds)}))
            io.stdout:write(("listening on loopback port %d after %.2f s\n"):format(port, cq.monotime() - started))
            io.stdout:flush()
        end,
        should_stop = function()
            return stop_requested() or cq.monotime() >= deadline
        end,
    })
    assert(stop_requested(), "case shutdown deadline reached")
    for id, inst in ipairs(dbs) do
        checked_dbs[id] = inst:verify()
        inst:close()
    end
    for id, inst in ipairs(studios) do
        checked_studios[id] = {id = id, verified = inst.verify()}
        inst.close()
    end
    write("db-verification.json", json.encode({dbs = json.array(checked_dbs), studios = json.array(checked_studios)}))
end)
assert(queue:loop())
