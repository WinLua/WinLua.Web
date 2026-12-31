-- Run from the project root. Keep all dependency directories explicit.
assert(_VERSION == "Lua 5.5", "WinLua.Web requires Lua 5.5")
local root = os.getenv("WEB_CQUEUES_ROOT")
local cqueues = assert(os.getenv("WEB_CQUEUES_LUA") or (root and root .. "/src/lua"),
    "Set WEB_CQUEUES_LUA or WEB_CQUEUES_ROOT")
local build = assert(os.getenv("WEB_CQUEUES_BUILD"), "Set WEB_CQUEUES_BUILD")
local rocks = assert(os.getenv("WEB_HTTP_ROCKS"), "Set WEB_HTTP_ROCKS")
local http = assert(os.getenv("WEB_HTTP_ROOT") or (root and root .. "/deps/lua-http"),
    "Set WEB_HTTP_ROOT or WEB_CQUEUES_ROOT")
local suffix = package.config:sub(1,1) == "\\" and ".dll" or ".so"
package.path = table.concat({
    "lua/?.lua", "lua/?/init.lua", cqueues .. "/?.lua", http .. "/?.lua",
    rocks .. "/share/lua/5.5/?.lua", rocks .. "/share/lua/5.5/?/init.lua", package.path
}, ";")
package.cpath = table.concat({
    "build/modules/?" .. suffix, build .. "/?" .. suffix,
    rocks .. "/lib/lua/5.5/?" .. suffix, package.cpath
}, ";")
local entry = assert(table.remove(arg, 1), "Missing Lua entry point")
arg[0] = entry
return assert(loadfile(entry, "t"))(table.unpack(arg))
