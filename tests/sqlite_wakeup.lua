local cq = require "cqueues"
local wakeup = require "cqueues.notifier"
local native = require "web_native"
local sqlite = require "web.sqlite"

local expensive = [[WITH RECURSIVE n(i) AS (
    VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<800000
) SELECT sum(i) AS sum FROM n]]

local function run(fn)
    local loop = cq.new()
    loop:wrap(fn)
    assert(loop:loop())
    loop:close()
end

run(function()
    local channel <close> = wakeup.new()
    local producer = channel.producer
    assert(producer:signal())
    assert(producer:signal())
    assert(channel:wait(0.1))
    assert(channel:wait(0.1))
    local got, err = channel:wait(0.002)
    assert(not got and err == "timeout")

    local db = native.open(":memory:")
    local job = native.submit(db, "query", expensive)
    assert(native.arm_wakeup(job, producer))
    assert(channel:wait(2))
    local done, rows = native.poll(job)
    assert(done and rows[1].sum == 320000400000)
    assert(not native.arm_wakeup(job, producer), "completed job was armed again")

    -- A native producer can outlive the Lua end of the channel.
    job = native.submit(db, "query", expensive)
    assert(native.arm_wakeup(job, producer))
    channel:close()
    repeat
        done, rows = native.poll(job)
        if not done then cq.sleep(0.001) end
    until done
    assert(rows[1].sum == 320000400000)
    native.close(db)
end)

local db = sqlite.open(":memory:")
db:exec("CREATE TABLE records (value INTEGER NOT NULL UNIQUE)")
local abandoned = cq.new()
local entered = false
local thread = coroutine.create(function()
    db:transaction(function(tx)
        tx:exec("INSERT INTO records VALUES (1)")
        entered = true
        tx:query(expensive)
        error("transaction was expected to be cancelled")
    end)
end)
abandoned:attach(thread)
assert(abandoned:loop(0.012))
assert(entered and db.wakeup_channel and coroutine.status(thread) == "suspended")
abandoned:close()
if coroutine.status(thread) == "suspended" then assert(coroutine.close(thread)) end

run(function()
    assert(#db:query("SELECT * FROM records") == 0, "abandoned transaction was not rolled back")
    local value = db:transaction(function(tx)
        tx:exec("INSERT INTO records VALUES (2)")
        return 2
    end)
    assert(value == 2 and db:query("SELECT value FROM records")[1].value == 2)
    assert(not pcall(db.transaction, db, function(tx)
        tx:exec("INSERT INTO records VALUES (3)")
        error("rollback test")
    end))
    assert(#db:query("SELECT * FROM records") == 1)
end)
db:close()
print("Wakeups, native producer lifetime, transaction commit, rollback and cancellation recovery passed.")
