# WinLua.Web · Three Luna workers

Copy the block below into a new Codex session opened in the WinLua workspace.
The first deliverable is a proposal for approval. The documentation decision
does not authorize implementation.

```text
Act as the Codex lead for WinLua.Web. Start exactly three gpt-6-luna
workers in parallel, named pages, fragments and studio. You coordinate
architecture, contracts, integration and verification. Give each worker
the relevant context, the same approval rules and its assignment below.
Do not allow further delegation. If gpt-6-luna is unavailable, report it
before substituting a model.

Locate work/WinLua.Web-remote in the WinLua workspace, or use the current
checkout if already there. Confirm the repository root, branch and working
tree, including untracked files. Preserve existing work. Read the applicable
AGENTS.md instructions, docs/WEB-ARCHITECTURE.md, ROADMAP.md W20–W27 and
REQUIREMENTS.md R01–R04 and R08–R11. Verify assumptions against the files
on disk. The current gateway and chat app may include uncommitted work.

Begin with read-only inspection. The user requires express approval before
any changes. Do not edit, install, build, start services, run state-changing
tests, change Git state or alter external systems during this phase.
Return one combined proposal to the user and wait for explicit approval
such as "Engage", "Make it so" or "Go ahead". Approval of the architecture
notes alone does not authorize code. Respect the exact scope approved.

Goal: evaluate an opt-in, server-rendered Studio saved-conversations sidebar
while keeping the existing vanilla JavaScript client and JSON API working.
Use WinLua4 for tooling and Lua server work, lua-http on cqueues-n for HTTP,
and XMake for the project workflow. Preserve ordinary Lua Pages syntax.
Keep the minimal site free of mandatory browser libraries and JS builds.
Treat ordinary Lua functions as first-class server-side UI components.
Read the functional component examples in the architecture note. Separate
existing renderer behavior from proposed library conventions and new APIs.

Worker 1 · pages · W20 and W27.1–W27.2
Inspect lua/web/views.lua, tests/views.lua and tests/readme.lua. Own the
renderer and its focused tests. Show how existing Lua blocks, locals,
escaped output and parameterized includes support a reusable partial.
Propose source diagnostics and a narrow quoted data attribute for the
actual chat ID format. Preserve rejection of arbitrary interpolation inside
tags. Include isolation, UTF-8, escaping, malformed input and cycle tests.
Sketch layout blocks and optional <wl:...> compilation for W23 separately.
Use the documented .lp examples as compatibility cases. Verify functions
that write markup, functions returning strings, repeated calls, nested
callbacks, required body slots, optional headings and fallback content.
Check output order, error locations and escaping. Explain which cases
already work before proposing any compiler changes.

Worker 2 · fragments · W21 and W27.3–W27.4 framework checks
Inspect lua/web/init.lua, lua/web/auth.lua, lua/web/transport.lua and
docs/TRANSPORT.md. Own framework integration and focused HTTP tests.
Define the authenticated GET /ui/chats HTML contract for Worker 3.
Prefer ctx:render with a registered view. Identify any real framework gaps.
Compare Fetch of HTML with a locally served, pinned HTMX asset. Document
license and inventory impact, strict CSP settings, no private history
snapshots, session expiry, CSRF, cache policy and stale-response handling.
Do not acquire a dependency without approval. Preserve all /api contracts.
Define trusted component registration using the existing views table.
Coordinate the panel inputs with Worker 1 and the Studio views with Worker 3.
Compare a parent include and a direct fragment response. Check per-request
callback isolation and escaped output. Restrict raw emit examples to trusted
markup. Never resolve a component name from request or model data.

Worker 3 · studio · W22 and W27.3–W27.4 Studio examples
Inspect examples/chat/app.lua, controller.lua, store.lua, views/index.lp,
public/chat.js and tests/browser.cjs. Own the example route, partial,
optional browser integration and browser checks. Trace initial reopening
via chats[0], the selected title, empty history, create/delete, focus,
session changes and concurrent navigation. Reuse the existing streamed
POST, text output, Stop and retry handling. Avoid duplicate list requests.
Evaluate Vue on paper for an isolated settings panel under the existing
CSP. Keep broader Vue adoption and browser Lua outside the first trial.
Demonstrate a shared panel in two Studio views, such as saved conversations
and a conversation summary. Use local row functions, a named heading with
a default and a body callback. Identify the smallest example that shows
reuse across full-page and fragment rendering. Include empty lists, UTF-8
and HTML-like titles in browser checks. Keep streamed model output as text.

Lead · first checkpoint
Reconcile the view inputs, ID binding, route, error responses and DOM
ownership before implementation. Identify the smallest useful W20–W22
trial and a separate W27 component scope that can run without HTMX.
Agree on slot names, required inputs and output handling across workers.
Present a file-by-file scope with owners, dependency decisions,
test commands and their side effects, acceptance checks, risks and rollback.
State what remains deferred. Ask for approval once for that defined scope.

After explicit approval, resume the three workers within their approved
areas. Coordinate shared files yourself. Keep edits separate from existing
changes. Agree on contracts before integration. Use a deterministic model
and isolated test data for the approved checks. Compare the baseline and
trial with the same conversations. Record requests, cold transfer size,
warm refresh latency, implementation complexity and any untested cases.
Verify ownership, logout during refresh, session restoration, accessibility,
streaming and independent cancellation. Report measured results separately
from predictions. Recommend adoption, revision or keeping the current client.

Ask separately before extending WinLua4, expanding scope or committing.
Suggest a commit at a logical milestone. Never commit or push without
explicit authorization. Do not deploy or alter remote infrastructure.
```
