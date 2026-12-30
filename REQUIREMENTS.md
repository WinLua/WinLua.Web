# WinLua.Web requirements

[Overview](README.md) · [Delivery checklist](ROADMAP.md)

This is a design specification. **Core** means a site can run without accounts,
a database or AI. **Local chat** adds the first complete application.
**Later** identifies extensions that must fit the interfaces without becoming
mandatory dependencies. Requirement IDs refer to behavior, while W numbers in
the roadmap track delivery.

## Core

### R01 · Runtime and distribution

- Implement the framework in Lua with Lua 5.5.1 as the primary runtime.
  Use cqueues-n for sockets and coroutines and lua-http for HTTP/1.1.
  Keep transport compatibility code behind one module.
- Provide a reproducible XMake build, local serve task and test entry point.
  Resolve pinned dependencies through Xrepo where available and document
  source builds for the rest. Avoid environment-specific checkout paths.
- A minimal site must start without Torch-N, a model, a database, an external
  web server, Python or a JavaScript build chain. Bind to loopback by default.
- Target Windows x64 and ARM64, Linux and macOS. Record platform and runtime
  results separately. Mark cross-builds distinctly from native execution.
  Treat LuaJIT compatibility as a later qualification task.

### R02 · Request dispatch and middleware

- A route binds an HTTP method and URL pattern to explicitly registered Lua
  functions. Support named path parameters, query strings, route groups,
  per-route middleware and application-wide middleware. Prefer literal paths
  to parameter matches. Reject ambiguous registrations at startup.
- Supply a fresh request context with headers, parameters, validated input,
  principal, services, response helpers and a cancellation signal. Shared
  modules must never retain the current request or user in mutable globals.
- Run middleware in declared order. A rejection must prevent the controller
  from running. Release resources on return, error, timeout and disconnect.
- Distinguish unknown paths (404), unsupported methods (405 with Allow),
  malformed input (400), oversized bodies (413) and internal errors (500).
  Log a request identifier and timings without credentials or chat content.

### R03 · Views, scripts and assets

- Keep controllers, models, services and views in separate Lua modules or
  template files. Resolve handler and template names from application code.
  Never execute a URL, prompt, database value or upload as Lua.
- Support trusted server-side Lua Pages with `<?lua ... ?>` blocks, escaped
  `<?= ... ?>` text expressions, layouts and reusable includes. Cache compiled
  templates across requests with a fresh render environment per call.
- Escape for HTML text by default. Provide context-specific handling or reject
  unsupported interpolation in URLs, scripts, styles and attributes. Limit
  includes to the configured view tree and reject include cycles.
- Serve only intended files under `public/` with accurate media types. Block
  traversal, symlink escapes, private source, configuration and database files.
  Renderers and loggers must handle UTF-8 consistently.

### R04 · Responses, concurrency and operations

- Support HTML, redirects, JSON, plain text and incremental responses.
  Preserve chunk order and UTF-8 across transport boundaries. Once headers
  have been sent, a failure must close the stream cleanly.
- Bound connections, request sizes, timeouts, queues and buffered output.
  Handle slow readers with backpressure. Signal overload with 503 and
  Retry-After before starting a response. Stop and disconnect must cancel
  only the affected request.
- Keep blocking SQL, expensive password checks and model execution off the
  shared event loop where they could stall other requests. Probe health
  while other requests are working. Drain or cancel work on shutdown.
- Check allowed hosts and origins. Protect cookie-authenticated mutations
  against CSRF. Use a restrictive content security policy compatible with the
  enabled forms and assets. Expose no sensitive health details.

## Independent adapters

### R05 · Contracts and configuration

Choose storage, authentication and sessions independently at startup. Validate
configuration before binding a listener. Fail clearly if a selected provider
is unavailable. Never silently switch stores or weaken sign-in policy.

| Interface | First provider | Later providers | Shared tests |
| --- | --- | --- | --- |
| Account and application repositories | SQLite | PostgreSQL | Owner isolation, transactions, restart, retries, migration |
| Session store | Process memory | Redis, optional Memcached | Expiry, rotation, logout, revoke-all, missing session |
| Identity verification | Local password | OpenID Connect, passkeys | Resolve one user ID, reject invalid proof, account linking |

Providers may implement different proof flows. The application receives the
same internal user ID from each. Keep SQL dialects, vendor tokens and
session-store internals out of controllers. Allow test doubles for all three.

### R06 · Durable data

- Use versioned migrations, bound SQL parameters and explicit transaction
  boundaries. Store user accounts, credentials, identity associations,
  preferences and application records separately from session state.
