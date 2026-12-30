-- The native worker owns its SQLite connection. Lua only submits and polls jobs.
local native = require("web_native")
local have_cqueues, cqueues = pcall(require, "cqueues")
local M = { NULL = native.null }
local DB = {}
DB.__index = DB

local function pause()
    if have_cqueues and cqueues.running() then
        cqueues.sleep(0.001)
    else
        native.pause()
    end
end

local function wait_job(job)
    -- Most bound statements finish in microseconds. Give other ready requests
    -- a chance to run before scheduling a full millisecond timer. Cap this
    -- fast path so a password check or a busy database cannot cause a spin.
    local immediate = have_cqueues and cqueues.running() and 8 or 0
    while true do
        local values = table.pack(native.poll(job))
        if values[1] then
            if values.n == 3 and values[2] == nil then error(values[3], 3) end
            return table.unpack(values, 2, values.n)
        end
        if immediate > 0 then
            immediate = immediate - 1
            cqueues.sleep(0)
        else
            pause()
        end
    end
end

local function await(db, op, ...)
    return wait_job(native.submit(db.handle, op, ...))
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
    while db.owner and db.owner ~= thread do
        if db.available and cqueues.running() then db.available:wait(0.1) else pause() end
    end
    if not db.handle then error("database closed", 3) end
    if db.owner == thread then return false end
    db.owner = thread
    if db.broken then db.owner = nil; error("database transaction cleanup failed", 3) end
    if db.cleanup then
        local guard <close> = setmetatable({db = db, acquired = true}, guard_mt)
        local ok, err = pcall(wait_job, db.cleanup)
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
end

return M
