# HTTP transport

`web.transport.serve(app, options)` runs a cqueues-n scheduler through
listener shutdown and handler drain. Each connection serves one
request and closes. The default bind is 127.0.0.1:8080. IPv6 loopback ::1 is
also supported. Port 0 requests an ephemeral port. `on_listen(port)` runs
after binding. `should_stop()` is checked at most every 100 ms while
accepting. On shutdown existing requests are marked cancelled and upgraded
sockets are closed. Existing handlers have `shutdown_grace` seconds (default
1, range 0–30) to finish. At expiry the transport detaches its scheduler,
closes remaining suspended handler coroutines and runs their deferred cleanup.
Application code can check `ctx.cancelled` during the grace period and should
use deadlines for independent work. Synchronous blocking native calls and
non-yielding Lua code cannot be interrupted by the cooperative scheduler.

Options include `host`, `port`, `max_connections` (64), `max_body`
(1048576 bytes), and `timeout` (5 seconds). Requests require the exact bound
Host authority, and an Origin header, when present, must match the HTTP
origin. Transfer-Encoding requests are rejected. Content-Length framing is
required for request bodies. Header lines are limited to 8192 bytes, with
lua-http's 100-header limit. Responses support strings or incremental chunks.
Each header section is additionally limited to 65536 bytes, including its
terminating CRLF. HTTP lines require CRLF. Field names must be ASCII tokens,
and field values exclude control bytes other than horizontal tab. Duplicate
Content-Length fields and combinations of Content-Length and Transfer-Encoding
are rejected. The client accepts only a single chunked transfer coding.
When a request line has been parsed, the transport returns 400 for invalid
headers or 431 for a reached header limit, then closes the connection.
A failed response write returns false. Once headers have started, errors close
the connection without sending another response.

`app:handle(request, response)` receives method, target (including query),
lowercase headers and a raw string body. Use `response:send(status, body,
headers)` or `response:start(status, headers)`, `response:write(chunk)`,
`response:finish()`. Header values may be strings or arrays of strings.
Content-Length, Transfer-Encoding and Connection are managed by the transport.
The response object exposes `started` for error handling.

## Dependencies and provenance

The HTTP parser and serializer use lua-http's `http.h1_connection` and
`http.headers`, pinned in the cqueues-n lab to
5508ed16dea27a8955864fd7d5b77744b3bd6e4f (MIT, see its LICENSE.md).
The HTTP/1 dependency graph includes fifo, LPeg and lpeg_patterns. The full
lua-http package additionally declares dependencies for features outside this
transport. Package and runtime paths must resolve the Lua 5.5 versions of
native modules.

The socket facade follows the cqueues-n lab's `tests/http1_socket.lua`
integration approach. The lab implements cqueues-compatible Lua modules over
its native cq_native module. The facade supplies the subset of socket methods
used by lua-http and installs the cqueues.errno and cqueues.auxlib shims
before loading lua-http. It is intended for a process using cqueues-n, and
must not be mixed with upstream cqueues. The lab checkout has no visible
root license file. Confirm project ownership and redistribution terms for
lab-derived components and Sol-N before distributing them. Retain the
lua-http license and the licenses of all resolved dependencies in releases.

## WebSocket routes

Register an upgrade explicitly with `app:ws(path, authorize, handler, options)`.
The authorization function receives the normal request context and returns a
truthy value to permit the upgrade. It may send an HTTP rejection and return
nil. The handler receives `(ctx, ws)` after the handshake. `ws:receive()`
returns data and `"text"` or `"binary"`, or nil on termination.
`ws:send(data, opcode)` returns success and defaults to text. `ws:close(code)`
closes the session. A handler returning without closing is closed by the
transport. Use the authentication provider's upgrade check for cookie sessions
and revalidate authorization for privileged messages as needed.

