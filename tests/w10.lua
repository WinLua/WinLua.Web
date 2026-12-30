-- Check the Web profiles in addition to the shared inventory verification.
function main(stage)
    local shared = assert(os.getenv("WINLUA_BUILD_ROOT"), "Set WINLUA_BUILD_ROOT")
    local inventory = import("inventory", {rootdir = path.join(shared, "sbom")})
    local payload = import("payload", {rootdir = path.join(os.scriptdir(), "..", "release")})
    local function check(condition, message)
        assert(condition, message)
    end
    local function count(map)
        local n = 0
        for _ in pairs(map) do n = n + 1 end
        return n
    end
    local function contains_all(map, keys)
        for _, key in ipairs(keys) do
            if not map[key] then return false end
        end
        return true
    end
    local function contains_any(map, keys)
        for _, key in ipairs(keys) do
            if map[key] then return true end
        end
        return false
    end
    for _, key in ipairs({"minimal", "password", "torch"}) do
        local dir = path.join(stage, key)
        local files = payload.files(key)
        local info = inventory.verify(dir, "WinLua.Web-" .. key, files)
        local software, crypto, edges, names = info.software, info.crypto, info.edges, info.names
        check(contains_all(software, {"dep:lua", "dep:cqueues-n", "dep:lua-http", "web:framework"}), "missing HTTP stack")
        check((edges["dep:openssl"] or {})["crypto:tls"], "missing TLS capability")
        for ref, node in pairs(crypto) do
            if node.type == "cryptographic-asset" then
                local props = {}
                for _, prop in ipairs(node.properties or {}) do props[prop.name] = prop.value end
                local usage = ref == "crypto:tls" and "included" or "configured"
                check(props["winlua:crypto:usage"] == usage, "wrong usage")
            end
        end
        local fixed = {["bootstrap.lua"] = true, ["runtime-inputs.sha256"] = true,
                       ["build/modules/web_native.so"] = true}
        for name in pairs(names) do
            local prefix = name:sub(1, 8) == "lua/web/" or name:sub(1, 9) == "examples/"
            local suffix = name:match("%.lua$") or name:match("%.css$") or name:match("%.js$") or name:match("%.lp$")
            check(fixed[name] or (prefix and suffix), "unexpected packaged file: " .. name)
        end
        local optional = {"dep:libsodium", "dep:sqlite", "web:chat", "web:native"}
        if key == "minimal" then
            check(not contains_any(software, optional) and not crypto["dep:libsodium"], "unexpected chat provider")
            for name in pairs(names) do
                check(name:sub(1, 6) ~= "build/" and name:sub(1, 14) ~= "examples/chat/", "unexpected chat payload")
            end
            check(not contains_any(names, {"lua/web/auth.lua", "lua/web/sqlite.lua"}), "unexpected account modules")
        else
            check(contains_all(software, optional), "missing password provider")
            check(contains_all(edges["dep:libsodium"] or {}, {"crypto:argon2id", "crypto:random"}), "missing assets")
            check(contains_all(names, {"examples/chat/server.lua", "build/modules/web_native.so"}), "missing chat payload")
        end
        for _, ref in ipairs({"dep:torch-n", "dep:llama", "model:gguf"}) do
            check((software[ref] ~= nil) == (key == "torch"), "incorrect model scope")
        end
        check((info.files["model/input.gguf"] ~= nil) == (key == "torch"), "incorrect model evidence")
        print(key .. " passed with " .. count(info.files) .. " input hashes and " .. count(names) .. " archive entries")
    end
end
