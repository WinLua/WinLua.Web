# Remote browser chat and OpenCode

A single WinLua.Web process serves two HTTPS hostnames through Caddy.
The chat site uses local accounts, an HTTPS session cookie and CSRF checks.
The API site accepts per-user bearer keys for `/v1/models` and
`/v1/chat/completions`. Both sites share one Torch-N GGUF model, batch
scheduler, and per-user generation limit.

```mermaid
flowchart LR
    Browser["Browser on chat.example.com"] --> Proxy["Caddy HTTPS"]
    OpenCode["OpenCode on api.example.com"] --> Proxy
    Proxy --> Listener["WinLua.Web loopback"]
    Listener --> Account["Browser session or API key"]
    Account --> Worker["Shared Torch-N scheduler"]
    Account --> State["SQLite accounts, chat, keys and API usage"]
```

Caddy forwards the request host to the loopback listener. WinLua.Web
checks it against the configured HTTPS sites and checks a supplied
Origin against the corresponding site. The chat cookie is host-only,
`Secure`, `HttpOnly` and `SameSite=Strict`. The app derives the public
origin from configuration. The transport uses its normal SSE flushing
and upstream request cancellation. [Caddy reverse proxy](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy) · [Host-only cookies](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Set-Cookie#domaindomain-value)

## Start the two sites

Use the [Lua, cqueues-n, lua-http and native database setup](LOCAL.md) and
the [Torch-N runtime setup](OPENCODE.md). Choose a private, persistent
SQLite path and set `WEB_GGUF` to the model file. On Linux, use a
`WEB_LUA_LIBDIR` that contains the matching WinLua Lua 5.5.1 shared SDK
library so the embedded `thlua` can load `web_native`.

After assigning DNS names and a reachable HTTPS listener, configure both
site origins and the loopback port.

```sh
export WEB_CHAT_ORIGIN=https://chat.example.com
export WEB_API_ORIGIN=https://api.example.com
export WEB_USER_GENERATIONS=2

export WINLUA_CHAT_SITE="$WEB_CHAT_ORIGIN"
export WINLUA_API_SITE="$WEB_API_ORIGIN"
export WINLUA_UPSTREAM_PORT=8090

xmake run remote /private/data/winlua.db "$WINLUA_UPSTREAM_PORT"
```

Run Caddy with [the example Caddyfile](../examples/remote/Caddyfile) and
the same Caddy environment. For browser and API hosts, use distinct
hostnames. The example enables Caddy's normal HTTPS certificate handling.
[Caddy automatic HTTPS](https://caddyserver.com/docs/automatic-https)

The gateway boots with the Qwen template, four generation slots, a
4,096-token context and four Torch-N threads. `WEB_OPENAI_SLOTS`,
`WEB_OPENAI_CONTEXT`, `WEB_OPENAI_THREADS`, `WEB_OPENAI_MAX_TOKENS`
and `WEB_OPENAI_TEMPLATE` configure the model interface.
`WEB_USER_GENERATIONS` limits concurrent admitted generations per account
across the browser and every API key. A request beyond that user's limit
receives HTTP 429 with `Retry-After`.

## API keys and usage

Use the existing `account` target to create the user's login. Issue a
named key with the operator CLI. The optional lifetime defaults to
90 days and accepts 1–365 days.

```sh
xmake run api_keys /private/data/winlua.db issue alice workstation
xmake run api_keys /private/data/winlua.db list alice
xmake run api_keys /private/data/winlua.db revoke KEY_ID
xmake run api_keys /private/data/winlua.db usage alice
```

The issue command prints the secret once. The store retains the public
key ID and a digest of the 32-byte random secret. The list command
shows key IDs, labels and expiry or revocation times. In the OpenCode
provider configuration, use the API hostname's HTTPS `/v1` base URL
and declare `"env": ["WINLUA_API_KEY"]` on the provider. Load the
user's token into that environment variable on the process running
OpenCode. [OpenCode custom provider credentials](https://opencode.ai/docs/providers#custom)

The usage report groups authenticated API generations by account key,
model and outcome. The ledger stores prompt tokens, output tokens
observed by WinLua.Web, elapsed time and the final outcome. Disconnects
have their own outcome, and a server restart marks unfinished rows as
interrupted. The `unknown_output_counts` field tracks records without
a stored output count. The report covers API generations, including
partial streams. Browser chat turns remain in the chat history.

## HTTPS integration check

Build `web_native` with the usual dependencies. Supply a Caddy binary
through `WEB_CADDY` and the pinned Qwen3-4B-Instruct GGUF through
`WEB_GGUF`, then run `bash tests/remote_https.sh` from the repository
root. The test uses loopback HTTPS, a disposable Caddy CA, temporary
accounts and fixture data. It exercises the Secure cookie, origin
matching, bearer authentication and revocation, the shared user limit,
streamed tool calls, disconnect and recovery, and per-user accounting.

Keep the database, Caddy state, and model file on configurable paths
outside the application directory. The [CPU container build guide](../examples/remote/container/README.md) shows
how to mount the database directory and model on Linux.
