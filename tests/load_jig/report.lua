local json = require "web.json"

local root = ...
local lines = {
    "# WinLua.Web mixed-load results", "",
    "Each case ran on one loopback listener in one Web process.",
    "Studio counts include verified results completed during the timed HTTP load.",
    "Peak RSS is sampled every 100 ms. Latencies include loopback client I/O and response validation.", "",
    "| Case | DB apps | Studio apps | JSON KiB | Offered req/s | HTTP verified / scheduled | Missed | Errors | Studio jobs during load | Peak RSS MiB |",
    "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"
}
local detail = {
    "", "## Per-operation latency", "",
    "| Case | Operation | Verified | Errors | Missed | p50 ms | p95 ms | p99 ms |",
    "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |"
}
local failures, totals = {}, {http = 0, studio = 0, writes = 0, bytes = 0}

local function read(file)
    local f <close> = assert(io.open(file, "rb"))
    return assert(f:read("*a"))
end

local function analyze(name)
    local dir = root .. "/" .. name .. "/"
    local client_exit, server_exit = read(dir .. "exit-status.txt"):match("^(%d+) (%d+)")
    assert(client_exit == "0" and server_exit == "0", "a process returned an error. See the case logs")
    local result = json.decode(read(dir .. "result.json"))
    local verification = json.decode(read(dir .. "db-verification.json"))
    local failed = {}
    local function check(condition, message)
        if not condition then failed[#failed + 1] = message end
    end

    local peak_rss = 0
    for line in io.lines(dir .. "rss-kib.txt") do
        peak_rss = math.max(peak_rss, tonumber(line) or 0)
    end
    check(peak_rss > 0, "missing RSS samples")
    local function describe(label, metric)
        detail[#detail + 1] = ("| %s | %s | %d | %d | %d | %.2f | %.2f | %.2f |"):format(
            name, label, metric.completed, metric.errors, metric.missed,
            metric.p50_ms, metric.p95_ms, metric.p99_ms)
        check(metric.completed + metric.errors + metric.missed == metric.scheduled, "incomplete " .. label .. " accounting")
    end

    local completed, scheduled, errors, missed = 0, 0, 0, 0
    for _, op in ipairs({"json", "read", "write"}) do
        local metric = result.operations[op]
        describe(op, metric)
        completed, scheduled = completed + metric.completed, scheduled + metric.scheduled
        errors, missed = errors + metric.errors, missed + metric.missed
        if op ~= "read" then
            check(metric.sent_bytes == metric.completed * result.payload_bytes, "unexpected " .. op .. " request size")
        end
    end
    check(scheduled == result.rate * result.seconds, "unexpected offered request count")
    check(errors == 0 and missed == 0, "HTTP work failed or was missed")

    local kept_writes, kept_bytes = 0, 0
    check(#verification.dbs == result.apps, "missing database verification")
    for id, db in ipairs(verification.dbs) do
        check(db.integrity == "ok" and db.id == id and db.rows == result.rows, "invalid seeded database " .. id)
        check(db.writes == result.writes[id] and db.journal_bytes == result.write_bytes[id]
            and db.payload_bytes == result.write_payload_bytes[id], "database " .. id .. " disagrees with write receipts")
        kept_writes, kept_bytes = kept_writes + db.writes, kept_bytes + db.journal_bytes
    end
    check(kept_writes == result.operations.write.completed
        and kept_bytes == result.operations.write.sent_bytes, "persisted write totals do not match")

    local studio_count, overlap = #verification.studios, 0
    local during = result.studio_completed_in_window
    check(#during == studio_count, "Studio host count differs")
    for id, studio in ipairs(verification.studios) do
        local observed = during[id]
        check(studio.verified and studio.id == id, "Studio fixture verification failed on host " .. id)
        check(observed and observed.svm > 0 and observed.cnn > 0, "missing simultaneous SVM or CNN on host " .. id)
        if observed then overlap = overlap + observed.svm + observed.cnn end
    end
    if studio_count > 0 then
        describe("Studio SVM job", result.studio.svm)
        describe("Studio CNN job", result.studio.cnn)
    end
    for model, metric in pairs(result.studio) do
        check(metric.errors == 0 and metric.missed == 0, "Studio " .. model .. " work failed")
    end

    lines[#lines + 1] = ("| %s | %d | %d | %.0f | %d | %d / %d | %d | %d | %d | %.1f |"):format(
        name, result.apps, studio_count, result.payload_bytes / 1024, result.rate, completed, scheduled,
        missed, errors, overlap, peak_rss / 1024)
    totals.http, totals.studio = totals.http + completed, totals.studio + overlap
    totals.writes, totals.bytes = totals.writes + kept_writes, totals.bytes + kept_bytes
    return failed
end

for index = 2, select("#", ...) do
    local name = select(index, ...)
    local ok, failed = pcall(analyze, name)
    if not ok then failed = {tostring(failed)} end
    for _, message in ipairs(failed) do failures[#failures + 1] = name .. " — " .. message end
end
for _, line in ipairs(detail) do lines[#lines + 1] = line end
lines[#lines + 1] = ""
lines[#lines + 1] = ("Verified %d HTTP responses, %d concurrent Studio jobs, and %d persisted writes (%d request bytes)."):format(
    totals.http, totals.studio, totals.writes, totals.bytes)
lines[#lines + 1] = ""
lines[#lines + 1] = (#failures == 0) and "**Acceptance passed.**" or "**Acceptance failed.**"
for _, failure in ipairs(failures) do lines[#lines + 1] = "- " .. failure end
local file <close> = assert(io.open(root .. "/summary.md", "wb"))
assert(file:write(table.concat(lines, "\n"), "\n"))
print(table.concat(lines, "\n"))
assert(#failures == 0, "see " .. root .. "/summary.md")
