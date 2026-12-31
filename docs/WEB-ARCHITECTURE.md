# WinLua.Web · Interactive pages with Lua

[Roadmap](../ROADMAP.md) · [Requirements](../REQUIREMENTS.md) · [Three-worker session prompt](IMPLEMENTATION-PROMPT.md)

**Proposed direction.** Keep application state, authorization and ordinary
page rendering in WinLua4. Let the browser handle interactions that need an
immediate response. Try HTMX on one Studio feature before choosing a library
for wider use. The proposal leaves the current defaults in place.

## Where should a change happen?

| User action | Proposed owner | Response |
| --- | --- | --- |
| Visit a page or submit a conventional form | Lua controller and Lua Pages | Full HTML page or redirect |
| Refresh saved conversations | Authenticated Lua controller and a shared view | HTML fragment for the sidebar |
| Type, toggle a drawer or change theme | Browser | Local update with no network request |
| Send a prompt or stop a reply | Existing Studio Fetch client and chat service | Streamed text and a separate cancellation request |
| Call the model from another application | Existing API controller | JSON or the existing OpenAI-compatible stream |
| Edit several interdependent model settings | Evaluate an isolated Vue component | Local draft state and explicit submission to Lua |

AJAX describes how the browser makes a request. The design decision is
whether Lua returns finished HTML or the browser builds the interface from
data. Use HTML when the same view can serve both a page and a partial update.
Keep JSON for other clients and browser features that need structured data.

## What exists today

The [gateway](../examples/remote/server.lua) runs the chat application and
API over lua-http with cqueues-n. The [chat app](../examples/chat/app.lua)
registers one Lua Page for `/`. The [browser client](../examples/chat/public/chat.js)
fetches JSON, builds the sidebar, opens conversations and reads streamed text.
The [controller](../examples/chat/controller.lua) checks ownership and
handles generation, retries and Stop.

[Lua Pages](../lua/web/views.lua) already compiles registered templates,
creates a fresh environment for each render and supports parameterized
includes. An include can compose a layout today. Expressions in HTML text
are escaped. The [view tests](../tests/views.lua) deliberately reject
expressions inside opening tags. A registered partial can already be sent
with `ctx:render()`. No new response type is necessary for a fragment.

### Server-side Lua blocks work today

A controller can pass `chats` to this view. The Lua blocks share local
variables within the render. The browser receives only the generated HTML.

```html
<?lua local count = #chats ?>
<?lua if count == 0 then ?>
  <p>No saved conversations yet.</p>
<?lua else ?>
  <p>Saved conversations (<?= count ?>)</p>
  <?lua for _, chat in ipairs(chats) do ?>
    <p><?= chat.title ?></p>
  <?lua end ?>
<?lua end ?>
```

The renderer supplies `ipairs`, `pairs`, `tostring` and `include` alongside
the data provided by the controller. Keep database access and authorization
in controllers and services. This example demonstrates existing text output.
The proposed sidebar below also needs a way to bind a conversation ID.

## Functional Lua components

Use ordinary Lua functions to build pieces of a page. These examples work
with the current renderer. W27 covers documenting and testing the conventions
for sharing them across pages and fragments.

### A function that writes HTML

Open a function inside a Lua block, write markup, then close the function
in another block. The markup runs each time the function is called. Values
printed with `<?= ... ?>` are escaped as HTML text.

```html
<?lua local function chatRow(chat) ?>
  <li class="conversation"><?= chat.title ?></li>
<?lua end ?>

<ul>
  <?lua for _, chat in ipairs(chats) do ?>
    <?lua chatRow(chat) ?>
  <?lua end ?>
</ul>
```

Call `chatRow(chat)` as a statement. It writes directly into the current
render buffer and has no return value. Keeping markup in the page makes
the escaping of each dynamic value visible.

### A function that returns an HTML string

When a function returns a string, the caller decides how to display it.
This example prints the literal tags inside the first paragraph, then
renders a heading.

```html
<?lua
    local function greeting()
        return "<h2>Welcome</h2>"
    end
?>
<p><?= greeting() ?></p>
<?lua emit(greeting()) ?>
```

