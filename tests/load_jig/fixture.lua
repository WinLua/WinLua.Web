local web = require "web"
local json = require "web.json"
local sqlite = require "web.sqlite"
local cq = require "cqueues"
local timing_enabled = os.getenv("WEB_SQLITE_TIMING") == "1"
local M = {}
local Fixture = {}
Fixture.__index = Fixture

local function integer(n, lo, hi)
    return math.type(n) == "integer" and n >= lo and n <= hi
end

local function input(ctx)
    local body = ctx.request.body
    if type(body) ~= "string" or #body > 1024 * 1024 then
        return nil, ctx:json({error="invalid body"}, 413)
    end
    local ok, value = pcall(json.decode, body)
    if not ok or type(value) ~= "table" or not integer(value.id, 1, 2147483647)
        or type(value.payload) ~= "string" or #value.payload > 512 * 1024
        or (value.items ~= nil and (not json.is_array(value.items) or #value.items > 4096)) then
        return nil, ctx:json({error="invalid request"}, 400)
    end
    return value
end

function M.open(options)
    assert(type(options.path) == "string" and options.path ~= "" and options.path ~= ":memory:")
    assert(integer(options.id, 1, 2147483647))
    assert(integer(options.rows, 1, 100000))
    local bytes = options.row_bytes or 1024
    assert(integer(bytes, 16, 65536))
    local db = sqlite.open(options.path)
    local ok, err = pcall(function()
        db:exec("PRAGMA journal_mode=WAL")
        db:transaction(function(tx)
            -- CREATE without IF NOT EXISTS prevents overwriting an existing fixture.
            tx:exec("CREATE TABLE seed (id INTEGER PRIMARY KEY, bucket INTEGER NOT NULL, payload TEXT NOT NULL)")
            tx:exec("CREATE INDEX seed_bucket_id ON seed(bucket,id)")
            tx:exec("CREATE TABLE journal (seq INTEGER PRIMARY KEY, request_id INTEGER NOT NULL, payload TEXT NOT NULL, raw_json TEXT NOT NULL)")
            tx:exec("CREATE TABLE counters (singleton INTEGER PRIMARY KEY CHECK(singleton=1), writes INTEGER NOT NULL)")
            tx:exec("INSERT INTO counters VALUES (1,0)")
            tx:exec([[WITH RECURSIVE n(i) AS (
                VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<?
            ) INSERT INTO seed(id,bucket,payload)
            SELECT i,(i-1)%16+1,substr(printf('%08d:',i) ||
                replace(hex(zeroblob(?)), '0', 'x'),1,?) FROM n]],
                {options.rows, bytes, bytes})
        end)
    end)
    if not ok then db:close(); error(err, 0) end
    local self = setmetatable({db=db, id=options.id, rows=options.rows, timings={}}, Fixture)
    local app = web.new()
    self.app = app
    app:post("/json", function(ctx)
        local value, failure = input(ctx)
        if not value then return failure end
        return ctx:json({app=self.id, id=value.id, payload=value.payload, items=value.items})
    end)
    app:get("/db/read", function(ctx)
        local bucket = tonumber(ctx.query.bucket)
        if not integer(bucket, 1, 16) then return ctx:json({error="invalid bucket"}, 400) end
        local request_id = tonumber(ctx.query.sample)
        local trace <close> = request_id and self:time_sql("read", request_id)
        local aggregate = db:query("SELECT count(*) AS count, coalesce(sum(length(payload)),0) AS bytes FROM seed WHERE bucket=?", {bucket})[1]
        local page = db:query("SELECT id,bucket,payload FROM seed WHERE bucket=? ORDER BY id LIMIT 16", {bucket})
        return ctx:json({app=self.id, bucket=bucket, aggregate=aggregate, rows=json.array(page)})
    end)
    app:post("/db/write", function(ctx)
        local began = timing_enabled and cq.monotime()
        local value, failure = input(ctx)
        if not value then return failure end
        local trace <close> = timing_enabled and self:time_sql("write", value.id, (cq.monotime() - began) * 1000)
        local record = db:transaction(function(tx)
            local _, seq = tx:exec("INSERT INTO journal(request_id,payload,raw_json) VALUES (?,?,?)",
                {value.id, value.payload, ctx.request.body})
            tx:exec("UPDATE counters SET writes=writes+1 WHERE singleton=1")
            return seq
        end)
        return ctx:json({app=self.id, id=value.id, bytes=#value.payload, raw_bytes=#ctx.request.body, seq=record})
    end)
    return self
end

function Fixture:time_sql(route, request, decode_ms)
    if os.getenv("WEB_SQLITE_TIMING") ~= "1" then return nil end
    local timing = {route=route, request=request, decode_ms=decode_ms}
    self.timings[#self.timings + 1] = timing
    return self.db:time_sql(timing)
end

function Fixture:verify()
    local db = self.db
    local integrity = db:query("PRAGMA integrity_check")[1].integrity_check
    local count = db:query("SELECT count(*) AS n FROM seed")[1].n
    local journal = db:query([[SELECT count(*) AS n,
        coalesce(sum(length(CAST(raw_json AS BLOB))),0) AS bytes,
        coalesce(sum(length(CAST(payload AS BLOB))),0) AS payload_bytes FROM journal]])[1]
    local writes = db:query("SELECT writes FROM counters WHERE singleton=1")[1].writes
    local database = db:query("PRAGMA database_list")[1]
    local mode = db:query("PRAGMA journal_mode")[1].journal_mode
    local synchronous = db:query("PRAGMA synchronous")[1].synchronous
    assert(integrity == "ok" and count == self.rows and journal.n == writes)
    assert(database.name == "main" and #database.file > 0 and mode == "wal")
    return {id=self.id, rows=count, writes=writes, journal_bytes=journal.bytes,
        payload_bytes=journal.payload_bytes, integrity=integrity, journal_mode=mode,
        synchronous=synchronous, timings=json.array(self.timings)}
end

function Fixture:close()
    self.db:close()
end

return M