Ordinary HTTP accepts a missing Origin and requires any supplied Origin to
match the request's exact expected origin. For WebSocket upgrades the default
policy requires the request's exact expected origin.
`options.origins` supplies an explicit list of allowed origins instead.
`allow_no_origin=true` permits a missing Origin for explicitly authorized
non-browser clients. Cookie authorization must still reject missing origins.
The transport validates Host before the route's Origin and authorization
checks. HTTPS site selection remains governed by `https_sites`.

Defaults are `max_message=65536` bytes, `max_fragments=64` and
`idle_timeout=30` seconds. The receive deadline covers the entire message,
including fragmented frames and control traffic. Frame lengths and cumulative
message size are checked before reading payloads. Socket writes and close
frames have bounded timeouts. On shutdown the listener marks configured
health controllers draining and closes upgraded sockets. Application
handlers that wait independently of socket I/O must arrange their own
cancellation.

Application-owned resources can be released with `ctx:defer(function()
resource:close() end)` after acquisition. The callback runs when the route
returns or fails, including after the WebSocket handler exits or its suspended
coroutine is closed at shutdown. Callbacks run once in reverse registration
order. Forced cleanup cannot yield. A handler or cleanup failure closes an open
WebSocket with code 1011 and emits one `websocket.error` event.

TLS termination and WSS qualification belong to the local reverse proxy.
Trust forwarded scheme and host only from an explicitly trusted proxy peer,
and configure the expected HTTPS sites. Do not accept client-supplied
forwarding headers as proof of a secure connection. Qualify upgrade forwarding,
origin checks, secure cookies and disconnect cleanup through the proxy in
addition to direct loopback checks.

The server-only adapter in `web.websocket` adapts the pinned lua-http
protocol implementation and includes its MIT notice. It requires the staged
Lua 5.5-compatible `openssl.digest` module for the handshake. Ordinary HTTP
does not load it. This adapter does not provide a WebSocket client.

## Operational logging

`web.new({log=true})` enables the default JSON Lines stdout sink.
`log={sink=function(event) ... end, capacity=256, sink_timeout=0.1}` configures
an alternative sink and queue. `ctx:log(level, event, fields)` emits an
application event. Supported fields are id, method, route, status, bytes,
elapsed, outcome, stream, code, count, level and event. Supply only safe,
bounded values. Request bodies, headers, raw targets, queries and frame
payloads are never included by the transport. The existing `logger` option
remains a synchronous legacy dispatch hook with its original event shape.

The transport emits one `http.access` event at completion or abort, including
early HTTP rejections. Bytes count successfully written response body bytes.
An upgrade completes the HTTP record at status 101 and emits
`websocket.upgrade` and `websocket.close` with the same ID. Close outcomes
include closed, idle, disconnect, limit, protocol, invalid_text and drain.

The transport-facing app owns telemetry and health when delegating its handle
method to another router. Pass a shared `require("web.log").new(...)` as
`log` to share the sink with a delegated router.

For example, a Studio front can delegate API requests while retaining its
transport telemetry and readiness configuration.

```lua
local logger = require("web.log").new({sink = my_sink})
local front = web.new({metrics=m, health=health, log=logger})
local api = web.new({log=logger})
local front_handle = front.handle
function front:handle(req, res)
    if req.target:match("^/v1/") then return api:handle(req, res) end
    return front_handle(self, req, res)
end
```

The bounded queue drops new events when full and counts drops. A separate
cooperative scheduler task drains it. Sink errors and cooperative timeouts
are counted as failures and do not fail requests. Synchronous blocking native
calls, including stdout writes, cannot be interrupted by the Lua scheduler.
Use a nonblocking sink or an external collector when strict latency isolation
is required. Direct calls to `log:drain()` outside cqueues execute the sink
synchronously. Shutdown discards and counts any remaining queued events.
This sink is best effort and does not provide audit durability.

LuaLogging was not available in the inspected local dependency trees.
An application can adapt a compatible logger through the sink callback,
but LuaLogging runtime compatibility has not been verified.

The adapter is HTTP/1 only. It does not implement TLS, DNS or HTTP/2.
Do not expose this loopback HTTP listener to a public network.
