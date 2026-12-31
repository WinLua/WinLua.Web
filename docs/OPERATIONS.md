# Operations

## Health and metrics

Register the optional routes explicitly. Metrics are per application and are
disabled by default. For example, with an application-owned dependency check
and an existing operator authorization policy

```lua
local web = require "web"
local metrics = require("web.metrics").new()
local app = web.new({metrics=metrics})
local health = require("web.health").install(app, {
    metrics=metrics,
    ready=function() return dependency_is_available() end,
    authorize=function(ctx) return operator_is_authorized(ctx) end
})
```

Omit `metrics` from both constructors to disable collection and the
`/metrics` route. Install health routes independently of metrics.
`GET /health/live` reports that the application can answer requests.
`GET /health/ready` returns 503 when the dependency callback fails, returns
anything other than true, or the application is draining. With no dependency
callback it is ready until draining. Neither route discloses dependency
details. Call `health:drain(true)` before stopping acceptance and
`health:drain(false)` only when intentionally resuming service. The transport
must stop accepting new work and allow existing requests to finish according
to its shutdown policy. Draining readiness alone does not stop traffic.

`GET /metrics` requires the authorization callback to return exactly true.
Missing or failing authorization denies access with 403. Use an operator
credential or existing privileged session policy; do not grant access to
ordinary users. Responses use the framework's no-store defaults. Metrics
contain fixed method, status-class and outcome labels, aggregate latency
in seconds, and current request, stream and WebSocket gauges. They contain
no request paths, IDs, credentials or payloads. Counters reset on process
restart. The snapshot is a detached copy.

The transport owns lifecycle events. A request begins once and finishes once,
including early rejection and interrupted streams. Stream gauges cover
incremental responses. A WebSocket upgrade increments its gauge and the
corresponding close decrements it even after the HTTP handshake has finished.
After all accepted work drains, the three gauges should be zero. Latency
buckets are cumulative counts at the listed upper bounds, with count and sum
also including observations above the largest bound. Status and outcome
counts are recorded on completion; method totals are recorded on entry.
Collection is in memory and has no durable export or cross-process
aggregation.

## Local checks

With the existing WinLua4 environment configured as in [LOCAL.md](LOCAL.md)

```sh
"$WEB_LUA" bootstrap.lua tests/metrics.lua
xmake run checks
```

The focused tests exercise disabled collection, bounded labels and buckets,
snapshot isolation, authorization failure, dependency failure and recovery,
and drain. Loopback transport tests must additionally verify that counters
settle after actual stream interruption, WebSocket close and listener drain.

## W28 comparison for Session 2

The adjacent `winlua-web-w28` workspace contains the existing bounded
benchmark and its stop rules. Its current baseline/candidate modes compare
view implementations. They do not measure logging or metrics overhead.
Preserve the existing evidence and use a fresh run directory. The commands
below describe the existing capacity workflow, using the documented example
rate of 192 requests/s. Confirm the approved workload budget and select the
same passing rate for both sides before running.

```sh
cd ../winlua-web-w28
source .local/env
"$XM" capacity --mode=baseline --profile=sweep --rate=192
"$XM" capacity --mode=baseline --profile=sustained --rate=192
"$XM" capacity --mode=candidate --profile=sweep --rate=192
"$XM" capacity --mode=candidate --profile=sustained --rate=192
```

Session 2 needs an approved harness extension to load the same framework and
fixtures with four modes, logging and metrics both off, logging only, metrics
only, and both on. Keep hardware, runtime, request mix, resource limits and
rate constant. Alternate modes across three repeats with the existing
30-second warm-up and 120-second measurement windows. Include paced streams
and health probes, verify expected responses and reconcile counters after
drain. Compare throughput, missed starts, pooled latency percentiles, RSS,
and recovery time. Record source hashes, stop reasons and cleanup. Apply the
[W28 stop rules](STRESS-TESTING.md) and report any unmeasured modes.
The existing comparison commands alone do not qualify these four modes.
