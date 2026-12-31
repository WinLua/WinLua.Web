local function packages()
    local project = import("core.project.project")
    local resolver = project.target("web_dependencies")
    return assert(resolver, "Configure the WinLua.Web project with Xmake first")
end

local function library_paths(envs)
    local dirs = {envs.WEB_LUA_LIBDIR, path.join(envs.WEB_SQLITE_PREFIX, "lib"),
        path.join(envs.WEB_SODIUM_PREFIX, "lib"), path.join(envs.WEB_OPENSSL_PREFIX, "lib")}
    if is_host("windows") then
        for _, key in ipairs({"WEB_SQLITE_PREFIX", "WEB_SODIUM_PREFIX", "WEB_OPENSSL_PREFIX"}) do
            dirs[#dirs+1] = path.join(envs[key], "bin")
        end
        return "PATH", table.concat(dirs, ";"), ";"
    end
    return is_host("macosx") and "DYLD_LIBRARY_PATH" or "LD_LIBRARY_PATH", table.concat(dirs, ":"), ":"
end

function runtime()
    local envs = environment()
    if envs.WEB_LUA then
        local key, paths, sep = library_paths(envs)
        local inherited = os.getenv(key)
        envs[key] = inherited and inherited ~= "" and paths .. sep .. inherited or paths
    end
    return envs
end

function install(prefix, module)
    local envs = environment()
    assert(envs.WEB_LUA, "Installing WinLua.Web requires managed dependencies")
    local root = os.projectdir()
    local content = path.join(prefix, "share", "winlua-web")
    local native = path.join(content, "build", "modules")
    local bin = path.join(prefix, "bin")
    os.mkdir(native)
    os.mkdir(bin)
    for _, name in ipairs({"lua", "examples", "bootstrap.lua"}) do
        os.cp(path.join(root, name), content)
    end
    os.mkdir(path.join(content, "tests", "fixtures"))
    os.cp(path.join(root, "tests", "fixtures", "studio"), path.join(content, "tests", "fixtures"))
    os.cp(path.join(root, "build", "modules", module), path.join(native, module))
    local search, libraries = library_paths(envs)
    local keys = {"WEB_CQUEUES_LUA", "WEB_CQUEUES_BUILD", "WEB_HTTP_ROOT", "WEB_HTTP_ROCKS"}
    if is_host("windows") then
        local lines = {"@echo off", "setlocal", 'cd /d "%~dp0..\\share\\winlua-web" || exit /b 1'}
        for _, key in ipairs(keys) do
            lines[#lines+1] = ('set "%s=%s"'):format(key, envs[key]:gsub("%%", "%%%%"))
        end
        lines[#lines+1] = 'set "PATH=' .. libraries:gsub("%%", "%%%%") .. ';%PATH%"'
        lines[#lines+1] = '"' .. envs.WEB_LUA:gsub("%%", "%%%%") .. '" -E bootstrap.lua %*'
        io.writefile(path.join(bin, "winlua-web.cmd"), table.concat(lines, "\r\n") .. "\r\n")
    else
        local function quote(s) return "'" .. s:gsub("'", "'\\''") .. "'" end
        local lines = {"#!/bin/sh", 'cd "$(dirname "$0")/../share/winlua-web" || exit 1'}
        for _, key in ipairs(keys) do
            lines[#lines+1] = "export " .. key .. "=" .. quote(envs[key])
        end
        lines[#lines+1] = "export " .. search .. "=" .. quote(libraries)
        lines[#lines+1] = "exec " .. quote(envs.WEB_LUA) .. ' -E bootstrap.lua "$@"'
        local launcher = path.join(bin, "winlua-web")
        io.writefile(launcher, table.concat(lines, "\n") .. "\n")
        os.vrunv("chmod", {"+x", launcher})
    end
end

function environment()
    local target = packages()
    local core = target:pkg("winlua.core")
    if not core then return {} end
    local cqueues = assert(target:pkg("cqueues-n"))
    local rocks = assert(target:pkg("winlua.web-rocks"))
    local sodium = assert(target:pkg("libsodium"))
    local sqlite = assert(target:pkg("sqlite3"))
    local ssl = assert(target:pkg("openssl3"))
    local sol = assert(target:pkg("sol-n"))
    return {
        WEB_LUA = path.join(core:installdir(), "bin", is_host("windows") and "lua.exe" or "lua"),
        WEB_CQUEUES_LUA = path.join(cqueues:installdir(), "share", "lua", "5.5"),
        WEB_CQUEUES_BUILD = path.join(cqueues:installdir(), "lib", "lua", "5.5"),
        WEB_HTTP_ROOT = path.join(rocks:installdir(), "share", "lua", "5.5"),
        WEB_HTTP_ROCKS = rocks:installdir(),
        WEB_SOL_ROOT = sol:installdir(),
        WEB_LUA_LIBDIR = path.join(core:installdir(), "lib"),
        WEB_SQLITE_PREFIX = sqlite:installdir(),
        WEB_SODIUM_PREFIX = sodium:installdir(),
        WEB_OPENSSL_PREFIX = ssl:installdir(),
        WEB_CQUEUES_VERSION = cqueues:get("version"),
        WEB_SOL_VERSION = sol:get("version"),
        WEB_OPENSSL_VERSION = ssl:get("version"),
        WEB_SODIUM_VERSION = sodium:get("version"),
        WEB_SQLITE_VERSION = sqlite:get("version"),
    }
end
