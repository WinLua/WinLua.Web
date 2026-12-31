local log = require "web.log"
local json = require "web.json"
local events = {}
local l = log.new({capacity=2, sink=function(e)
    events[#events+1] = e
    if e.event == "fail" then error("sink failure") end
end})
assert(l:emit({event="fail", id="abc", password="secret", body="secret"}))
assert(l:emit({event="ok", id="def", status=200}))
assert(not l:emit({event="overflow"}) and l.dropped == 1)
assert(l:drain() == 2 and l.failures == 1)
assert(not events[1].password and not events[1].body)
assert(json.decode(json.encode(events[2])).status == 200)
local cq = require "cqueues"
local q, ran = cq.new(), false
local slow = log.new({capacity=1, sink=function() cq.sleep(0.05) end})
assert(slow:emit({event="first"}))
q:wrap(function() slow:drain() end)
q:wrap(function()
    cq.sleep(0.01)
    assert(slow:emit({event="second"}))
    assert(not slow:emit({event="third"}))
    ran = true
end)
assert(q:loop(2)); q:close()
assert(ran)
local timed = log.new({sink_timeout=0.02, sink=function() cq.sleep(10) end})
assert(timed:emit({event="slow"}))
q = cq.new()
q:wrap(function() timed:drain() end)
assert(q:loop(1)); q:close()
assert(timed.failures == 1)
print("Logging tests passed")
