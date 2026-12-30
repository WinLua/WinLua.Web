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
