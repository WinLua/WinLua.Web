# WinLua.Web roadmap

[Overview](README.md) · [Requirements](REQUIREMENTS.md)

[Interactive pages proposal](docs/WEB-ARCHITECTURE.md) · [Three-worker session prompt](docs/IMPLEMENTATION-PROMPT.md)

**Next task · W10.1.** Define release inventory profiles for the minimal
framework, local accounts and Torch-N Chat. W10 tooling and W11 packaging
remain open. Verify dependency redistribution rights before distributing
the native components.

**W1–W9 passed locally** with the staged Lua 5.5.1 dependencies on macOS
ARM64. [Commands, evidence and limitations](docs/VALIDATION.md) ·
[Transport provenance](docs/TRANSPORT.md) · [Run the examples](docs/LOCAL.md)

These checkmarks refer to the local acceptance checks. Native Windows and
Linux runs, a clean dependency installation and a public release remain
separate deliverables.

## Milestone A · A small web application

- [x] **W1 · HTTP transport and XMake bootstrap** (R01, R04). Pin dependencies,
  verify their licenses and package the cqueues-n socket adapter needed by
  lua-http. Remove reliance on test directories and personal checkout paths.
  Review Sailor's routing and Lua Pages conventions for useful ideas. Record
  the origin and license of anything reused. Keep implementation independent
  of Sailor and OpenResty.
  **Done when** a clean build serves `GET /` and `GET /health` on loopback,
  a second client receives health during a slow stream, and shutdown frees
  the listener. No model, database or external HTTP server is required.
- [x] **W2 · Router and request lifecycle** (after W1, R02). Implement
  method registration, path parameters, query parsing, groups, middleware,
  per-request contexts and Lua controller modules.
  **Done when** tests cover route precedence, duplicate routes, malformed
  URLs, 404, 405, early rejection and cleanup after a handler throws.
  Concurrent requests must never see each other's context.
- [x] **W3 · Lua Pages and static assets** (after W2, R03). Support trusted
  `.lp` templates, escaped output, loops, layouts, components and cached
  compilation. Serve a public asset directory.
  **Done when** the README page renders from a controller, untrusted text
  displays literally, two users share no render data, and path traversal,
  symlink escapes and include cycles fail safely.
- [x] **W4 · JSON, streaming and operational limits** (after W2, R04).
  Add response helpers, structured errors, request IDs, host and origin
  checks, bounded queues, timeouts, cancellation and backpressure.
  **Done when** one, two and four streams complete, cancelling one leaves
  the others running, a saturated queue returns 503 with Retry-After,
  oversized input returns 413, and a slow reader cannot grow buffers without
  bound. Record latency and memory for the minimal site.

## Milestone B · Optional state and accounts

- [x] **W5 · Adapter contracts** (after W2, R05–R08). Define repositories,
  identity verification and session operations as separate Lua interfaces.
  Specify error handling, configuration and versioned migration rules.
  Coordinate with Torch-N S4 (history contract), S5 (SQLite) and S6
  (PostgreSQL). Agree on one chat schema and ownership of its migrations.
  **Done when** contract tests can substitute each provider independently
  and invalid configuration fails before the server listens.
- [x] **W6 · SQLite persistence** (after W5, R06). Implement migrations,
  parameterized queries, WAL and bounded serialized writes. Include a
  fixture that upgrades an older database.
  **Done when** concurrent reads, contention, rollback, migration and
  restart recovery pass with a temporary database.
- [x] **W7 · Memory sessions and local passwords** (after W4–W6, R07–R08).
  Add operator account creation, Argon2id, login throttling, session expiry,
  rotation, revocation, CSRF checks and protected routes. Implement the
  in-memory session adapter only at this stage.
  **Done when** two users can sign in independently, cross-user access
  fails, logout invalidates a copied session, expiry and revoke-all work,
  restart requires sign-in, and a password check leaves health responsive.

## Milestone C · Torch-N Chat reference application

- [x] **W8 · Private history and browser UI** (after W3, W7, R09–R10).
  Use a deterministic inference double. Build login, logout, chat list,
  new, reopen, delete, stream, Stop and retry in HTML, CSS and JavaScript.
  Store turns in short transactions with idempotent submissions.
  **Done when** two users can reopen their own chats after a restart,
  cannot read or change each other's data, and retries, interruption,
  simultaneous sends and deletion during generation preserve consistency.