The current compiler exposes `emit` to the template. It appends bytes
without escaping or checking the HTML. Reserve it for trusted markup such
as the fixed string above. Never concatenate a title, prompt or model reply
into raw output. Prefer the first pattern for components that display data.

### Nested components, named slots and defaults

A slot is a place where the caller can supply content. Here `panel` takes
a table of named Lua callbacks. Both calls supply a body. Only the first
overrides the default heading. The callbacks write into the same buffer,
so nested content appears where the component calls each function.

```html
<?lua local function panel(slots) ?>
  <section class="panel">
    <h2>
      <?lua if slots.heading then slots.heading() else ?>
        Saved conversations
      <?lua end ?>
    </h2>
    <?lua slots.body() ?>
  </section>
<?lua end ?>

<?lua local function summary() ?>
  <p>Conversations (<?= #chats ?>)</p>
<?lua end ?>

<?lua panel({
    heading = function() ?><?= username ?><?lua end,
    body = summary
}) ?>
<?lua panel({body = summary}) ?>
```

### Sharing a component library

Group trusted views under `components/` and register them in the
application's existing `views` table. For example, save the `panel`
definition above in `components/panel.lp` and end that file with
`<?lua panel(slots) ?>`. A parent view can then supply the callbacks.

```html
<?lua local function recent() ?>
  <?lua for _, chat in ipairs(chats) do ?>
    <p><?= chat.title ?></p>
  <?lua end ?>
<?lua end ?>
<?lua include("components/panel.lp", {slots = {body = recent}}) ?>
```

Each include gets its own environment. Local functions stay inside the
view that defines them. Pass callbacks explicitly when crossing that
boundary. A callback can close over the parent view's data, so never cache
one across requests. Cache compiled templates only.

For W27, use an application-owned list of registered component names and
document each component's inputs, required slots and defaults. Test the
same component through a parent view and a direct fragment render. If
several tools need a shared WinLua4 registration helper, propose it separately
with a concrete example of the duplication it removes.

## First experiment · Saved conversations

Compare the current sidebar with an opt-in server-rendered version. Leave
the vanilla JavaScript example available as required by R09. Keep the
minimal site independent of browser libraries and JavaScript build tools.

1. Register a trusted `components/chat-list.lp` view. Use the same view
   for a full page include and for a fragment response. Pass only the fields
   that the sidebar displays or uses for navigation.
2. Add a separate authenticated `GET /ui/chats` route. Keep
   `GET /api/chats` and the rest of the public API unchanged. The server
   derives the owner from the session. A fragment request gets the same
   authorization and cache policy as a full page.
