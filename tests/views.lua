local views=require("web.views")
local render=views({
    layout='<main><?lua include("list") ?></main>',
    list='<?lua for _,item in ipairs(items) do ?><b><?= item ?></b><?lua end ?>',
    cycle='<?lua include("cycle") ?>',
})
assert(render("layout",{items={"<&>", "2"}})=="<main><b>&lt;&amp;&gt;</b><b>2</b></main>")
assert(render("layout",{items={"other"}})=="<main><b>other</b></main>")
assert(not pcall(render,"cycle",{}))
assert(not pcall(render,"../secret",{}))
assert(not pcall(views,{view='<a href="<?= url ?>">x</a>'}))
assert(not pcall(views,{view='<script><?= user ?></script>'}))
assert(not pcall(views,{view='<a title="> <?= x ?>">x</a>'}))
assert(not pcall(views,{view='<script src="/a.js" defer></script><script><?= x ?></script>'}))
local json=require("web.json")
assert(json.encode(json.array({}))=="[]")
assert(json.encode({})=="{}")
print("Lua Pages, isolation, escaping and JSON passed")

local read=require("web_native").resource
assert(not pcall(read,"../README.md"))
assert(not pcall(read,"/etc/hosts"))
assert(read("examples/chat/public/chat.css"):find(".sidebar",1,true))

-- Functional components use ordinary Lua closures and the current output buffer.
local partial='<?lua assert(slots and type(slots.body) == "function", "panel requires body") ?>' ..
    '<section><h2><?lua if slots.heading then slots.heading() else ?>Saved<?lua end ?></h2>' ..
    '<?lua slots.body() ?></section>'
local library=views({
    panel=partial,
    page='<?lua local function row(c) ?><li><?= c ?></li><?lua end ?>' ..
        '<?lua local function body() ?><?lua for _,c in ipairs(chats) do row(c) end ?><?lua end ?>' ..
        '<?lua include("panel", {slots={heading=function() ?><?= username ?><?lua end, body=body}}) ?>',
    strings='<?lua local function greeting() return "<h2>Welcome</h2>" end ?>' ..
        '<p><?= greeting() ?></p><?lua emit(greeting()) ?>',
    nested='<?lua local function inner() ?><b><?= title ?></b><?lua end ?>' ..
        '<?lua local function outer() ?><div><?lua inner() ?></div><?lua end ?>' ..
        '<?lua include("panel", {slots={body=outer}}) ?>',
    ids='<button data-chat-id="<?chat-id chat.id ?>"><?=' .. ' chat.title ?></button>',
    broken='<?lua local function callback() ?>\n<?lua local x = absent.field ?>\n<?lua end ?>' ..
        '<?lua include("panel", {slots={body=callback}}) ?>',
    outer='<?lua include("broken") ?>',
    recursive='<?lua include("other") ?>',
    other='<?lua include("recursive") ?>',
})
assert(library("page",{username="A & B",chats={"雪 <b>", "é &"}}) ==
    "<section><h2>A &amp; B</h2><li>雪 &lt;b&gt;</li><li>é &amp;</li></section>")
assert(library("page",{username="Other",chats={}}) == "<section><h2>Other</h2></section>")
assert(library("nested",{title="<&>"}) == "<section><h2>Saved</h2><div><b>&lt;&amp;&gt;</b></div></section>")
assert(library("strings",{}) == "<p>&lt;h2&gt;Welcome&lt;/h2&gt;</p><h2>Welcome</h2>")
local ok, err=pcall(library,"panel",{})
assert(not ok and err:find("template execution failed",1,true))
ok,err=pcall(library,"outer",{})
assert(not ok and err:find("broken:2",1,true) and err:find("outer -> broken -> panel",1,true),err)
assert(not err:find("absent",1,true))
ok,err=pcall(library,"recursive",{})
assert(not ok and err:find("include cycle",1,true) and err:find("recursive -> other",1,true),err)
local id=string.rep("a1",16)
assert(library("ids",{chat={id=id,title="雪 \"<&"}}) ==
    '<button data-chat-id="'..id..'">雪 &quot;&lt;&amp;</button>')
for _, bad in ipairs({"",string.rep("A",32),string.rep("a",31),string.rep("a",31)..'"',42}) do
    ok,err=pcall(library,"ids",{chat={id=bad}})
    assert(not ok and err:find("ids:1",1,true),err)
end
for _, markup in ipairs({
    '<a data-chat-id="<?chat-id id ?>">x</a>',
    '<div <button data-chat-id="<?chat-id id ?>">x</button>',
    '<!-- <button data-chat-id="<?chat-id id ?>"> -->',
    '<textarea><button data-chat-id="<?chat-id id ?>"></textarea>',
    '<title><button data-chat-id="<?chat-id id ?>"></title>',
    '<iframe><button data-chat-id="<?chat-id id ?>"></iframe>',
    '<plaintext></plaintext><button data-chat-id="<?chat-id id ?>">',
    '<TEXTAREA>text<?lua local x = 1 ?><button data-chat-id="<?chat-id id ?>"></TEXTAREA>',
    '<button data-chat-id=\'<?chat-id id ?>\'>x</button>',
    '<button data-chat-id="prefix<?chat-id id ?>">x</button>',
    '<button data-chat-id="<?chat-id id ?>" data-chat-id="duplicate">x</button>',
    '<button onclick="<?chat-id id ?>">x</button>',
    '<button data-chat-id="<?= id ?>">x</button>',
    '<a href="<?= id ?>">x</a>',
    '<p><?chat-id id ?></p>',
    '<p><?lua unfinished',
}) do
    ok,err=pcall(views,{bad=markup})
    assert(not ok and err:find("bad:1",1,true),err)
end
ok,err=pcall(views,{syntax="<p>\n<?lua local = 1 ?>"})
assert(not ok and err:find("syntax:2",1,true),err)
print("Functional components, diagnostics and chat ID binding passed")

local after=views({view='<!-- comment --><textarea>text</textarea><title>text</title>' ..
    '<button data-chat-id="<?chat-id id ?>">ok</button>'})
assert(after("view",{id=id}):find('data-chat-id="'..id..'"',1,true))
