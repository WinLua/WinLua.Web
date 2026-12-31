local web = require "web"
local metrics = require "web.metrics"
local health = require "web.health"
local json = require "web.json"

local function request(app, path, headers)
    local res = {}
    function res:send(status, body, fields)
        assert(not self.started)
        self.started, self.finished = true, true
        self.status, self.body, self.fields = status, body, fields
        return true
    end
    app:handle({method="GET", target=path, headers=headers or {}, body=""}, res)
    return res
end

local disabled = web.new()
assert(disabled._metrics == nil)
health.install(disabled)
assert(request(disabled, "/health/live").status == 200)
assert(request(disabled, "/health/ready").status == 200)
assert(request(disabled, "/metrics").status == 404)

local m = metrics.new()
local other = metrics.new()
local a, b, c = m:begin("GET"), m:begin("POST"), m:begin("arbitrary user input")
m:stream(a)
m:stream(a)
m:upgrade(b)
m:upgrade(b)
local live = m:snapshot()
assert(live.requests_total == 3 and live.in_flight_requests == 3)
assert(live.in_flight_streams == 1 and live.active_websockets == 1)
assert(live.methods.GET == 1 and live.methods.POST == 1 and live.methods.other == 1)
assert(other:snapshot().requests_total == 0)
live.methods.GET = 999
live.latency.buckets[1].count = 999
assert(m:snapshot().methods.GET == 1 and m:snapshot().latency.buckets[1].count == 0)
m:finish(a, {status=200, outcome="completed", elapsed=0.01})
m:finish(a, {status=500, outcome="error", elapsed=99})
m:finish(b, {status=101, outcome="completed", elapsed=0.001})
m:finish(c, {status=503, outcome="aborted", elapsed=12})
m:close(b)
m:close(b)
m:stream(a)
local settled = m:snapshot()
assert(settled.in_flight_requests == 0 and settled.in_flight_streams == 0 and settled.active_websockets == 0)
assert(settled.status_classes["1xx"] == 1 and settled.status_classes["2xx"] == 1 and settled.status_classes["5xx"] == 1)
assert(settled.outcomes.completed == 2 and settled.outcomes.aborted == 1)
assert(settled.latency.count == 3 and settled.latency.max_seconds == 12)
assert(settled.latency.buckets[1].count == 1 and settled.latency.buckets[2].count == 2)
assert(settled.latency.buckets[#settled.latency.buckets].count == 2)
local d = m:begin("INVALID")
other:finish(d, {})
m:finish(d, {outcome="unrecognized", elapsed=0/0})
settled = m:snapshot()
assert(settled.status_classes.unknown == 1 and settled.outcomes.error == 1)
assert(settled.latency.count == 3 and settled.in_flight_requests == 0)

local app = web.new({metrics=m})
local dependency = true
local auth_error = false
local h = health.install(app, {
    metrics=m,
    ready=function()
        if dependency == "error" then error("private dependency detail") end
        return dependency
    end,
    authorize=function(ctx)
        if auth_error then error("private authorization detail") end
        return ctx.request.headers.authorization == "operator"
    end
})
assert(app._health == h)
assert(request(app, "/health/ready").status == 200)
dependency = false
local unready = request(app, "/health/ready")
assert(unready.status == 503 and json.decode(unready.body).status == "unready")
assert(request(app, "/health/live").status == 200)
dependency = "error"
assert(request(app, "/health/ready").status == 503)
dependency = true
assert(request(app, "/health/ready").status == 200)
h:drain(true)
assert(h:is_draining() and request(app, "/health/ready").status == 503)
assert(request(app, "/health/live").status == 200)
h:drain(false)
assert(request(app, "/health/ready").status == 200)
assert(request(app, "/metrics").status == 403)
auth_error = true
assert(request(app, "/metrics", {authorization="operator"}).status == 403)
auth_error = false
local exported = request(app, "/metrics", {authorization="operator"})
assert(exported.status == 200 and json.decode(exported.body).requests_total == 4)
assert(exported.fields["cache-control"] == "no-store")
local deny = web.new()
health.install(deny, {metrics=metrics.new()})
assert(request(deny, "/metrics").status == 403)
print("metrics and health tests passed")