- [x] **W9 · Live Torch-N integration** (after W8, R09–R10). Connect the
  service adapter to Torch-N, preserve a separate stateless example and
  supply bounded conversation context to the real model.
  **Done when** a captured multi-turn input uses the correct roles and
  token budget, interrupted replies stay out of future prompts, and real
  one, two and four-client tests pass with cancellation and slot recovery.
  Compare queue time, first-token latency and throughput with the standalone
  Torch-N server using the same model and settings.

## Milestone D · Shared WinLua release tools and packaging

### W10 · CycloneDX SBOM and CBOM

Complete before publishing distributable artifacts (R11).
Use the shared WinLua.Build tooling and Xrepo package `winlua.sbom` as the
starting point. Keep project-specific manifests here and put reusable
generation and validation in WinLua tooling. Treat CBOM coverage as an
explicit deliverable even where the generator accepts cryptographic assets.

- [x] **W10.1 · Inventory inputs.** Pin the toolchain and CycloneDX schema
  version. Start with CycloneDX 1.6 JSON. Define profiles for the minimal
  framework, local SQLite and password build, and optional Torch-N example.
  Capture source revision, target, build options, artifact SHA-256 and
  matching build receipt for each. Keep deployment-only services separate.
- [ ] **W10.2 · Software inventory.** Generate a
  [CycloneDX SBOM](https://cyclonedx.org/capabilities/sbom/) from resolved
  dependencies, staged files and reviewed manifests. Cover direct and
  transitive Lua modules, native libraries, static and vendored components,
  licenses, versions, hashes and dependency edges. Reconcile scanner gaps
  explicitly. Verify a minimal build excludes optional chat dependencies.
- [x] **W10.3 · Cryptographic inventory.** Test the existing generator with
  [CycloneDX CBOM](https://cyclonedx.org/capabilities/cbom/) fixtures. Extend
  the shared tools where required. Link cryptographic assets to implementing
  components and record usage, evidence and coverage limits. Include applicable
  password hashing, secure randomness, TLS and sign-in cryptography. Distinguish
  included capabilities from configured use. Record only safe metadata for
  certificates and keys. Never collect secret values, password hashes,
  private keys, tokens or session data.
- [ ] **W10.4 · XMake verification and publication.** Provide a repeatable
  XMake task producing paired SBOM and CBOM JSON plus validation evidence.
  Verify the receipt digest, schema, unique references and component links.
  Test missing assets, dangling references, a mismatched artifact and a
  synthetic secret marker. Reject invalid evidence. Publish both validated
  inventories beside their matching release artifact.

**Local status** · [Run and evidence guide](docs/INVENTORIES.md).
The macOS ARM64 samples passed offline schema and digest verification for
all three pairs. The Web checks verified profile boundaries and the shared
suite rejected missing assets, broken references, secrets and mismatches.
WinLua.Build also exercised its own source artifact without a Web dependency.
W10.2 remains open for transitive provenance and license reconciliation.
W10.4 has a working local XMake task. Shared-tool integration and publication
beside the final release artifacts are pending.

**Done when** a clean sample build produces both validated inventories,
the local password profile identifies its password library and algorithm,
and a second WinLua project can use the tooling without importing WinLua.Web.

### W11 · Distribution

- [ ] **W11.1 · Platform qualification** (after W4, R01). Run native smoke,
  router and streaming checks on Windows x64, Windows ARM64, Linux and macOS
  where available. Record unsupported and cross-build-only targets explicitly.
  Qualify optional providers separately.
- [ ] **W11.2 · Xrepo and scaffolding** (after W3, W4, W10, W11.1, R01, R12).
  Package `winlua.web`, provide a minimal site generator and document the
  XMake run and test workflow. Include license review and required notices.
  **Done when** a clean consumer can install a pinned package, scaffold a
  site, render a page, run tests and verify the release evidence. Publish
  the optional chat example only after W9 and its own W10 checks.

## Later work · Independent choices

| Task | Depends on | Completion check |
| --- | --- | --- |
| W12 · PostgreSQL | W6, W8 | Two server processes pass the same ownership, retry and migration tests with a bounded pool. |
| W13 · Redis sessions | W7 | Login on one instance works on another. Logout, TTL, revoke-all and outage behavior pass the session suite. |
| W14 · Memcached feasibility | W7 | Demonstrate safe eviction, expiry and revoke-all semantics before adopting an adapter. |
| W15 · OpenID Connect | W7 | Verify Google or Microsoft sign-in, explicit linking and rejection of mismatched identities with a test provider first. |
| W16 · Passkeys | W7 | Add, recover and remove a credential without losing account ownership or history. |
| W17 · WebSockets and proxy deployment | W4, W7 | Check bidirectional cancellation, trusted proxy configuration, HTTPS cookies and direct loopback use. |
| W18 · Developer tools | W3, W6 | Evaluate form generation, validation, optional ORM and development reload against a small CRUD site. |
| W19 · LuaJIT | W11.1 | Record compatibility and concurrency results separately from Lua 5.5.1. |

## Proposed work · Interactive Lua Pages

These milestones extend W3 and W8. W10 and W11 retain their existing
release priorities. See the [architecture proposal](docs/WEB-ARCHITECTURE.md)
for the sidebar example and [session prompt](docs/IMPLEMENTATION-PROMPT.md)
for the division of work. See the [local trial results](docs/VALIDATION.md#interactive-sidebar-trial)
for the W20–W22 and W27 checks.

### First trial

- [x] **W20 · Lua Pages 2 foundations** (W3, R03). Preserve Lua blocks,
  escaped text, parameterized includes and cached compilation. Map errors
  to the original view and line. Define a narrow way to bind a validated
  conversation ID in a quoted data attribute.
  **Done when** existing views pass unchanged, a shared partial renders
  alone and inside a page, two users share no data, and tests cover UTF-8,
  quotes, invalid IDs, unsupported contexts, include cycles and errors in
  nested views. Client errors reveal no template source.
- [x] **W21 · HTML fragments and optional HTMX** (W3, W4, W7, R11).
  Compare ordinary Fetch and HTMX using the same authenticated HTML
  fragment. Use existing render calls where possible. Review the asset,
  license, version, notices and inventory impact before adoption.
  **Done when** the minimal site needs no extra assets, the enhanced
  example works under the existing CSP, private HTML stays out of history
  snapshots, and tests cover session expiry, ownership, unchanged CSRF
  enforcement and failed or late requests. No JSON endpoint changes format.
- [x] **W22 · Studio sidebar trial** (W8, W20, W21, R09–R10).
  Compare the opt-in sidebar with the existing vanilla JavaScript client
  using the same dataset and deterministic model.
  **Done when** both paths pass empty history, initial reopen, create,
  select, delete, logout during refresh, keyboard focus, title updates,
  streaming, Stop and retry checks. Record requests, transferred bytes,
  warm latency and code complexity. Decide whether to keep, revise or
  drop the trial. Preserve the R09 default pending an explicit decision.

### Follow-up decisions

| Task | Depends on | Completion check |
| --- | --- | --- |
| W23 · Layout inheritance and optional `<wl:...>` tags | W20, W22 findings | Demonstrate defaults and overrides, reject cycles and invalid attributes, and compare generated markup with plain HTML. Coordinate reload with W18. |
| W24 · Vue evaluation | W22 findings | Compare a settings panel with linked inputs and undo against vanilla JavaScript. Document CSP, build cost and DOM ownership. Keep Vue optional. |
| W25 · Live status updates | W4, concrete use case | Compare polling and SSE under reconnect, overload and disconnect. Use W17 for bidirectional needs. Verify that existing reply streaming remains independent. |
| W26 · Browser Lua feasibility | Separate research decision | Compare Fengari and WebAssembly for an offline console, including WinLua4 compatibility, browser bindings, isolation, size and startup. Record a recommendation before proposing runtime changes. |

### W27 · Functional Lua Components

Depends on W3 and R03. Coordinate with W20 for diagnostics and W22 for
the Studio example. The [function examples](docs/WEB-ARCHITECTURE.md#functional-lua-components)
use existing Lua Pages syntax and can be tested independently of HTMX.

- [x] **W27.1 · Compatibility.** Test local functions containing markup,
  repeated calls in a loop and functions returning HTML strings. Verify
  escaped text and deliberate raw output with separate expected results.
- [x] **W27.2 · Composition.** Exercise nested callbacks, required body
  slots, optional named headings and default content. Check output order,
  missing required inputs and diagnostics for errors inside callbacks.
- [x] **W27.3 · Reusable library.** Register trusted component views and
  document explicit inputs and slot contracts. Reuse a panel in two Studio
  views. Check that independent renders never share callbacks or user data.
- [x] **W27.4 · Integration.** Render a component in a full page and as an
  authenticated fragment. Compare the component markup with identical
  data. Test empty lists, UTF-8 and HTML-like titles. Confirm that dynamic
  text is escaped exactly once and the existing JSON routes still work.

**Done when** the examples run as compatibility tests, Studio demonstrates
reuse, and the component guide explains when to use direct rendering,
escaped return values, trusted raw output and named slots. Record any
proposed WinLua4 extension separately for approval.
