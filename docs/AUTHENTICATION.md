# Local authentication

Authentication is optional. A site can create `web.new()` without importing
SQLite or mounting any authentication routes. `web.auth` itself does not open
a database. The Studio composition root uses `examples.chat.providers` to
select the SQLite account store and the default in-memory session store.
Existing users and password hashes remain in their original tables during
schema upgrades.

## Providers

Create an instance with `require('web.auth').new{accounts=accounts,
random=random}` and call `auth:mount(app, mode)` to register `/api/login`,
`/api/session` and `/api/logout`. The following methods use Lua's colon calling
convention.

| Provider | Contract |
| --- | --- |
| accounts | `lookup(username)` returns nil or an account with integer `id`, `username` and `password_hash`. `hash(password)` creates a stored-format hash. `verify(hash, password)` returns a boolean. |
| random | `random(n)` returns `n` cryptographically random bytes encoded as lowercase hexadecimal. Session and CSRF values use 32 bytes each. |
| identity (optional) | `verify(account, password)` returns a boolean. `account` can be nil for an unknown user. Reject unknown accounts. The default uses the account password verifier and a dummy hash for unknown users. |
| sessions (optional) | `create(user_id, ttl, csrf, username)` returns an opaque 64-character lowercase hexadecimal ID. `get(id)` returns nil for missing, revoked or expired sessions, otherwise `{user_id, username, csrf, expires}`. `refresh(id, ttl)` extends a live session and returns it, `revoke(id)` removes one, and `revoke_all(user_id)` removes all for an account. |

The default session store is per-instance, bounded and in memory. Restarting
the process signs users out. `ttl` defaults to 3600 seconds. Injected stores
must enforce expiry on every `get` and generate unpredictable IDs. The
`clock` option supplies epoch seconds for the memory store and login limits.
Do not use deterministic randomness or password hashing in production.
The chat composition root also accepts `storage`, `accounts`, `identity`,
`sessions` and `random` overrides. A custom chat storage provider must
implement the chat repository methods checked in `examples/chat/providers.lua`.
Direct `web.auth` users need no chat repository.

## HTTP and WebSocket authorization

Login requires a matching Origin and Host on loopback, or the exact configured
HTTPS `origin` and its authority. Configure the public origin when deploying
behind HTTPS. Cookies are HttpOnly, SameSite=Strict and scoped to `/`.
Configured HTTPS origins enable Secure cookies. Successful login rotates the
session. `auth.required` populates `ctx.user` and `ctx.session` from a live
session. Use `auth.csrf` for state-changing routes after `auth.required`.
Clients obtain the token from login or `/api/session` and send it in
`X-CSRF-Token`. Logout revokes the session. Use `auth:valid(ctx)` during
long-running operations to detect expiry or revocation.

For cookie-authenticated WebSockets, configure the transport's allowed
origins and use `function(ctx) return auth:authorize_upgrade(ctx) end` as
the authorization callback. The transport must validate Origin and Host
before calling the hook. The hook requires an Origin, rejects mixed bearer
and cookie credentials, checks the current session and sets the same context
fields as `auth.required`. It returns true on success and sends a denial
response before returning nil on failure. Do not put CSRF tokens in URLs.
The framework checks the original cookie session before sending or delivering
an application message and closes with code 1008 if it has expired or been
revoked. Check `auth:valid(ctx)` again before a privileged action if the
handler may have yielded since receiving the message. Non-browser bearer clients require
an explicitly enabled no-Origin policy and their own key verifier. Studio's
API keys use `examples.remote.repository:authenticate` and the separate
`examples.remote.access` adapter. Keys expire and can be revoked independently
of cookie sessions.

## Future identity integration

An OIDC adapter can reuse local session creation and revocation after an
independently validated identity has been mapped to a local account. OIDC
redirects, state, nonce, PKCE, issuer and token validation, and account linking
need a separate design and tests. The password `identity` verifier alone does
not implement OIDC.

Run `xmake run checks` with the configured WinLua4 environment. The auth and
Studio auth suites cover provider injection, cookie authorization, expiry,
CSRF, upgraded SQLite accounts, account isolation and API key revocation.
