set_project("WinLua.Web")
local web_version = "0.1.0-rc2"
set_version(web_version)
set_xmakever("3.1.3")
set_languages("cxx20")
add_rules("mode.debug", "mode.release")

option("managed_dependencies")
    set_default(true)
    set_description("Resolve the pinned WinLua and native packages with Xrepo")
option_end()
option("web_release")
    set_description("Local path or HTTPS URL of a matching native release archive")
option_end()
option("web_release_sha256")
    set_description("Verified SHA-256 digest of the selected native release")
option_end()

local managed = has_config("managed_dependencies")
local release_archive = get_config("web_release")
local release_digest = get_config("web_release_sha256")
if managed then
    add_repositories("winlua-packages " .. (os.getenv("WINLUA_PACKAGES_REPO") or
        "https://github.com/WinLua/Packages.git"))
    add_requires("winlua.core 5.5.1", {system = false, configs = {shared = true}})
    add_requires("cqueues-n 0.1.1-rc1", "winlua.web-rocks 0.1.0", {system = false})
    add_requires("sqlite3 3.55.0+0", "libsodium 1.0.23", {system = false, configs = {shared = true}})
    add_requires("openssl3 3.5.7", {system = false, configs = {shared = true}})
    add_requires("sol-n 0.1.1", {system = false, configs = {lua = "none"}})
    -- Apple's system m4 does not satisfy a fresh Autoconf build.
    if is_host("macosx") then
        add_requireconfs("**.m4", {version = "1.4.21", system = false, override = true})
    end
end

target("web_dependencies")
    set_kind("phony")
    set_default(false)
    if managed then
        add_packages("winlua.core", "cqueues-n", "winlua.web-rocks", "sqlite3", "libsodium", "openssl3", "sol-n")
    end
target_end()