- For a single host, use SQLite WAL, serialized writes and bounded contention
  handling. Never hold a transaction while waiting on the network or model.
  See [SQLite WAL](https://sqlite.org/wal.html).
- Later, support PostgreSQL with bounded pooling and safe concurrent access
  from multiple processes. Test both providers against the same behavioral
  contract, including migration from an earlier schema.

### R07 · Login sessions

- Define `create(user_id, ttl)`, `get(id)`, `refresh(id, ttl)`, `revoke(id)`
  and `revoke_all(user_id)`. Enforce expiry on access and reclaim stale entries.
  Rotate the session identifier on successful login and privilege changes.
- Issue unpredictable opaque identifiers using an established secure random
  source. Use HttpOnly cookies, a deliberate SameSite policy and Secure for
  HTTPS. Limit plain HTTP development to loopback. Invalidate server-side
  state on logout. Expired, evicted or unknown sessions require sign-in again.
- Start with bounded process memory. Restarting the service ends sessions
  without losing accounts or messages. Reserve Redis and Memcached for later.
  A cache outage must never grant access.
  See [OWASP session management](https://cheatsheetseries.owasp.org/cheatsheets/Session_Management_Cheat_Sheet.html).

### R08 · Accounts and identities

- Start with operator-created local accounts, login and logout. Keep open
  registration disabled. Use a maintained Argon2id implementation such as
  libsodium. Rate-limit attempts and use generic login failures. Keep
  credentials out of shell arguments, logs, templates and source control.
- One account may have several login methods. Later, support OpenID Connect
  over OAuth 2.0 using authorization code flow with PKCE, state and nonce.
  Validate provider, signature, audience and expiry with maintained libraries.
  Identify external accounts by the issuer and subject pair. Require proof of
  both identities to link them. Never merge accounts by matching email alone.
- Apply authorization to every protected operation, including streaming,
  history retrieval, deletion and cancellation. Derive ownership from the
  authenticated session. Do not trust a user ID supplied by the client.

References include [OWASP password storage](https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html),
[OAuth guidance](https://cheatsheetseries.owasp.org/cheatsheets/OAuth2_Cheat_Sheet.html)
and [OpenID Connect identity stability](https://openid.net/specs/openid-connect-core-1_0.html#ClaimStability).

## Local chat

### R09 · User experience and inference

- Provide a login page, logout, New Chat, a private history sidebar, reopen
  and delete actions, a message composer, streaming output, Stop, explicit
  interruption status and busy/retry handling. Use HTML, CSS and vanilla
  JavaScript. Enforce the same UTF-8 byte limit in the browser and server.
- Keep inference optional behind a service interface. Torch-N owns GGUF model
  loading, tokenization, the C++ scheduler and generation state. WinLua.Web
  owns HTTP and reusable application facilities. The example owns chat logic.
- Preserve a stateless example for single-turn requests. In the authenticated
  application every generation route must honor the same access policy.
  Exercise both a deterministic fake service and a real model separately.

### R10 · Conversation consistency

- A conversation has one owner. Persist ordered messages with role, text,
  turn identifier and status. Save the submitted user turn and pending reply
  before generation. Finalize success, failure or interruption in a separate
  short transaction. Recover abandoned pending replies after restart.
- Allow concurrent conversations. Serialize or explicitly reject overlapping
  submissions to one conversation. Deduplicate retries by owner, conversation
  and request ID. Prevent a late completion from reviving deleted data.
- Keep the full saved transcript. Supply the model with recent completed
  turns in order plus the current user message. Reserve generation tokens,
  trim oldest complete turns first and reject an oversized current message.
  Test the constructed model input independently of generated wording.

## Release and extension requirements

### R11 · Provenance and release evidence

- Build an original framework. Review upstream licenses, revisions, attribution
  and redistribution terms before incorporating third-party code. Keep required
  notices in source and distributions.
- For each release artifact, use shared WinLua tooling under XMake to produce
  a CycloneDX software bill of materials (SBOM) and cryptography bill of
  materials (CBOM). Bind both to the artifact digest, revision, target and
  build options. Validate schemas and references and record known coverage
  gaps. Exclude secrets and private key material. See W10 in the
  [roadmap](ROADMAP.md).

### R12 · Later capabilities

Evaluate a reusable application generator, development reload, validation
helpers, forms, an optional ORM, WebSockets, TLS proxy integration and
additional sign-in providers. Keep the minimal HTTP site independent of
these extensions. Each new provider must pass the applicable adapter tests.
