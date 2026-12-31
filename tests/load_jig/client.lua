-- Run with bootstrap.lua DIR APPS STUDIO_COUNT RATE SECONDS PAYLOAD_BYTES ROWS ROW_BYTES.
local cq = require("cqueues")
local socket = require("cqueues.socket")
local facade = require("web.http1_socket")
local h1 = require("http.h1_connection")
local headers = require("http.headers")
local json = require("web.json")
local data = require("tests.load_jig.data")
local dir, apps, studios, rate, seconds, bytes, rows, row_bytes = ...
local function integer(v, lo, hi)
    local n = tonumber(v)
    assert(math.type(n) == "integer" and n >= lo and n <= hi, "invalid numeric argument")
    return n
end

apps, studios = integer(apps, 1, 128), integer(studios, 0, 128)
rate, seconds = integer(rate, 1, 10000), integer(seconds, 1, 3600)
bytes, rows, row_bytes = integer(bytes, 4096, 524288), integer(rows, 1, 100000), integer(row_bytes, 16, 65536)
local function read(path)
    local f <close> = assert(io.open(path, "rb"))
    return assert(f:read("*a"))
end
local ready = json.decode(read(dir .. "/ready.json"))
local port = integer(ready.port, 1, 65535)
assert(type(ready.studios) == "table" and #ready.studios >= studios, "missing Studio descriptors")

-- Each request owns a loopback connection and carries the exact fixture authority.
local function request(host, method, path, body, extra, limit)
    assert(host:match("^[a-z0-9%-%.]+%.jig%.invalid$"), "invalid fixture authority")
    local deadline = cq.monotime() + 5
    local function left()
        local n = deadline - cq.monotime()
        assert(n > 0, "timeout")
        return n
    end
    local raw = assert(socket.connect({host="127.0.0.1", port=port}))
    local guard <close> = setmetatable({}, {__close=function() raw:close() end})
    assert(raw:connect(left()))
    assert(raw:setnodelay(true))
    local reader = facade.wrap(raw, {role="client"})
    local connection = h1.new(reader, "client", 1.1)
    local stream = assert(connection:new_stream())
    stream.use_zlib = false
    local h = headers.new()
    h:append(":method", method)
    h:append(":scheme", "http")
    h:append(":authority", host)
    h:append(":path", path)
    h:append("connection", "close")
    if body then
        if not (extra and extra["content-type"]) then h:append("content-type", "application/json") end
        h:append("content-length", tostring(#body))
    end
    for k,v in pairs(extra or {}) do h:append(k,v) end
    assert(stream:write_headers(h, not body, left()))
    if body then assert(stream:write_chunk(body, true, left())) end
    local response = assert(stream:get_headers(left()))
    local status = assert(tonumber(response:get(":status")))
    local length = response:get("content-length")
    if length then assert(tonumber(length) and tonumber(length) <= limit, "response too large") end
    local chunks, total = {}, 0
    while true do
        reader:set_body_limit(limit - total)
        local chunk, err = stream:get_next_chunk(left())
        assert(not err, "response read failed")
        if not chunk then break end
        total = total + #chunk
        assert(total <= limit, "response too large")
        chunks[#chunks+1] = chunk
    end
    return status, table.concat(chunks)
end
local function authority(n) return ("db-%03d.jig.invalid"):format(n) end
local ops = {"json", "read", "read", "write"}
local stats = {}
local function metric()
    return {scheduled=0, completed=0, missed=0, errors=0, statuses={}, latency={}, sent_bytes=0, received_bytes=0}
end
for _, op in ipairs({"json","read","write"}) do stats[op] = metric() end
local writes, sequences, write_bytes, payload_bytes = {}, {}, {}, {}
for i=1,apps do writes[i]=0; sequences[i]={}; write_bytes[i]=0; payload_bytes[i]=0 end
local function equal(a,b)
    if type(a) ~= type(b) then return false end
    if type(a) ~= "table" then return a == b end
    for k,v in pairs(a) do if not equal(v,b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end
local function verify(op, app, id, response, body, payload, items)
    if op == "json" then
        -- The generated payload uses only unescaped ASCII letters and digits.
        -- Check the exact bytes before decoding the smaller response structure.
        local field = '"payload":"' .. payload .. '"'
        local first, last = response:find(field, 1, true)
        assert(first, "invalid echoed payload")
        response = response:sub(1, first - 1) .. '"payload":""' .. response:sub(last + 1)
    end
    local reply = json.decode(response)
    assert(reply.app == app, "wrong application")
    if op == "write" then
        assert(reply.id == id and reply.bytes == #payload and reply.raw_bytes == #body
            and math.type(reply.seq) == "integer" and reply.seq > 0
            and not sequences[app][reply.seq], "invalid write receipt")
        sequences[app][reply.seq] = true
    elseif op == "json" then
        assert(reply.id == id and reply.payload == "" and equal(reply.items, items),
            "invalid JSON echo")
    else
        local bucket = (id-1)%4+1
        local count = rows >= bucket and (rows-bucket)//16+1 or 0
        assert(reply.bucket == bucket and type(reply.aggregate) == "table"
            and reply.aggregate.count == count and reply.aggregate.bytes == count * row_bytes,
            "invalid read aggregate")
        assert(type(reply.rows) == "table" and #reply.rows == math.min(count,16), "invalid row count")
        for index, row in ipairs(reply.rows) do
            local expected_id = bucket + (index-1)*16
            local prefix = ("%08d:"):format(expected_id)
            assert(type(row) == "table" and row.id == expected_id and row.bucket == bucket
                and row.payload == prefix .. ("x"):rep(row_bytes-#prefix), "invalid row")
        end
    end
end

local timing_enabled = os.getenv("WEB_SQLITE_TIMING") == "1"
local function perform(op, app, id, timed)
    local body, payload, items
    if op ~= "read" then body, payload, items = data.message(id, bytes) end
    local path = op == "read" and ("/db/read?bucket=" .. ((id-1)%4+1))
        or (op == "json" and "/json" or "/db/write")
    if timing_enabled and timed and op == "read" then path = path .. "&sample=" .. id end
    local status, response = request(authority(app), body and "POST" or "GET", path, body, nil,
        math.max(bytes + 1024, (row_bytes + 256) * 16 + 1024))
    local valid, failure
    if status == 200 then
        valid, failure = pcall(verify, op, app, id, response, body, payload, items)
    else
        failure = "HTTP " .. status
    end
    return status, valid, body and #body or 0, #response, payload and #payload or 0, failure
end

local function finish_metric(m)
    table.sort(m.latency)
    local function percentile(p)
        if #m.latency == 0 then return 0 end
        return m.latency[math.max(1, math.ceil(#m.latency*p))] * 1000
    end
    m.p50_ms, m.p95_ms, m.p99_ms = percentile(.50), percentile(.95), percentile(.99)
    m.latency = nil
end
local request_timings = {}
local function measured(op, app, id)
    local m = stats[op]
    local started = cq.monotime()
    local ok, status, valid, sent, received, payload_size, failure = pcall(perform, op, app, id, true)
    local elapsed = cq.monotime() - started
    if ok then
        local code = tostring(status)
        m.statuses[code] = (m.statuses[code] or 0) + 1
        m.sent_bytes = m.sent_bytes + sent
        m.received_bytes = m.received_bytes + received
    end
    if ok and status == 200 and valid then
        m.completed = m.completed + 1
        m.latency[#m.latency+1] = elapsed
        if timing_enabled and op ~= "json" then
            request_timings[#request_timings+1] = {route=op, app=app, request=id, http_ms=elapsed*1000}
        end
        if op == "write" then
            writes[app] = writes[app] + 1
            write_bytes[app] = write_bytes[app] + sent
            payload_bytes[app] = payload_bytes[app] + payload_size
        end
    else
        m.errors = m.errors + 1
        m.first_error = m.first_error or tostring(ok and failure or status)
    end
end
local result
local loop = cq.new()
loop:wrap(function()
    for app=1,apps do
        local status, valid, _, _, _, failure = perform("read", app, 1)
        assert(status == 200 and valid, "application warmup failed: " .. tostring(failure))
    end
    local studio_stats = {svm=metric(), cnn=metric(), unknown=metric()}
    local studio_active, studio_sequence, studio_completed = 0, {}, {}
    local started
    for i=1,studios do studio_completed[i] = {svm=0, cnn=0} end
    local workload = studios > 0 and require("tests.load_jig.studio_workload") or nil
    local function studio_run(i, warm)
        studio_sequence[i] = (studio_sequence[i] or 0) + 1
        local began = cq.monotime()
        local ok, value = pcall(workload.run, request, ready.studios[i], studio_sequence[i])
        if warm then
            assert(ok and value.verified, "Studio warmup failed: " .. tostring(value))
            return
        end
        local model = ok and value.model or "unknown"
        local m = studio_stats[model] or studio_stats.unknown
        m.scheduled = m.scheduled + 1
        if ok and value.verified then
            m.completed = m.completed + 1
            m.latency[#m.latency+1] = cq.monotime() - began
            if cq.monotime() < started + seconds then
                studio_completed[i][model] = studio_completed[i][model] + 1
            end
        else
            m.errors = m.errors + 1
            m.first_error = m.first_error or tostring(value)
            cq.sleep(.01)
        end
    end
    for i=1,studios do studio_run(i, true); studio_run(i, true) end
    started = cq.monotime()
    local total, active = rate * seconds, 0
    local deadline = started + seconds
    for i=1,studios do
        loop:wrap(function()
            studio_active = studio_active + 1
            while cq.monotime() < deadline do studio_run(i, false) end
            studio_active = studio_active - 1
        end)
    end
    local slot = 0
    while slot < total do
        local now = cq.monotime()
        local due = started + slot / rate
        if now < due then cq.sleep(due-now) end
        now = cq.monotime()
        -- Expired slots are missed, never replayed as a catch-up burst.
        local current = math.min(total, math.max(slot, math.floor((now-started)*rate)))
        while slot < current do
            local m = stats[ops[slot%4+1]]
            m.scheduled, m.missed = m.scheduled+1, m.missed+1
            slot = slot+1
        end
        if slot < total then
            local id = slot+1
            local op = ops[slot%4+1]
            local app = ((slot//4)%apps + slot%4)%apps+1
            local m = stats[op]
            m.scheduled = m.scheduled+1
            if active >= 48 - studios then
                m.missed = m.missed+1
            else
                active = active+1
                loop:wrap(function()
                    measured(op, app, id)
                    active = active-1
                end)
            end
            slot = slot+1
        end
    end
    local remaining = deadline - cq.monotime()
    if remaining > 0 then cq.sleep(remaining) end
    local scheduled_elapsed = cq.monotime()-started
    while active > 0 or studio_active > 0 do cq.sleep(.001) end
    local elapsed = cq.monotime()-started
    for _, m in pairs(stats) do finish_metric(m) end
    for _, m in pairs(studio_stats) do finish_metric(m) end
    result = {elapsed_seconds=elapsed, scheduling_seconds=scheduled_elapsed,
        rate=rate, seconds=seconds, payload_bytes=bytes, apps=apps, rows=rows,
        row_bytes=row_bytes, operations=stats, writes=writes, write_bytes=write_bytes,
        write_payload_bytes=payload_bytes, studio=studio_stats, studio_completed_in_window=studio_completed,
        request_timings=timing_enabled and json.array(request_timings) or nil}
end)
local ok, failure = loop:loop()
loop:close()
assert(ok, tostring(failure))
assert(result, "benchmark did not finish")
local f <close> = assert(io.open(dir .. "/result.json", "wb"))
assert(f:write(json.encode(result), "\n"))
for _, op in ipairs({"json","read","write"}) do
    local m = stats[op]
    print(("%s completed=%d missed=%d errors=%d p95=%.2fms"):format(op,m.completed,m.missed,m.errors,m.p95_ms))
end