-- The core is Lua only. Native storage is an opt-in target for stateful sites.
target("web_native")
    set_default(false)
    local module = is_plat("windows", "mingw") and "web_native.dll" or "web_native.so"
    set_targetdir("build/modules")
    if release_archive then
        set_kind("phony")
        on_build(function(target)
            local release = import("web_release", {rootdir = path.join(os.projectdir(), "release")})
            local digest = release_digest
            assert(digest and #digest == 64 and digest:match("^[0-9a-f]+$"), "Set --web_release_sha256")
            local source = release_archive
            if source:startswith("https://") then
                local http = import("net.http")
                source = path.join(os.projectdir(), ".local", "downloads", digest .. ".tar")
                if not os.isfile(source) then
                    os.mkdir(path.directory(source))
                    local candidate = source .. ".partial"
                    http.download(release_archive, candidate)
                    assert(hash.sha256(candidate) == digest, "Release archive SHA-256 mismatch")
                    os.mv(candidate, source)
                end
            end
            release.install(path.absolute(source), digest, web_version, target:plat(), target:arch(),
                path.join(os.projectdir(), "build", "modules"))
        end)
    else
        set_kind("shared")
        set_filename(module)
        add_files("native/web_native.cpp")
        if managed then
            add_packages("sqlite3", "libsodium")
            if not is_plat("macosx") then add_packages("winlua.core") end
            after_load(function(target)
                local deps = target:dep("web_dependencies")
                target:add("includedirs", path.join(deps:pkg("winlua.core"):installdir(), "include", "lua"))
                target:add("includedirs", path.join(deps:pkg("cqueues-n"):installdir(), "include"))
            end)
        else
            add_includedirs(os.getenv("WEB_LUA_INCLUDE") or "/usr/include/lua5.5")
            for _, prefix in ipairs({"WEB_SODIUM_PREFIX", "WEB_SQLITE_PREFIX"}) do
                local root = os.getenv(prefix)
                if root then
                    add_includedirs(path.join(root, "include"))
                    add_linkdirs(path.join(root, "lib"))
                end
            end
            add_links("sqlite3", "sodium")
            if is_plat("windows", "mingw") then
                add_links("lua55")
            elseif is_plat("linux") and os.getenv("WEB_LUA_LIBDIR") then
                add_linkdirs(os.getenv("WEB_LUA_LIBDIR"))
                add_links("lua55")
            end
        end
        if is_plat("macosx") then
            add_shflags("-Wl,-undefined,dynamic_lookup", {force = true})
            if managed then
                after_link(function(target)
                    local binary = target:targetfile()
                    local links = os.iorunv("otool", {"-L", binary})
                    local changed = false
                    for name in links:gmatch("\n%s+(/.-)%s+%(compatibility version") do
                        local file = path.filename(name)
                        if file:match("^libsodium%.") or file:match("^libsqlite3%.") then
                            os.vrunv("install_name_tool", {"-change", name, "@rpath/" .. file, binary})
                            changed = true
                        end
                    end
                    if changed then os.vrunv("codesign", {"--force", "--sign", "-", binary}) end
                end)
            end
        elseif is_plat("linux") then add_syslinks("pthread") end
    end
    add_deps("web_dependencies")
    on_install(function(target)
        local deps = import("dependencies", {rootdir = path.join(os.projectdir(), "release")})
        deps.install(target:installdir(), module)
    end)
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
        add_deps("web_dependencies")
        if name ~= "site" then add_deps("web_native") end
        on_run(function (target)
            import("core.base.option")
            local deps = import("dependencies", {rootdir = path.join(os.projectdir(), "release")})
            local env = deps.runtime()
            local args = {"bootstrap.lua", script}
            table.join2(args, option.get("arguments") or {})
            local runtime = env.WEB_LUA or os.getenv("WEB_LUA") or "lua"
            if target:name() == "remote" or (target:name() == "chat" and args[3] == "gguf") then
                runtime = assert(os.getenv("WEB_THLUA"), "Set WEB_THLUA to the Torch-N executable")
            end
            os.execv(runtime, args, {curdir = os.projectdir(), envs = env})
        end)
    target_end()
end

task("web-native-release")
    set_menu {usage = "xmake web-native-release --out=FILE",
        description = "Create a checksum-pinned archive of web_native for this platform",
        options = {{nil, "out", "kv", nil, "Output .tar file"}}}
    on_run(function()
        local option = import("core.base.option")
        import("core.project.config").load()
        local project = import("core.project.project")
        local root = os.projectdir()
        local release = import("web_release", {rootdir = path.join(root, "release")})
        local output = path.absolute(assert(option.get("out"), "Pass --out=FILE"))
        assert(not release_archive, "Configure a source build before creating a native release")
        os.vrunv(os.programfile(), {"build", "web_native"}, {curdir = root})
        local target = assert(project.target("web_native"))
        print(release.create(root, target:targetfile(), web_version, target:plat(), target:arch(), output))
    end)
task_end()

-- Local evidence only. Publishing and third-party redistribution are separate.
task("w10")
    set_menu {usage="xmake w10 --out=DIR [--profile=PROFILE]", description="Build and verify local CycloneDX inventory pairs",
        options={{nil,"out","kv",nil,"New output directory"},
            {nil,"profile","kv",nil,"minimal, password, torch, or omit for all"},
            {nil,"working-tree","k",nil,"Record a local working-tree build"}}}
    on_run(function()
        local option=import("core.base.option")
        import("core.project.config").load()
        local deps=import("dependencies",{rootdir=path.join(os.projectdir(),"release")})
        local out=path.absolute(assert(option.get("out"),"Pass --out=DIR"))
        assert(not os.exists(out),"Choose a new output directory")
        local root=os.projectdir()
        local profile=option.get("profile") or "all"
        if profile~="minimal" then os.vrunv(os.programfile(),{"build","web_native"},{curdir=root}) end
        os.execv(os.programfile(),{"lua",path.join(root,"release/w10.lua"),root,out,profile,
            option.get("working-tree") and "working-tree" or "committed"},{curdir=root,envs=deps.environment()})
    end)
task_end()

target("inference_api")
    set_kind("phony")
    set_default(false)
    add_deps("web_dependencies")
    on_run(function()
        local option = import("core.base.option")
        local deps = import("dependencies", {rootdir = path.join(os.projectdir(), "release")})
        local args = {"bootstrap.lua", "examples/openai/server.lua"}
        table.join2(args, option.get("arguments") or {})
        os.execv(assert(os.getenv("WEB_THLUA"), "Set WEB_THLUA to the Torch-N executable"),
            args, {curdir = os.projectdir(), envs = deps.runtime()})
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

task("load-jig")
    set_menu {
        usage = "xmake load-jig --out=DIR [--profile=smoke|matrix|case]",
        description = "Check mixed JSON, SQLite and Studio load on a local WinLua.Web listener",
        options = {
            {nil, "out", "kv", nil, "New local results directory"},
            {nil, "profile", "kv", nil, "smoke, matrix, or case (default smoke)"},
            {nil, "apps", "kv", nil, "Case: number of database apps (default 8)"},
            {nil, "studios", "kv", nil, "Case: zero or two Studio apps (default 2)"},
            {nil, "rate", "kv", nil, "Case: aggregate requests per second (default 24)"},
            {nil, "seconds", "kv", nil, "Case: measured duration in seconds (default 8)"},
            {nil, "bytes", "kv", nil, "Case: exact JSON request bytes (default 524288)"},
            {nil, "rows", "kv", nil, "Case: seed rows per database (default 2048)"},
            {nil, "row-bytes", "kv", nil, "Case: payload bytes per seed row (default 1024)"}
        }
    }
    on_run(function()
        local option = import("core.base.option")
        import("core.project.config").load()
        local root = os.projectdir()
        local out = path.absolute(assert(option.get("out"), "Pass --out=DIR"))
        assert(not os.exists(out), "Choose a new output directory")
        assert(is_host("macosx", "linux"), "The load jig currently requires macOS or Linux")
        local profile = option.get("profile") or "smoke"
        assert(profile == "smoke" or profile == "matrix" or profile == "case", "Unknown load jig profile")
        local args = {path.join(root, "tests/load_jig/run.sh"), out, profile}
        if profile == "case" then
            table.join2(args, {
                option.get("apps") or "8", option.get("studios") or "2", option.get("rate") or "24",
                option.get("seconds") or "8", option.get("bytes") or "524288",
                option.get("rows") or "2048", option.get("row-bytes") or "1024"
            })
        end
        os.vrunv(os.programfile(), {"build", "web_native"}, {curdir = root})
        local deps = import("dependencies", {rootdir = path.join(root, "release")})
        local env = deps.runtime()
        assert(env.WEB_LUA, "Configure the managed WinLua4 dependencies")
        env.LOAD_JIG_DYLD_LIBRARY_PATH = env.DYLD_LIBRARY_PATH
        os.execv("bash", args, {curdir = root, envs = env})
    end)
task_end()
