local json = require "web.json"
local dir = assert(...)
local function read(name)
    local f <close> = assert(io.open(dir .. "/" .. name, "rb"))
    return assert(f:read("*a"))
end
local result = json.decode(read("result.json"))
local db = json.decode(read("db-verification.json"))
local failures = {}
local function check(ok, message)
    if not ok then failures[#failures+1] = message end
end
local count, errors, misses = 0, 0, 0
for _, m in pairs(result.operations) do
    count, errors, misses = count+m.completed, errors+m.errors, misses+m.missed
end
check(count+errors+misses == result.rate*result.seconds, "ordinary accounting mismatch")
check(errors == 0 and misses == 0, "ordinary errors or missed slots")
check(#db.dbs == result.apps and #db.studios == 2, "missing database verification")
local writes, bytes = 0, 0
for id, v in ipairs(db.dbs) do
    check(v.id == id and v.integrity == "ok" and v.rows == result.rows
        and v.writes == result.writes[id] and v.journal_bytes == result.write_bytes[id]
        and v.payload_bytes == result.write_payload_bytes[id], "database verification failed " .. id)
    writes, bytes = writes+v.writes, bytes+v.journal_bytes
end
check(writes == result.operations.write.completed and bytes == result.operations.write.sent_bytes,
    "write receipts disagree")
for id, v in ipairs(db.studios) do
    local observed = result.studio_completed_in_window[id]
    check(v.id == id and v.verified and observed and observed.svm > 0 and observed.cnn > 0,
        "Studio verification failed " .. id)
end
for _, m in pairs(result.studio) do check(m.errors == 0, "Studio job failure") end
local integrity_failed = #failures > 0 and (
    #db.dbs ~= result.apps or #db.studios ~= 2 or writes ~= result.operations.write.completed
    or bytes ~= result.operations.write.sent_bytes)
for id, v in ipairs(db.dbs) do
    if v.id ~= id or v.integrity ~= "ok" or v.rows ~= result.rows or v.writes ~= result.writes[id]
        or v.journal_bytes ~= result.write_bytes[id] or v.payload_bytes ~= result.write_payload_bytes[id] then
        integrity_failed = true
    end
end
for _, v in ipairs(db.studios) do if not v.verified then integrity_failed = true end end
local samples = {}
for i=1,#result.windows do samples[i] = {} end
for line in io.lines(dir .. "/server-samples.csv") do
    local t, cpu, lag = line:match("^([%d.]+),([%d.]+),([%d.]+)$")
    if t then
        local index = math.floor(tonumber(t)/60)+1
        local w = samples[index]
        if w then
            w.first = w.first or tonumber(cpu)
            w.last = tonumber(cpu)
            w.start = w.start or tonumber(t)
            w.finish = tonumber(t)
            w.lag = w.lag or {}
            w.lag[#w.lag+1] = tonumber(lag)
        end
    end
end
local lines = {"# Local ceiling case", "",
    "| Window | Ordinary HTTP/s | Offered / verified | Errors | Missed | p95 / p99 ms | Schedule p99 / max ms | Studio HTTP/s | Studio jobs/s | Server CPU % | Loop lag p99 / max ms |",
    "| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"}
check(result.drain_seconds <= .250, "final drain exceeded 250 ms")
for i, w in ipairs(result.windows) do
    local s = samples[i]
    check(s.lag and #s.lag >= 2, "missing server samples " .. i)
    local cpu, p99, max = 0, 0, 0
    if s.lag and #s.lag >= 2 then
        table.sort(s.lag)
        cpu = (s.last-s.first)/(s.finish-s.start)*100
        p99, max = s.lag[math.ceil(#s.lag*.99)], s.lag[#s.lag]
    end
    check(w.offered == result.rate*w.seconds and w.verified_slots == w.offered
        and w.errors == 0 and w.expired == 0 and w.concurrency_missed == 0,
        "incomplete window " .. i)
    check(w.scheduling_max_ms <= 50, "scheduling lag exceeded 50 ms in window " .. i)
    check(w.studio_http_errors == 0 and w.studio_http_completed > 0 and w.studio_jobs > 0,
        "Studio HTTP or job failure in window " .. i)
    check(w.completed >= w.offered - result.max_inflight,
        "completion backlog exceeds in-flight bound in window " .. i)
    lines[#lines+1] = ("| %d | %.2f | %d / %d | %d | %d | %.2f / %.2f | %.2f / %.2f | %.2f | %.2f | %.1f | %.2f / %.2f |"):format(
        i,w.completed/w.seconds,w.offered,w.verified_slots,w.errors,w.expired+w.concurrency_missed,
        w.p95_ms,w.p99_ms,w.scheduling_p99_ms,w.scheduling_max_ms,
        w.studio_http_completed/w.seconds,w.studio_jobs/w.seconds,cpu,p99,max)
end
lines[#lines+1] = ""
lines[#lines+1] = ("Final drain %.3f ms, ordinary completions %d, Studio HTTP completions %d."):format(
    result.drain_seconds*1000, result.ordinary_drained, result.studio_http_drained)
lines[#lines+1] = ""
lines[#lines+1] = #failures == 0 and "**Clean.**" or "**Failed qualification.**"
for _, f in ipairs(failures) do lines[#lines+1] = "- " .. f end
local out <close> = assert(io.open(dir .. "/ceiling.md", "wb"))
assert(out:write(table.concat(lines, "\n"), "\n"))
assert(out:flush())
if integrity_failed then os.exit(4) end
if #failures > 0 then os.exit(3) end
