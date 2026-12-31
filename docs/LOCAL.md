# Running WinLua.Web locally

[README](../README.md) · [Transport](TRANSPORT.md) · [Checks and timings](VALIDATION.md)

## Managed build and install

Use Xmake 3.1.3 or newer and a native compiler. Xmake resolves the
WinLua4 runtime, cqueues-n, pinned LuaRocks source archives, SQLite,
libsodium, and OpenSSL. On macOS, it also resolves the GNU M4 version
needed to build Autoconf. Xmake and the installed launcher set the
runtime paths.

```sh
xmake f -m release -y
xmake build web_native
xmake install -o "$PWD/.local/install" web_native
.local/install/bin/winlua-web examples/site/server.lua 8080
```

Use an absolute path when passing external data or configuration to the
installed launcher. It starts inside the installed Web tree. On Windows
the launcher is `winlua-web.cmd`.

The source recipe uses the pinned cqueues-n Git revision. If that revision
is available in a local checkout only, point `WINLUA_CQUEUES_SOURCE_ARCHIVE`
at the matching Git archive described in the WinLua package recipe. A
local WinLua Packages checkout can be selected with `WINLUA_PACKAGES_REPO`.
See [native release installation](RELEASE-INSTALL.md) to use a prebuilt
Web module with the same runtime.

## Bring your own development dependencies

The core uses Lua 5.5.1, XMake, cqueues-n and lua-http. Start with the
[transport dependencies](TRANSPORT.md). The tested cqueues-n revision is
`f9a77ae817585e8176e0e8f1fc889dfd63d209c6`. Supply existing, ABI-compatible
builds. Configure with `xmake f --managed_dependencies=n` to use the
following overrides. The bootstrap reads these variables without installing
anything.

| Environment | Value |
| --- | --- |
| WEB_CQUEUES_ROOT | cqueues-n checkout containing src/lua and deps/lua-http |
| WEB_CQUEUES_BUILD | Directory containing cq_native.so or cq_native.dll |
| WEB_HTTP_ROOT | Optional override for the pinned lua-http checkout |
| WEB_HTTP_ROCKS | Lua 5.5 tree with fifo, LPeg and lpeg_patterns under share or lib |
| WEB_LUA | Lua 5.5.1 executable, defaults to lua |
| WEB_LUA_INCLUDE | Lua C header directory for the optional native module |
| WEB_LUA_LIBDIR | Directory with the matching WinLua `liblua55.so` for Linux runtimes that embed Lua |
| WEB_SODIUM_PREFIX, WEB_SQLITE_PREFIX | Optional prefixes containing include and lib directories |
| WEB_THLUA, TORCH_N_MODULES | Torch-N executable with libllama and its matching module tree |
| WEB_GGUF | Local instruct GGUF with a supported chat template |
| WEB_GENERATION_WAKEUP | `auto` by default, `timer` for polling, or `wake` to require readiness notifications |
| WEB_OPENAI_TOOL_STREAM | `incremental` by default for Qwen, or `buffered` for end-of-response delivery |

Run commands from the repository root. For the minimal site, only the
HTTP dependencies and XMake are needed.

```sh
xmake f -m release -y
xmake run site 8080
```

Open http://127.0.0.1:8080/ or request `/stream` and `/health` concurrently.
Port 0 chooses a free port. Use the exact printed origin. Each request has
its own context. Register trusted assets as explicit byte strings with
`app:asset`. Template inputs and resource paths belong to application code.

## Chat

Use one server process per SQLite database. The operator provisions accounts
locally. Choose a private directory outside the public tree. The database
contains readable transcripts. Passwords are hashed using libsodium Argon2id.
For Linux builds against an embedded `thlua`, point `WEB_LUA_INCLUDE` and
`WEB_LUA_LIBDIR` at the same Lua SDK used for cqueues-n. Make the SDK library
available through the runtime library search path.
For example, with zsh and a local SQLite library on the default linker path:

```sh
umask 077
mkdir -p .local
export WEB_LUA_INCLUDE="$(pkg-config --variable=includedir lua)"
export WEB_SODIUM_PREFIX="$(pkg-config --variable=prefix libsodium)"
xmake build web_native
read -rs 'pw?Choose a password (12–256 UTF-8 bytes) '
printf '%s\n' "$pw" | xmake run account .local/chat.db alice
unset pw
xmake run chat fake .local/chat.db 8080
```

The deterministic service echoes the turn number and prompt. To use the local
model, stop that process first, set the three Torch-N variables in the table
and run the following with the updated `develop/v0.9.0` runtime.

```sh
xmake run chat gguf .local/chat.db 8080
```

Both servers accept an extra final argument naming a stop file. Creating
that file stops admission and drains the in-flight handlers. Restarting
invalidates memory sessions. Reopen a conversation after signing back in.
A pending reply left by a crash is marked interrupted. Crash recovery cannot
recover partial text that had not yet been written to SQLite.

Both GGUF endpoints can use cqueues-n readiness notifications with a
Torch-N build configured with `--cqueues_wakeup=/path/to/cqueues-n/include`.
Use the corresponding cqueues-n Lua and native modules. Each controller
shares a wake-up socket pair among its active responses. Requests retain
their own generation tickets and release them on completion or a failed
client write. The OpenAI-compatible route continues sending heartbeat
comments while waiting for model output.

For streaming Qwen responses, WinLua.Web sends each tool call as one SSE
delta once its closing tag arrives and its name and JSON arguments pass
validation. Indices are zero-based and ordered across the response.
A malformed later call produces an SSE error. Clients can use the final
`tool_calls` finish reason to confirm the full response completed.

Use HTTP only on a trusted loopback machine. The development cookie is
HttpOnly and SameSite=Strict. Cookies are shared across ports on the same
host. Do not share the browser profile with untrusted local services.
No TLS proxy configuration or public deployment is provided.

## Using the chat

Choose Light, System or Dark at the top right. System follows the device
setting. Only this preference is saved in browser local storage. The phone
menu opens recent conversations. Selecting a starter fills the composer
without sending. Enter submits, Shift+Enter inserts a line break, and Stop
interrupts only the current response.

## Application boundary

[providers.lua](../examples/chat/providers.lua) selects the adapters.
The supported names are `WEB_STORAGE=sqlite`, `WEB_SESSIONS=memory` and
`WEB_IDENTITY=password`. Omit them for those defaults. Set
`WEB_SESSION_TTL` in seconds (default 3600). Unknown providers fail before
binding a socket. Inject adapter objects in Lua for contract tests. PostgreSQL,
Redis, Memcached and OpenID Connect are future integrations.

| HTTP route | Behavior |
| --- | --- |
| GET /, /chat.css, /chat.js | Trusted UI and explicitly registered assets |
| GET /health | Public liveness check |
| POST /api/login | URL-encoded username and password with matching Origin |
| GET /api/session | Current identity, CSRF token and mode |
| POST /api/logout | Revoke the session |
| GET or POST /api/chats | List owned chats or create one |
| GET /api/chats/:id | Last 50 turns, optionally pass the returned before cursor as a query parameter |
| DELETE /api/chats/:id | Cancel and delete a conversation and its turns |
| POST /api/chats/:id/message | Send message and request_id, receive a UTF-8 stream |
| POST /api/chats/:id/stop | Cancel the active request_id for this chat |

Authenticated mutations require `X-CSRF-Token`. Supply URL-encoded form
bodies. Use a new request ID for a new turn. Retrying the same completed
request returns the stored text. A conflicting key or overlapping turn
returns 409. A saturated model returns 503 with Retry-After.

The model sees at most 32 recent completed, nonempty pairs plus the new
message. The GGUF tokenizer then drops oldest pairs until 96 reply tokens
fit in the context window. The user limit is 768 UTF-8 bytes per message.
Full history remains in the database. Torch-N owns model execution and
token budgeting. This example owns the SQL migrations and account policy.
