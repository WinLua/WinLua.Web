# HTML fragments and functional components

The Studio sidebar trial is opt-in. The existing client and the /api JSON
contracts remain available. The minimal site needs no browser library or
JavaScript build. Lua Pages render on WinLua4, and HTTP remains on lua-http
and cqueues-n.

## Routes and ownership

GET /ui/chats requires a valid session and lists conversations belonging to
ctx.user.id. Request parameters never select an owner or a template. It
renders the registered components/chat-list.lp directly. The opt-in
/ui/studio?sidebar=fetch|htmx page includes that same view. Both receive
chats, an ordered array of {id, title} records. IDs are 32 lowercase hex
characters. The list uses the narrow quoted data-chat-id directive and
escapes titles as text. An empty array produces the empty state.

ctx:render returns HTML with the framework's no-store, nosniff and
same-origin CSP defaults. An expired or absent session receives 401 before
the store is queried. Both UI routes also recheck session validity after
the store lookup, before rendering, to cover expiry or revocation while
the lookup yields. /api/chats retains its JSON array and mutation routes
retain session and CSRF checks. The fragment endpoint is read-only.

The stable navigation element owns delegated selection. Replace only its
contents, leaving the composer and streamed reply outside the swap target.
After login, creation, deletion and reply completion, refresh once through
the selected transport. Use the rendered list for the first ID and selected
title. On logout, expiry or session change, clear private UI and invalidate
pending requests. Discard responses from older sessions or superseded
navigation. Failed requests must not replace a valid list with error text.
Restore keyboard focus when replacing a focused row.
The trial clears the list and messages on pagehide and reloads restored
history entries. Browser back-forward caching is separate from HTMX history.

## Components

Register trusted application-owned names in web.new({views = ...}).
Use a fixed name in the controller and in include; never select a view
from request or model data. The same compiled view can render as a fragment
or inside a parent. Each include gets a separate environment and receives
its inputs explicitly. Cache compiled templates only, never request-bound
callbacks or rendered private HTML.

Ordinary local Lua functions can write markup into the current output
buffer. A reusable panel can accept a required body callback and an
optional heading callback with a fixed default. Call each at its intended
output position. Local row functions keep data escaping in <?= ... ?>.
Strings returned by functions are escaped by default. emit writes raw
bytes and is reserved for trusted fixed markup. Never emit titles, prompts
or model output as HTML.

## Optional HTMX asset

The trial uses locally served HTMX 2.0.11. Fetch of HTML uses the same route
and needs no library. The pinned distribution is Zero-Clause BSD, with
the license retained alongside the asset. Upstream sources are
[the distribution](https://cdn.jsdelivr.net/npm/htmx.org@2.0.11/dist/htmx.min.js)
and [the license](https://raw.githubusercontent.com/bigskysoftware/htmx/v2.0.11/LICENSE).

| File | SHA-256 |
| --- | --- |
| htmx.min.js | d6fdc75f204e6bdefa99b69bf1e6d4ac69b8a364f77929f45c13476b4000f717 |
| LICENSE | d3d2456f76414f2456104660ebd65aff1c04cd7966b942bdabd63f3cdb316a38 |

Script SRI is sha384-2OatzQy1H+Zd/IIrjr1TcuDGqLXeHhbooAyJY1KdQMKnr4LZ22k31GBLdYKHmVjg.
This digest records the pinned bytes for verification. The script element
currently loads the same-origin asset without an integrity attribute.
Keep the asset and license in the optional example only. Exclude both from
the minimal site package and record the asset and license in the release
inventory if distributing the enhanced example. No CDN request is needed
at runtime.

Configure HTMX before processing the page with allowEval = false,
allowScriptTags = false, includeIndicatorStyles = false,
historyEnabled = false and selfRequestsOnly = true. Use external
same-origin initialization under the existing CSP. Avoid private history
snapshots and inline scripts, handlers or styles. Server-side origin and
CSRF enforcement remains authoritative for mutations. Streamed generation
and independent Stop requests continue through the existing Fetch client.
If HTMX is unavailable, the sidebar falls back to Fetch of the HTML route.

## Checks

tests/fragments.lua exercises the real Studio routes with in-memory
accounts, sessions and store data. It checks unauthorized and expired
sessions, owner isolation, escaping, parent/fragment parity, response
headers, JSON compatibility and CSRF enforcement. Browser tests cover
late responses, focus, session transitions and streaming behavior.
The route tests simulate expiry and revocation inside the store callback.
