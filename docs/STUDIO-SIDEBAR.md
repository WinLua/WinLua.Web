# Studio sidebar trial

The default Studio page at `/` retains the vanilla JavaScript and JSON API.
For a local trial, set `WEB_CHAT_SIDEBAR_TRIAL=1` before starting the chat
server. Sign in at `/` and choose the HTML Fetch or HTMX link. The links open
`/ui/studio?sidebar=fetch` or `/ui/studio?sidebar=htmx`. The remote app
factory remains unchanged unless its caller explicitly passes the trial option.

The authenticated page and `GET /ui/chats` use
`components/chat-list.lp` with a list of owner-scoped IDs and titles.
The server verifies the session again after retrieving the list. Responses use
the framework's no-store and CSP defaults. Each button binds a validated
32-character lowercase hexadecimal ID. Titles are escaped as HTML text.
The sidebar navigation remains in place while its contents are replaced.
The client restores selection and keyboard focus and ignores stale responses
after navigation, another refresh or logout. The existing streamed message,
Stop, retry, model selection and JSON routes remain in use.

The page uses `components/panel.lp` for its sidebar and workspace summary.
The panel requires a body callback and accepts an optional heading callback,
which defaults to “Saved conversations”. Callbacks belong to the current
render only. The summary supplies both callbacks. The same list partial is
included in the page and rendered independently by the fragment route.

HTMX 2.0.11 is served locally from the pinned vendor directory with its
license. The client disables evaluation, script processing, indicator styles
and history snapshots and restricts requests to the same origin. If HTMX is
unavailable the trial uses Fetch for the same HTML. The private page disables
HTMX history snapshots in markup as well. Initial content remains hidden until
the current session is verified. A page restored from the back/forward cache
reloads after private UI has been cleared.

## Checks and measurements

Run the existing optional Playwright check from the project root with the
WinLua4 runtime and dependency environment configured.

```sh
WEB_LUA=/path/to/winlua4/lua node tests/browser.cjs
```

The test starts a loopback server with a disposable database and fake model,
then stops it and removes its temporary directory. It tests the baseline and
both trial modes using fresh browser contexts. It prints cold transfer sizes
from browser performance entries, request counts and 15 warm refresh
latencies and their median for the same saved conversations. Browser timing includes local
scheduling and is not a production latency estimate. Transfer sizes include
response overhead reported by the browser. The trial adds one authenticated
HTML route, a full-page route, three small templates and a shared adapter;
HTMX adds the pinned asset and configuration. Compare source size with
`wc -l examples/chat/app.lua examples/chat/public/chat.js examples/chat/views/components/*.lp`
when reviewing implementation complexity.

## Vue evaluation

A bounded candidate is a model-settings panel with linked controls, a local
draft, dirty indication, Undo and explicit Save. Vue could own that panel's
subtree exclusively. Lua would validate and persist the submitted settings
with the existing authenticated mutation and CSRF checks. The rest of Studio
would retain its present DOM ownership and streaming transport.

A runtime-only, locally served precompiled component can avoid browser
runtime compilation and dynamic evaluation under the current CSP. It adds
a build and asset maintenance process, license review and initial transfer
cost. A compiler-enabled browser build would require a CSP review. Compare
the panel with a small vanilla implementation before proposing adoption.
No Vue dependency, build step or browser Lua runtime is included in this trial.