3. Use [HTMX](https://htmx.org/docs/) to replace the contents of
   `#chat-list`. Keep the surrounding navigation element and its accessible
   name. Delegate clicks from that stable element to the existing open-chat
   logic. Preserve active selection, keyboard focus and the empty state.
4. Keep one source of sidebar data per refresh. Today login and session
   restoration both read `chats[0]`, and refresh updates the active title.
   In the trial, obtain the first ID and selected title from the rendered
   list. Avoid a second JSON request for the same list.
5. Discard responses after logout, session changes or superseding navigation.
   On expiry, clear private UI and show login. Keep the composer and active
   reply outside the region HTMX can replace.

The following **proposed** route uses existing framework calls. It assumes
the application has registered the named view and supplied its dependencies.

```lua
app:get("/ui/chats", auth.required, function(ctx)
    local items = {}
    for i, chat in ipairs(store:list(ctx.user.id)) do
        items[i] = { id = chat.id, title = chat.title }
    end
    return ctx:render("components/chat-list.lp", { chats = items })
end)
```

The trial can start with ordinary HTML attributes. This example shows the
manual refresh action. The integration must also cover automatic refreshes
after login, creation, deletion and reply completion.

```html
<button type="button" hx-get="/ui/chats" hx-target="#chat-list"
        hx-swap="innerHTML">Refresh conversations</button>
<nav id="chat-list" aria-label="Saved conversations"></nav>
```

Compare request count, bytes transferred including the library on first
load, warm refresh latency and the amount of application code needed to
coordinate updates. Use identical saved chats and a deterministic model.
Keep plain Fetch if the trial duplicates state or adds more coordination
than it removes. A separate Fetch request for HTML can help distinguish the
benefit of server rendering from the benefit of HTMX.

## Lua Pages 2

Start with the smallest change needed by the sidebar. Keep existing
`<?lua ... ?>`, `<?= ... ?>` and `include(name, values)` behavior.

| Capability | Proposed contract |
| --- | --- |
| Diagnostics | Report the original template name, line and include chain to the developer. Keep source and request data out of client errors. |
| Component inputs | Give components explicit inputs and isolate render state. Render the same registered view independently or inside a parent. |
| Attributes | Begin with a typed helper for a quoted `data-chat-id` on a button. Validate the ID against the application's actual ID format and escape the value. Keep existing unrestricted attribute expressions rejected. |
| Links | Later, build local URLs from registered routes and encoded parameters. Keep URL validation separate from HTML escaping. |
| Layout inheritance | Add named blocks with defaults and explicit overrides. Diagnose unknown blocks, duplicate definitions and inheritance cycles. |
| Development reload | Under W18, recompile affected views and their dependents together. Keep the last working set on compilation failure. Production uses cached compiled views. |

Only trusted application templates may contain Lua. Do not derive template
names from requests. Treat titles, messages and model output as text. Keep
dynamic event handlers, inline script, style and arbitrary attribute names
out of the interpolation API.

### Optional declarative tags

First establish the behavior with plain HTML. If repeated markup warrants
a shorthand, compile a small set of trusted tags into ordinary HTML on the
server. For example, this **illustrative syntax** could produce the refresh
button above.

```html
<wl:button get="/ui/chats" target="#chat-list" swap="innerHTML">
    Refresh conversations
</wl:button>
```

Specify the allowed attributes and their types before implementing each
tag. Reject conflicting actions and unknown attributes at compile time.
Preserve source locations. A page using ordinary HTML must remain usable
without enabling the tag compiler. Avoid adding a second expression language
or a custom browser runtime.

## Browser libraries and transport

- **HTMX.** Evaluate a pinned, locally served asset under R11. Keep the
  current [content security policy](../lua/web/init.lua). Disable expression
  evaluation, script processing in swaps, injected indicator styles and
  history snapshots of private pages. Restrict requests to the same origin.
  Retain server-side origin and CSRF checks for all mutations. See the
  [HTMX configuration reference](https://htmx.org/docs/#config).
- **Vue.** Consider a precompiled, locally served component for a settings
  panel with linked controls, dirty state and undo. Give it exclusive control
  of one DOM subtree. Keep server validation authoritative. Vue supports
  [incremental adoption](https://vuejs.org/guide/extras/ways-of-using-vue.html).
  Its [browser template compiler](https://github.com/vuejs/core/blob/main/packages/vue/src/index.ts)
  uses dynamic code generation. Preserve the current CSP and keep optional
  build tools outside the minimal site.
- **Fetch, SSE and WebSockets.** Keep the current streamed POST and explicit
  Stop request. Consider server-sent events for one-way status feeds. Define
  reconnection, event IDs, queue limits and disconnect handling before adding
  a feed. Revisit W17 for a concrete two-way interaction. Preserve timeouts,
  backpressure, UTF-8 decoding and independent cancellation on lua-http and
  cqueues-n.
- **Browser Lua.** Treat an offline Lua console or shared computation as a
  separate WinLua4 research question. [Fengari](https://github.com/fengari-lua/fengari)
  implements a Lua VM in JavaScript. [Wasmoon](https://github.com/ceifa/wasmoon)
  compiles Lua to WebAssembly and bridges JavaScript. Compare compatibility,
  download size, startup time, isolation and [browser API access](https://developer.mozilla.org/en-US/docs/WebAssembly/Guides/Concepts)
  before proposing any runtime work.

## Decision after the trial

Record the results beside the W21 and W22 acceptance checks. Recommend
adoption, revision or retaining the existing client. Any change to the R09
default, new dependency, WinLua4 extension or broader Studio migration
requires a separate decision. The trial does not commit the project to Vue,
WebSockets, a tag compiler or a browser Lua runtime.
