-- The native worker owns its SQLite connection. Lua only submits and polls jobs.
local native = require("web_native")
local have_cqueues, cqueues = pcall(require, "cqueues")
local M = { NULL = native.null }
local DB = {}
DB.__index = DB
local mode = os.getenv("WEB_SQLITE_WAKEUP") or "auto"
assert(mode == "auto" or mode == "timer" or mode == "wake", "invalid SQLite wakeup mode")
local wakeup
if mode ~= "timer" and have_cqueues and type(native.arm_wakeup) == "function" then
    local ok, notifier = pcall(require, "cqueues.notifier")
    if ok then wakeup = notifier end
end
assert(mode ~= "wake" or wakeup, "SQLite wake mode requires the native cqueues notifier")

local function pause()
    if have_cqueues and cqueues.running() then
        cqueues.sleep(0.001)
    else
        native.pause()
    end
end

local function wait_job(job, trace, statement, db)
    -- Most bound statements finish in microseconds. Give other ready requests
    -- a chance to run before scheduling a full millisecond timer. Cap this
    -- fast path so a password check or a busy database cannot cause a spin.
    local immediate = have_cqueues and cqueues.running() and 8 or 0
    local timer_sleeps, cooperative_yields = 0, 0
    local wake_waits, wake_timeouts, wake_errors = 0, 0, 0
    local use_wakeup = wakeup and db and cqueues.running()
    local armed = false
    while true do
        local values = table.pack(native.poll(job))
        if values[1] then
            if trace then
                local timing = assert(native.sql_timing(job))
                timing.statement = statement
                timing.timer_sleeps = timer_sleeps
                timing.cooperative_yields = cooperative_yields
                timing.wake_waits = wake_waits
                timing.wake_timeouts = wake_timeouts
                timing.wake_errors = wake_errors
                trace.jobs[#trace.jobs + 1] = timing
            end
            if values.n == 3 and values[2] == nil then error(values[3], 3) end
            return table.unpack(values, 2, values.n)
        end
        if immediate > 0 then
            immediate = immediate - 1
            cooperative_yields = cooperative_yields + 1
            cqueues.sleep(0)
        elseif use_wakeup and not db.wakeup_failed then
            if not db.wakeup_channel then
                local ok, channel = pcall(wakeup.new)
                if ok then
                    db.wakeup_channel = channel
                else
                    db.wakeup_failed = true
                    wake_errors = wake_errors + 1
                end
            end
            if db.wakeup_channel then
                armed = armed or native.arm_wakeup(job, db.wakeup_channel.producer)
                if armed then
                    wake_waits = wake_waits + 1
                    -- A backstop also covers a failed producer signal.
                    local ready, reason = db.wakeup_channel:wait(0.05)
                    if not ready and reason == "timeout" then
                        wake_timeouts = wake_timeouts + 1
                    elseif not ready then
                        wake_errors = wake_errors + 1
                        db.wakeup_failed = true
                    end
                end
            end
        else
            timer_sleeps = timer_sleeps + 1
            pause()
        end
    end
end

local function await(db, op, ...)
    local trace = db.traces and db.traces[coroutine.running()]
    if trace then
        local sql, parameters = ...
        assert(op == "query" or op == "exec", "only SQL operations can be timed")
        return wait_job(native.submit(db.handle, op, sql, parameters, true), trace, sql:match("^%s*(%a+)"), db)
    end
    return wait_job(native.submit(db.handle, op, ...), nil, nil, db)
end

local trace_guard = {}
function trace_guard:__close()
    self.trace.wall_ms = (cqueues.monotime() - self.start) * 1000
    self.db.traces[self.thread] = nil
end

function DB:time_sql(trace)
    local thread = coroutine.running()
    self.traces = self.traces or {}
    assert(not self.traces[thread], "SQL trace already active")
    trace.jobs, trace.connection_wait_ms, trace.connection_waits = {}, 0, 0
    self.traces[thread] = trace
    return setmetatable({db=self, thread=thread, trace=trace, start=cqueues.monotime()}, trace_guard)
end

local guard_mt = {}
function guard_mt:__close()
    local db = self.db
    if self.transaction then
        -- A closed coroutine cannot yield. Queue rollback after any outstanding
        -- operation and let the next owner wait for its result.
        local ok, job = pcall(native.submit, db.handle, "exec", "ROLLBACK")
        if ok then db.cleanup = job else db.broken = true end
    end
    if self.acquired then
        db.owner = nil
        if db.available then db.available:signal(1) end
    end
end

local function acquire(db)
    local thread = coroutine.running()
    local trace = db.traces and db.traces[thread]
    local since = trace and db.owner and db.owner ~= thread and cqueues.monotime()
    while db.owner and db.owner ~= thread do
        if db.available and cqueues.running() then db.available:wait(0.1) else pause() end
    end
    if since then
        trace.connection_wait_ms = trace.connection_wait_ms + (cqueues.monotime() - since) * 1000
        trace.connection_waits = trace.connection_waits + 1
    end
    if not db.handle then error("database closed", 3) end
    if db.owner == thread then return false end
    db.owner = thread
    if db.broken then db.owner = nil; error("database transaction cleanup failed", 3) end
    if db.cleanup then
        local guard <close> = setmetatable({db = db, acquired = true}, guard_mt)
        local ok, err = pcall(wait_job, db.cleanup, nil, nil, db)
        db.cleanup = nil
        if not ok then
            db.broken = true
            error("database transaction cleanup failed: " .. tostring(err), 3)
        end
        guard.acquired = false
    end
    return true
end

local function guarded(db, fn, ...)
    local guard <close> = setmetatable({db = db, acquired = acquire(db)}, guard_mt)
    local result = table.pack(pcall(fn, db, ...))
    if not result[1] then error(result[2], 3) end
    return table.unpack(result, 2, result.n)
end

local function operation(db, op, ...)
    return await(db, op, ...)
end

function M.open(path)
    local available = have_cqueues and require("cqueues.condition").new()
    return setmetatable({ handle = native.open(path), available = available }, DB)
end

function DB:query(sql, params)
    return guarded(self, operation, "query", sql, params)
end

function DB:exec(sql, params)
    return guarded(self, operation, "exec", sql, params)
end

function DB:hash(password)
    return guarded(self, operation, "hash", password)
end

function DB:verify(hash, password)
    return guarded(self, operation, "verify", hash, password)
end

function DB:random(nbytes)
    return guarded(self, operation, "random", nbytes)
end

-- A transaction owns the connection until the callback returns, including
-- across cqueues yields. Other coroutines wait without blocking the event loop.
function DB:transaction(fn)
    if type(fn) ~= "function" then error("transaction requires a function", 2) end
    if self.owner == coroutine.running() then error("nested transaction not supported", 2) end
    local guard <close> = setmetatable({db = self, acquired = acquire(self), transaction = true}, guard_mt)
    local begun, begin_err = pcall(await, self, "exec", "BEGIN IMMEDIATE")
    if not begun then guard.transaction = false; error(begin_err, 2) end
    local body = table.pack(pcall(fn, self))
    if not body[1] then
        local rolled, err = pcall(await, self, "exec", "ROLLBACK")
        guard.transaction = false
        if not rolled then self.broken = true; error("transaction failed; rollback failed: " .. tostring(err), 0) end
        error(body[2], 0)
    end
    local committed, err = pcall(await, self, "exec", "COMMIT")
    if not committed then
        local rolled, rollback_err = pcall(await, self, "exec", "ROLLBACK")
        guard.transaction = false
        if not rolled then self.broken = true; error("commit failed; rollback failed: " .. tostring(rollback_err), 0) end
        error(err, 0)
    end
    guard.transaction = false
    return table.unpack(body, 2, body.n)
end

function DB:close()
    if not self.handle then return end
    if self.owner == coroutine.running() then error("cannot close during a transaction", 2) end
    local thread = coroutine.running()
    while self.owner and self.owner ~= thread do pause() end
    self.owner = thread
    local guard <close> = setmetatable({db = self, acquired = true}, guard_mt)
    native.close(self.handle)
    self.handle = nil
    if self.wakeup_channel then self.wakeup_channel:close() end
end

return M
