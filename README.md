# WinLua.Web

**A Lua web framework for server-rendered pages, JSON APIs and live streams.**

WinLua.Web will let you define routes in Lua, put application logic in separate
scripts and render HTML with Lua Pages. A single process will serve the site
using [lua-http](https://github.com/daurnimator/lua-http) for HTTP and cqueues-n
for asynchronous networking. The first language target is Lua 5.5.1.

**Status** · Design stage. This repository contains the specification and work
plan. The examples below describe the proposed API. There is no installable
package yet.

[Requirements and acceptance criteria](REQUIREMENTS.md) · [Implementation checklist](ROADMAP.md) · [CycloneDX release tooling](ROADMAP.md#w10--cyclonedx-sbom-and-cbom)

## A page in three files

Imagine opening `/chat/42`. The router extracts the conversation ID, middleware
checks the session, and the controller asks for a conversation owned by the
current user. The template receives only the fields it needs.

**`routes.lua`**

```lua
local chat = require("controllers.chat")

return function(app)
    app:get("/chat/:id", app.authenticated, chat.open)
end
```

**`controllers/chat.lua`**

```lua
local chat = {}

function chat.open(ctx)
    local thread = ctx.services.conversations:get(ctx.user.id, ctx.params.id)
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
  <p><strong><?= message.role ?></strong> <?= message.text ?></p>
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

A restart will end in-memory sessions. Users can sign back in and reopen their
saved conversations. The database, login session and active model generation
each have a different lifetime.

## First reference application

The first end-to-end example will be a private, multi-user chat application
using [Torch-N](https://github.com/WinLua/Torch-N). It will exercise login,
saved conversations, streamed replies, cancellation and concurrent users.
The core framework must also serve a simple site on a machine with no model,
GPU or inference library installed.

WinLua.Web is an independent implementation. [Sailor](https://github.com/sailorproject/sailor)
and Lua Pages are design references. The framework has no OpenResty or Nginx
prerequisite. Third-party components must pass the review in the
[roadmap](ROADMAP.md) before adoption.

**Next step** · W1 proves that a minimal Lua application can serve concurrent
HTTP requests using packaged dependencies under XMake.
