# Lua Pages and functional components

Register trusted template sources in the application's views table. A
controller renders a registered name with ctx:render(name, values). Never
derive the name or template source from a request or stored content.
Compiled templates are cached. Each render has its own environment and
output buffer.

## Text and includes

`<?lua ... ?>` executes trusted Lua. `<?= expression ?>` escapes HTML text,
including quotes and ampersands. Lua locals remain in scope across blocks.

```html
<?lua for _, chat in ipairs(chats) do ?>
  <p><?= chat.title ?></p>
<?lua end ?>
<?lua include("components/footer.lp", {username = username}) ?>
```

An include receives the supplied values in a fresh environment. Without
values it inherits the including view's inputs. Pass callbacks explicitly
when they need to write into the current render. Includes resolve only
registered names and cycles fail. Do not cache callbacks across requests.

## Conversation ID binding

The following exact attribute shape is supported on a button.

```html
<button data-chat-id="<?chat-id chat.id ?>"><?= chat.title ?></button>
```

The directive occupies the entire double-quoted attribute. The value must
be a string of 32 lowercase hexadecimal characters, matching IDs produced
by the chat store. The renderer validates and escapes it. Other attribute
interpolation, including href, event handlers, styles and arbitrary names,
is rejected. Use ordinary static markup for other attributes on surrounding
elements. The server must still authorize every operation on the ID.

## Functions and slots

A local function can write markup each time it is called. Its text
expressions are escaped normally. A function returning a string produces
escaped text when called through `<?= ... ?>`. `emit(value)` appends raw
output and is reserved for trusted markup, such as a fixed string. Never
concatenate user content into raw output.

A reusable registered panel can require a body callback and accept an
optional heading callback.

```html
<?lua assert(slots and type(slots.body) == "function", "panel requires body") ?>
<section>
  <h2><?lua if slots.heading then slots.heading() else ?>Saved conversations<?lua end ?></h2>
  <?lua slots.body() ?>
</section>
```

A parent passes the callbacks explicitly.

```html
<?lua local function rows() ?>
  <?lua for _, chat in ipairs(chats) do ?><p><?= chat.title ?></p><?lua end ?>
<?lua end ?>
<?lua include("components/panel.lp", {slots = {body = rows}}) ?>
```

Callbacks run in call order and may call other local functions. A heading
callback overrides the default. The same registered component may be
rendered directly with its required inputs or included in a parent.
Functions and data belong to one render. Application code should register
trusted component names and document their inputs and slots.

## Diagnostics

Direct renderer errors identify the view and source line where available.
Runtime failures include the active include chain. The HTTP application
returns a generic server error to clients. Diagnostic messages omit raw
runtime error values and template source. View names are trusted application
identifiers.

## Future design

Layout inheritance could use named blocks with defaults and explicit
overrides, rejecting unknown or duplicate blocks and cycles. Ordinary
includes cover current layouts. An optional `<wl:button>` compiler could
translate a fixed set of validated attributes into HTML. Neither feature
is implemented. Development reload would need to recompile dependents
atomically and retain the last working set on failure.

Illustrative layout syntax for discussion, with defaults in the layout and
explicit overrides in the child.

```text
layout:  <main><block name="body">No content</block></main>
child:   <extends name="layout.lp"><block name="body">...</block></extends>
```

An optional tag compiler could translate a fixed tag into ordinary HTML.

```text
<wl:button get="/ui/chats" target="#chat-list" swap="innerHTML">
  Refresh conversations
</wl:button>
```

A compiler would reject unknown attributes, conflicting actions, unknown
blocks, duplicate overrides and inheritance cycles. Plain HTML remains
available without this compiler.
