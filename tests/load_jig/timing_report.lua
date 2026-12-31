local json = require "web.json"
local root = assert(arg[1], "results directory required")
local names = {}
for index = 2, #arg do names[#names + 1] = arg[index] end
assert(#names > 0, "at least one case directory required")

local function read(path)
    local file <close> = assert(io.open(path, "rb"))
    return json.decode(assert(file:read("a")))
end

local function request_key(app, route, id)
    return ("%d/%s/%d"):format(app, route, id)
end

local function distribution(rows, key)
    local values = {}
    for _, row in ipairs(rows) do values[#values + 1] = assert(row[key], key) end
    assert(#values > 0, key)
    table.sort(values)
    return values[math.ceil(#values * 0.50)], values[math.ceil(#values * 0.95)],
        values[math.ceil(#values * 0.99)], values[#values]
end

local function match_timings(dir)
    local client = read(dir .. "/result.json")
    local state = read(dir .. "/db-verification.json")
    local pending, timings = {}, {read={}, write={}}
    local jobs = {SELECT={}, BEGIN={}, INSERT={}, UPDATE={}, COMMIT={}}
    local mode
    for _, entry in ipairs(client.request_timings) do
        local key = request_key(entry.app, entry.route, entry.request)
        assert(not pending[key], key)
        pending[key] = entry.http_ms
    end
    for _, db in ipairs(state.dbs) do
        assert(db.integrity == "ok" and db.journal_mode == "wal")
        mode = mode or db.synchronous
        assert(db.synchronous == mode, "different synchronous settings")
        for _, trace in ipairs(db.timings) do
            local key = request_key(db.id, trace.route, trace.request)
            local sums = {app=db.id, request=trace.request, http_ms=assert(pending[key], key),
                wall_ms=trace.wall_ms, decode_ms=trace.decode_ms, connection_wait_ms=trace.connection_wait_ms,
                connection_waits=trace.connection_waits, submission_ms=0, worker_queue_ms=0,
                other_worker_execution_ms=0, commit_worker_ms=0, commit_step_ms=0, lua_resume_ms=0,
                timer_sleeps=0, commit_resume_ms=0}
            pending[key] = nil
            assert(#trace.jobs == (trace.route == "write" and 4 or 2), key)
            for index, job in ipairs(trace.jobs) do
                local expected = trace.route == "read" and "SELECT" or ({"BEGIN", "INSERT", "UPDATE", "COMMIT"})[index]
                assert(job.statement == expected, key)
                local statements = jobs[expected]
                statements[#statements + 1] = job
                sums.submission_ms = sums.submission_ms + job.submission_ms
                sums.worker_queue_ms = sums.worker_queue_ms + job.worker_queue_ms
                sums.lua_resume_ms = sums.lua_resume_ms + job.lua_resume_ms
                sums.timer_sleeps = sums.timer_sleeps + job.timer_sleeps
                if job.statement == "COMMIT" then
                    sums.commit_worker_ms = job.worker_execution_ms
                    sums.commit_step_ms = assert(job.sqlite_commit_step_ms, key)
                    sums.commit_resume_ms = job.lua_resume_ms
                    assert(sums.commit_step_ms <= sums.commit_worker_ms, key)
                else
                    sums.other_worker_execution_ms = sums.other_worker_execution_ms + job.worker_execution_ms
                end
            end
            local explained = sums.connection_wait_ms + sums.submission_ms + sums.worker_queue_ms
                + sums.other_worker_execution_ms + sums.commit_worker_ms + sums.lua_resume_ms
            assert(sums.wall_ms + 0.01 >= explained, key)
            timings[trace.route][#timings[trace.route] + 1] = sums
        end
    end
    assert(not next(pending), "missing server timing")
    for _, route in ipairs({"read", "write"}) do
        local op = client.operations[route]
        assert(#timings[route] == op.completed and op.missed == 0 and op.errors == 0)
    end
    assert(client.operations.json.missed == 0 and client.operations.json.errors == 0)
    assert(#state.dbs == client.apps and #state.studios == #client.studio_completed_in_window)
    return client, timings, jobs, mode
end

local lines = {
    "# WinLua.Web disk-backed SQLite timings", "",
    "Each case runs one Web process on loopback. Only SQLite operations in the load jig's database apps are timed.",
    "The Studio apps run the ordinary SVM and CNN fixture workloads. SQLite uses the jig's existing WAL and synchronous settings.",
    "",
    "Connection queue is the time waiting for the connection owner. The native worker queue starts when a job is enqueued.",
    "Native execution covers the worker's SQL operation, including preparation and binding. COMMIT step is the SQLite call inside COMMIT execution.",
    "Lua resume is measured from worker completion until Lua's first successful poll, before result conversion into Lua.",
    "Submission covers native argument copies and enqueue setup. Per-request rows sum the individual stages before taking percentiles.",
    ""
}
local function line(value)
    lines[#lines + 1] = value
end

local function print_distribution(label, rows, key)
    line(("| %s | %.3f | %.3f | %.3f | %.3f |"):format(label, distribution(rows, key)))
end

local function stage_table(title, rows, write)
    line("### " .. title)
    line("")
    line("| Per-request time in ms | p50 | p95 | p99 | Max |")
    line("| --- | ---: | ---: | ---: | ---: |")
    print_distribution("HTTP round trip", rows, "http_ms")
    print_distribution("Server handler after validation", rows, "wall_ms")
    if write then print_distribution("JSON body decoding and validation", rows, "decode_ms") end
    print_distribution("Connection queue", rows, "connection_wait_ms")
    print_distribution("Native submission", rows, "submission_ms")
    print_distribution("Native worker queue", rows, "worker_queue_ms")
    print_distribution(write and "Native execution excluding COMMIT" or "Native execution", rows, "other_worker_execution_ms")
    if write then
        print_distribution("Native COMMIT execution", rows, "commit_worker_ms")
        print_distribution("SQLite COMMIT step within native COMMIT", rows, "commit_step_ms")
    end
    print_distribution("Lua resume, summed across SQL jobs", rows, "lua_resume_ms")
    line("")
end

for _, name in ipairs(names) do
    local client, timings, jobs, synchronous = match_timings(root .. "/" .. name .. "/custom")
    local studio = 0
    for _, completed in ipairs(client.studio_completed_in_window) do studio = studio + completed.svm + completed.cnn end
    line(("## %s at %d req/s"):format(name:match("^%a+") or name, client.rate))
    line("")
    line(("%d-second run, %d DB apps, %d Studio apps, %.0f KiB JSON, %d reads, %d writes, %d verified Studio jobs. SQLite synchronous setting %d."):format(
        client.seconds, client.apps, #client.studio_completed_in_window, client.payload_bytes / 1024,
        #timings.read, #timings.write, studio, synchronous))
    line("")
    stage_table("Writes", timings.write, true)
    stage_table("Reads", timings.read, false)
    line("### Worker timing by SQL statement")
    line("")
    line("| SQL | Jobs | Jobs using 1 ms fallback | Jobs waiting on notifier | Notifier timeouts or errors | Submission p95 ms | Worker queue p95 ms | Execution p95 ms | Lua resume p95 ms | Lua resume p99 ms |")
    line("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    local total_wakes = 0
    for _, name_sql in ipairs({"SELECT", "BEGIN", "INSERT", "UPDATE", "COMMIT"}) do
        local rows = jobs[name_sql]
        local timers, wakes, backstops = 0, 0, 0
        for _, row in ipairs(rows) do
            if row.timer_sleeps > 0 then timers = timers + 1 end
            if row.wake_waits > 0 then wakes = wakes + 1 end
            backstops = backstops + row.wake_timeouts + row.wake_errors
        end
        total_wakes = total_wakes + wakes
        local _, submission = distribution(rows, "submission_ms")
        local _, queue = distribution(rows, "worker_queue_ms")
        local _, execution = distribution(rows, "worker_execution_ms")
        local _, resume, resume_p99 = distribution(rows, "lua_resume_ms")
        line(("| %s | %d | %d (%.1f%%) | %d | %d | %.3f | %.3f | %.3f | %.3f | %.3f |"):format(
            name_sql, #rows, timers, 100 * timers / #rows, wakes, backstops, submission, queue, execution, resume, resume_p99))
        if name:match("^wake") then assert(timers == 0 and backstops == 0, "unexpected notifier fallback") end
    end
    if name:match("^wake") then assert(total_wakes > 0, "notifier was not exercised") end
    if name:match("^timer") then assert(total_wakes == 0, "notifier active in timer control") end
    line("")
    table.sort(timings.write, function(a, b) return a.http_ms > b.http_ms end)
    line("### Slowest HTTP writes")
    line("")
    line("| App / request | HTTP ms | Decode ms | Handler ms | Connection queue ms | Worker queue ms | Non-COMMIT execution ms | COMMIT execution ms | COMMIT step ms | Total Lua resume ms | COMMIT resume ms |")
    line("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for index = 1, math.min(5, #timings.write) do
        local row = timings.write[index]
        line(("| %d / %d | %.3f | %.3f | %.3f | %.3f | %.3f | %.3f | %.3f | %.3f | %.3f | %.3f |"):format(
            row.app, row.request, row.http_ms, row.decode_ms, row.wall_ms, row.connection_wait_ms,
            row.worker_queue_ms, row.other_worker_execution_ms, row.commit_worker_ms, row.commit_step_ms,
            row.lua_resume_ms, row.commit_resume_ms))
    end
    line("")
    line(("[Load jig acceptance and HTTP percentiles](%s/summary.md)"):format(name))
    line("")
end
print(table.concat(lines, "\n"))
