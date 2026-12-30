# HTTP transport

`web.transport.serve(app, options)` runs a cqueues-n scheduler until the
listener stops and all accepted handlers complete. Each connection serves one
request and closes. The default bind is 127.0.0.1:8080. IPv6 loopback ::1 is
also supported. Port 0 requests an ephemeral port. `on_listen(port)` runs
after binding. `should_stop()` is checked at most every 100 ms while
accepting. Existing handlers drain using their I/O timeouts. Application code
that waits indefinitely must provide its own cancellation or deadline.

Options include `host`, `port`, `max_connections` (64), `max_body`
(1048576 bytes), and `timeout` (5 seconds). Requests require the exact bound
Host authority, and an Origin header, when present, must match the HTTP
origin. Transfer-Encoding requests are rejected. Content-Length framing is
required for request bodies. Header lines are limited to 8192 bytes, with
lua-http's 100-header limit. Responses support strings or incremental chunks.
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

The adapter is HTTP/1 only. It does not implement TLS, DNS, WebSockets or
HTTP/2. Do not expose this loopback HTTP listener to a public network.
