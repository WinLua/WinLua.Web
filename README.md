# WinLua.Web

**A Lua web framework for server-rendered pages, JSON APIs and live streams.**

WinLua.Web lets you define routes in Lua, put application logic in separate
scripts and render HTML with Lua Pages. A single process serves the site
using [lua-http](https://github.com/daurnimator/lua-http) for HTTP and cqueues-n
for asynchronous networking. The first language target is Lua 5.5.1.

**Status** · Local prototype on macOS ARM64. W1–W9 have passed the
[local checks](docs/VALIDATION.md). Packaging and public deployment are open.

[Run the sample site and chat](docs/LOCAL.md) · [HTTP transport](docs/TRANSPORT.md)

[Requirements and acceptance criteria](REQUIREMENTS.md) · [Implementation checklist](ROADMAP.md) · [CycloneDX release tooling](ROADMAP.md#w10--cyclonedx-sbom-and-cbom)

## A page in three files

With the store and authentication middleware provided by the application, imagine opening `/chat/42`. The router extracts the conversation ID, middleware
checks the session, and the controller asks for a conversation owned by the
current user. The template receives only the fields it needs.

**`routes.lua`**

```lua
local chat = require("controllers.chat")

return function(app, auth)
    app:get("/chat/:id", auth.required, chat.open)
end
```

**`controllers/chat.lua`**

```lua
local chat = {}

function chat.open(ctx)
    local thread = ctx.services.store:get(ctx.user.id, ctx.params.id)
    if not thread then
        return ctx:error(404)
    end

    return ctx:render("chat.lp", {
        title = thread.title,
        messages = thread.messages
    })
end

return chat
```

**`views/chat.lp`**

```html
<h1><?= title ?></h1>
<?lua for _, message in ipairs(messages) do ?>
  <p><strong><?= message.role ?></strong> <?= message.content ?></p>
<?lua end ?>
```

The server runs trusted Lua templates and escapes text printed with `<?= ... ?>`.
The browser receives HTML. A small JavaScript module can submit a new message,
append streamed text and stop an active reply. Ordinary pages should work
without a JavaScript build step.

## How the pieces fit

```mermaid
flowchart TD
    Browser["Browser"] --> HTTP["lua-http on cqueues-n"]
    HTTP --> Routes["Router and middleware"]
    Routes --> Public["Public assets"]
    Routes --> Controllers["Lua controllers"]
    Controllers --> Pages["Lua Pages and layouts"]
    Controllers --> API["JSON and streaming responses"]
    Controllers --> Services["Application services"]
    Routes --> Sessions["Session store"]
    Services --> Identity["Sign-in providers"]
    Services --> Data["Storage adapters"]
    Services --> Model["Optional Torch-N inference"]
```

Routes map URLs to registered handlers. Only files under `public/` are eligible
for direct download. Each request gets its own context, even when another
coroutine is serving the same route.

| Application directory | Responsibility |
| --- | --- |
| `server.lua`, `config.lua`, `xmake.lua` | Bootstrap, configuration, build and run tasks |
| `routes.lua`, `controllers/` | HTTP methods, URL patterns and request handlers |
| `middleware/` | Request logging, authentication and request protection |
| `models/`, `services/` | Domain data, storage operations and application logic |
| `views/` | Trusted Lua Pages, layouts and reusable components |
| `public/` | CSS, JavaScript, images and other downloadable assets |
| `tests/` | Route, adapter and end-to-end checks |

## Start small, change one component at a time

| Component | First implementation | Later options |
| --- | --- | --- |
| Persistent data | SQLite on one host | PostgreSQL for shared deployments |
| Login sessions | In-process memory | Redis, possible Memcached adapter |
| Sign-in | Local accounts and passwords | OpenID Connect providers such as Google or Microsoft, then passkeys |
| Serving | Local HTTP/1.1 | Optional reverse proxy with TLS, WebSockets |
| Tooling | XMake build, run and test | Xrepo package and application generator |

A restart ends in-memory sessions. Users can sign back in and reopen their
saved conversations. The database, login session and active model generation
each have a different lifetime.

## First reference application

The [chat example](examples/chat/server.lua) is a private, multi-user application
using [Torch-N](https://github.com/WinLua/Torch-N). It exercises login,
saved conversations, streamed replies, cancellation and concurrent users.
The core framework must also serve a simple site on a machine with no model,
GPU or inference library installed.

The [OpenCode example](docs/OPENCODE.md) uses the same framework and Torch-N
generation scheduler through a local OpenAI-compatible API.
The [remote gateway](docs/REMOTE.md) serves browser chat and OpenCode
through Caddy HTTPS with a shared scheduler, per-user keys and API usage.
The [mixed-load jig](tests/load_jig/README.md) runs SQLite, large JSON requests,
and two Studio instances in one local Web process.

WinLua.Web is an independent implementation. [Sailor](https://github.com/sailorproject/sailor)
and Lua Pages are design references. The framework has no OpenResty or Nginx
prerequisite. Third-party components must pass the review in the
[roadmap](ROADMAP.md) before adoption.

**Next step** · W10 covers the shared WinLua CycloneDX inventory tools.
