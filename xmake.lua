set_project("WinLua.Web")
set_languages("cxx20")
add_rules("mode.debug", "mode.release")

-- The core is Lua only. Native storage is an opt-in target for stateful sites.
target("web_native")
    set_kind("shared")
    set_default(false)
    set_filename(is_plat("windows") and "web_native.dll" or "web_native.so")
    set_targetdir("build/modules")
    add_files("native/web_native.cpp")
    add_includedirs(os.getenv("WEB_LUA_INCLUDE") or "/usr/include/lua5.5")
    for _, prefix in ipairs({"WEB_SODIUM_PREFIX", "WEB_SQLITE_PREFIX"}) do
        local root = os.getenv(prefix)
        if root then
            add_includedirs(path.join(root, "include"))
            add_linkdirs(path.join(root, "lib"))
        end
    end
    add_links("sqlite3", "sodium")
    if is_plat("macosx") then
        add_shflags("-Wl,-undefined,dynamic_lookup", {force = true})
    elseif is_plat("windows") then
        add_links("lua55")
    else
        add_syslinks("pthread")
    end
target_end()

for name, script in pairs({
    site = "examples/site/server.lua",
    chat = "examples/chat/server.lua",
    account = "examples/chat/account.lua",
    checks = "tests/run.lua"
}) do
    target(name)
        set_kind("phony")
        set_default(false)
        if name ~= "site" then add_deps("web_native") end
        on_run(function (target)
            import("core.base.option")
            local args = {"bootstrap.lua", script}
            table.join2(args, option.get("arguments") or {})
            local runtime = os.getenv("WEB_LUA") or "lua"
            if target:name() == "chat" and args[3] == "gguf" then
                runtime = assert(os.getenv("WEB_THLUA"), "Set WEB_THLUA to the Torch-N executable")
            end
            os.execv(runtime, args, {curdir = os.projectdir()})
        end)
    target_end()
end

-- Local evidence only. Publishing and third-party redistribution are separate.
task("w10")
    set_menu {usage="xmake w10 --out=DIR", description="Build and verify three local CycloneDX inventory pairs",
        options={{nil,"out","kv",nil,"New output directory"}}}
    on_run(function()
        local option=import("core.base.option")
        local out=path.absolute(assert(option.get("out"),"Pass --out=DIR"))
        assert(not os.exists(out),"Choose a new output directory")
        local root=os.projectdir()
        os.vrunv(os.programfile(),{"build","web_native"},{curdir=root})
        os.execv(os.programfile(),{"lua",path.join(root,"release/w10.lua"),root,out},{curdir=root})
    end)
task_end()
