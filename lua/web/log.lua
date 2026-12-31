-- Bounded operational events. Sink execution belongs to a separate scheduler task.
local json = require "web.json"
local M = {}
local Log = {}
Log.__index = Log
local fields = {id=true, method=true, route=true, status=true, bytes=true, elapsed=true,
    outcome=true, stream=true, code=true, count=true, level=true, event=true}
local function clean(event)
    local out = {}
    for k, v in pairs(event) do
        if fields[k] and (type(v) == "boolean" or
            (type(v) == "number" and v == v and math.abs(v) < math.huge) or
            (type(v) == "string" and #v <= 256 and v:match("^[%w_./ :%%%-]+$"))) then
            out[k] = v
        end
    end
    return out
end
function M.json_lines(event)
    assert(io.stdout:write(json.encode(event), "\n"))
    assert(io.stdout:flush())
end
function M.new(options)
    options = options or {}
    local capacity = options.capacity or 256
    assert(math.type(capacity) == "integer" and capacity >= 1 and capacity <= 65536)
    assert(options.sink == nil or type(options.sink) == "function")
    local timeout = options.sink_timeout or 0.1
    assert(type(timeout) == "number" and timeout > 0 and timeout <= 5)
    return setmetatable({sink=options.sink or M.json_lines, capacity=capacity,
        sink_timeout=timeout, items={}, head=1, count=0, dropped=0, failures=0}, Log)
end
function Log:emit(event)
    if self.count >= self.capacity then self.dropped = self.dropped + 1; return false end
    local slot = (self.head + self.count - 1) % self.capacity + 1
    self.items[slot] = clean(event)
    self.count = self.count + 1
    return true
end
function Log:drain(limit)
    local n = 0
    while self.count > 0 and n < (limit or self.capacity) do
        local event = self.items[self.head]
        self.items[self.head] = nil
        self.head = self.head % self.capacity + 1
        self.count = self.count - 1
        local cq = require "cqueues"
        local ok, result
        if cq.running() then
            local worker = cq.new()
            worker:wrap(function() ok, result = pcall(self.sink, event) end)
            local ran = worker:loop(self.sink_timeout)
            if not ran or not worker:empty() then ok = false end
            worker:close()
        else
            ok, result = pcall(self.sink, event)
        end
        if not ok or result == false then self.failures = self.failures + 1 end
        n = n + 1
    end
    return n
end
function Log:discard()
    self.dropped = self.dropped + self.count
    self.items, self.head, self.count = {}, 1, 0
end
return M
