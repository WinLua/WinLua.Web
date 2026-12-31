set_project("WinLua.Web")
set_version("0.1.0-preview.1")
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
        local lua_libdir = os.getenv("WEB_LUA_LIBDIR")
        if lua_libdir then
            add_linkdirs(lua_libdir)
            add_links("lua55")
        end
        add_syslinks("pthread")
    end
target_end()

for name, script in pairs({
    site = "examples/site/server.lua",
    chat = "examples/chat/server.lua",
    account = "examples/chat/account.lua",
    remote = "examples/remote/server.lua",
    api_keys = "examples/remote/keys.lua",
    studio = "examples/studio/server.lua",
    studio_model = "examples/studio/model_service_server.lua",
    studio_client = "examples/studio/client.lua",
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
            if target:name() == "remote" or (target:name() == "chat" and args[3] == "gguf") then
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

target("inference_api")
    set_kind("phony")
    set_default(false)
    on_run(function()
        local option = import("core.base.option")
        local args = {"bootstrap.lua", "examples/openai/server.lua"}
        table.join2(args, option.get("arguments") or {})
        os.execv(assert(os.getenv("WEB_THLUA"), "Set WEB_THLUA to the Torch-N executable"),
            args, {curdir = os.projectdir()})
    end)
target_end()

task("opencode-check")
    set_menu {
        usage = "xmake opencode-check [--tools] [--readme=FILE] [--report=FILE]",
        description = "Run isolated OpenCode against the local Torch-N inference API",
        options = {
            {nil, "tools", "k", nil, "Verify a real README read tool call"},
            {nil, "readme", "kv", nil, "Copy a real README into the disposable tool fixture"},
            {nil, "report", "kv", nil, "Write timings and observed results to JSON"}
        }
    }
    on_run(function()
        local option = import("core.base.option")
        local args = {"tests/opencode.py", option.get("tools") and "tools" or "streaming"}
        if option.get("readme") then table.join2(args, {"--readme", path.absolute(option.get("readme"))}) end
        if option.get("report") then table.join2(args, {"--report", path.absolute(option.get("report"))}) end
        os.vrunv(os.getenv("WEB_TEST_PYTHON") or "python3", args, {
            curdir = os.projectdir(), envs = {XM = os.programfile()}
        })
    end)
task_end()
