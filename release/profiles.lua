-- Inventory evidence only. No files are copied into a distribution.
function build(profile, root, revision)
    assert(profile=="minimal" or profile=="password" or profile=="torch", "unknown profile")
    assert(path.is_absolute(root) and os.isdir(root), "absolute Web root required")
    assert(type(revision)=="string" and (#revision==40 or #revision==64) and revision:match("^%x+$"),
        "full source revision required")
    local files, components, dependencies, refs = {}, {}, {}, {}
    local function env(name)
        local value=os.getenv(name)
        assert(value and value~="", "Set "..name)
        return value
    end
    local function component(ref,name,scope,license,kind)
        assert(not refs[ref], "duplicate component")
        local c={["bom-ref"]=ref,name=name,type=kind or "library",
            properties={{name="winlua:inventory:scope",value=scope}}}
        if license then c.licenses={{license={id=license}}} end
        refs[ref]=c
        components[#components+1]=c
        return c
    end
    local function evidence(c,logical,file)
        assert(not files[logical] and os.isfile(file), "missing or duplicate input: "..logical)
        files[logical]=path.absolute(file)
        c.properties[#c.properties+1]={name="winlua:evidence:sha256:"..logical,value=hash.sha256(file)}
    end
    local function tree(c,prefix,base,pattern)
        assert(os.isdir(base), "missing directory: "..prefix)
        local matches=os.files(path.join(base,pattern))
        table.sort(matches)
        assert(#matches>0, "empty directory: "..prefix)
        for _,file in ipairs(matches) do
            evidence(c,prefix.."/"..path.relative(file,base):gsub("\\","/"),file)
        end
    end
    local function edge(ref,children)
        dependencies[#dependencies+1]={ref=ref,dependsOn=children}
    end
    local function program(value)
        if os.isfile(value) then return path.absolute(value) end
        local find_tool=import("lib.detect.find_tool")
        local tool=find_tool(value)
        assert(tool and os.isfile(tool.program), "runtime executable not found")
        return path.absolute(tool.program)
    end
    local cq=os.getenv("WEB_CQUEUES_ROOT")
    local builddir,rocks=env("WEB_CQUEUES_BUILD"),env("WEB_HTTP_ROCKS")
    local cq_lua=cq and path.join(cq,"src/lua") or env("WEB_CQUEUES_LUA")
    local http=os.getenv("WEB_HTTP_ROOT") or (cq and path.join(cq,"deps/lua-http"))
    assert(http,"Set WEB_HTTP_ROOT")
    local payload=import("payload",{rootdir=os.scriptdir()})
    local web=component("web:framework","WinLua.Web","source",nil,"framework")
    web.version=revision
    evidence(web,"web/bootstrap.lua",path.join(root,"bootstrap.lua"))
    evidence(web,"web/xmake.lua",path.join(root,"xmake.lua"))
    evidence(web,"web/site.lua",path.join(root,"examples/site/server.lua"))
    for _,mod in ipairs(payload.modules(profile)) do
        local file="lua/web/"..mod..".lua"
        evidence(web,"web/"..file,path.join(root,file))
    end
    local cqueues=component("dep:cqueues-n","cqueues-n","external runtime")
    local function revision_of(dir)
        if os.exists(path.join(dir,".git")) then
            return os.iorunv("git",{"-C",dir,"rev-parse","HEAD"}):trim()
        end
    end
    cqueues.version=os.getenv("WEB_CQUEUES_VERSION") or (cq and revision_of(cq))
    if cqueues.version then cqueues.purl="pkg:github/winlua/cqueues-n@"..cqueues.version end
    local sol=component("dep:sol-n","Sol-N","header dependency of cqueues-n","MIT")
    local headers=env("WEB_SOL_ROOT")
    sol.version=os.getenv("WEB_SOL_VERSION") or revision_of(headers)
    if sol.version then sol.purl="pkg:github/winlua/sol-n@"..sol.version end
    evidence(sol,"sol-n/sol.hpp",path.join(headers,"include/sol/sol.hpp"))
    if cq then
        evidence(cqueues,"cqueues/module.cpp",path.join(cq,"src/lua/bindings/module.cpp"))
    else
        local prefix=path.directory(path.directory(path.directory(builddir)))
        evidence(cqueues,"cqueues/target.txt",path.join(prefix,"cqueues-n-target.txt"))
    end
    edge("dep:cqueues-n",{"dep:sol-n"})
    tree(cqueues,"cqueues/lua",cq_lua,"**.lua")
    local suffix=is_host("windows") and ".dll" or ".so"
    local cqbin=path.join(builddir,"cq_native"..suffix)
    evidence(cqueues,"cqueues/cq_native"..suffix,cqbin)
    local h=component("dep:lua-http","lua-http","external runtime","MIT")
    local rock_receipt=path.join(rocks,"share","winlua-web-rocks")
    local managed=os.isdir(rock_receipt)
    if managed then
        local file=path.join(rock_receipt,"http-revision")
        h.version=io.readfile(file):trim()
        assert(#h.version==40 and h.version:match("^%x+$"),"Invalid lua-http revision")
        evidence(h,"lua-http/http-revision",file)
    else
        h.version=revision_of(http)
    end
    if h.version then h.purl="pkg:github/daurnimator/lua-http@"..h.version end
    tree(h,"lua-http/http",path.join(http,"http"),"**.lua")
    local lpeg=component("dep:lpeg","LPeg","external runtime","MIT")
    local patterns=component("dep:lpeg-patterns","lpeg_patterns","external runtime","MIT")
    local fifo=component("dep:fifo","fifo","external runtime","MIT")
    local ssl=component("dep:luaossl","luaossl","external runtime","MIT")
    local basexx,heap
    if managed then
        basexx=component("dep:basexx","basexx","external runtime","MIT")
        heap=component("dep:binaryheap","binaryheap","external runtime","MIT")
        local function rock(c,name)
            local matches=os.files(path.join(rock_receipt,name.."-*.rockspec"))
            assert(#matches==1,"Expected one rockspec for "..name)
            local file=matches[1]
            local version=assert(path.filename(file):match("^"..name.."%-([%w_.+-]+)%.rockspec$"),
                "Invalid rockspec name")
            local declared=io.readfile(file):match("version%s*=%s*['\"]([^'\"]+)['\"]")
            assert(declared==version,"Rockspec version mismatch: "..name)
            c.version=version
            c.purl="pkg:luarocks/"..name.."@"..version
            evidence(c,"rocks/"..path.filename(file),file)
        end
        rock(lpeg,"lpeg")
        rock(patterns,"lpeg_patterns")
        rock(fifo,"fifo")
        rock(ssl,"luaossl")
        rock(basexx,"basexx")
        rock(heap,"binaryheap")
    else
        local versions=os.dirs(path.join(rocks,"lib/luarocks/rocks-5.5/luaossl/*"))
        if #versions==1 then ssl.version=path.filename(versions[1]) end
    end
    evidence(lpeg,"lpeg/lpeg"..suffix,path.join(rocks,"lib/lua/5.5","lpeg"..suffix))
    tree(patterns,"lpeg-patterns",path.join(rocks,"share/lua/5.5/lpeg_patterns"),"**.lua")
    evidence(fifo,"fifo/fifo.lua",path.join(rocks,"share/lua/5.5/fifo.lua"))
    if managed then
        evidence(basexx,"basexx/basexx.lua",path.join(rocks,"share/lua/5.5/basexx.lua"))
        evidence(heap,"binaryheap/binaryheap.lua",path.join(rocks,"share/lua/5.5/binaryheap.lua"))
        evidence(lpeg,"lpeg/re.lua",path.join(rocks,"share/lua/5.5/re.lua"))
    end
    evidence(ssl,"luaossl/openssl.lua",path.join(rocks,"share/lua/5.5/openssl.lua"))
    tree(ssl,"luaossl/openssl",path.join(rocks,"share/lua/5.5/openssl"),"**.lua")
    local sslbin=path.join(rocks,"lib/lua/5.5","_openssl"..suffix)
    evidence(ssl,"luaossl/_openssl"..suffix,sslbin)
    local runtime=component("dep:lua","Lua runtime","external runtime","MIT")
    local executable=program(profile=="torch" and env("WEB_THLUA") or (os.getenv("WEB_LUA") or "lua"))
    local lua_executable=program(os.getenv("WEB_LUA") or "lua")
    runtime.version=assert(os.iorunv(lua_executable,{"-E","-v"}):match("Lua ([%d.]+)"),"Unknown Lua version")
    runtime.purl="pkg:generic/lua@"..runtime.version
    evidence(runtime,"runtime/"..(profile=="torch" and "thlua" or "lua"),executable)
    local inputs={cqbin,sslbin,executable,path.join(rocks,"lib/lua/5.5","lpeg"..suffix)}
    if profile~="minimal" then
        local chat=component("web:chat","WinLua.Web chat example","source",nil,"application")
        chat.version=revision
        local base=path.join(root,"examples/chat")
        tree(chat,"chat",base,"**.lua")
        for _,name in ipairs({"views/index.lp","public/chat.js","public/chat.css"}) do
            evidence(chat,"chat/"..name,path.join(base,name))
        end
        local native=component("web:native","WinLua.Web native module","build output")
        native.version=revision
        local binary=path.join(root,"build/modules/web_native"..suffix)
        evidence(native,"web-native/web_native"..suffix,binary)
        evidence(native,"web-native/source.cpp",path.join(root,"native/web_native.cpp"))
        inputs[#inputs+1]=binary
        edge("web:chat",{"web:framework","web:native"})
        edge("web:native",{"dep:libsodium","dep:sqlite"})
    end
    if profile=="torch" then
        local torch=component("dep:torch-n","Torch-N","external runtime")
        local rev=env("WEB_TORCH_REVISION")
        torch.properties[#torch.properties+1]={name="winlua:revision:source",value="Operator-supplied source reference. Executable and modules hashed independently."}
        assert(#rev==40 and rev:match("^%x+$"), "full Torch-N revision required")
        torch.version=rev
        tree(torch,"torch-n/lua",env("TORCH_N_MODULES"),"*.lua")
        local model=component("model:gguf","GGUF model input","external model; not packaged",nil,"machine-learning-model")
        evidence(model,"model/input.gguf",env("WEB_GGUF"))
        edge("dep:torch-n",{"dep:llama","model:gguf"})
        edge("web:chat",{"dep:torch-n"})
    end

    -- Resolve install names against the referring image's LC_RPATH entries
    -- and managed package prefixes. Never treat an @rpath name as a file.
    local linked,links={},{}
    local prefixes={}
    for _,key in ipairs({"WEB_LUA_LIBDIR","WEB_SQLITE_PREFIX","WEB_SODIUM_PREFIX","WEB_OPENSSL_PREFIX"}) do
        local value=os.getenv(key)
        if value then prefixes[#prefixes+1]=key=="WEB_LUA_LIBDIR" and value or path.join(value,"lib") end
    end
    local function expand(value,binary)
        return (value:gsub("^@loader_path",path.directory(binary))
            :gsub("^@executable_path",path.directory(executable)))
    end
    local function resolve(binary,name)
        if name:match("^@rpath/") then
            local tail=name:sub(8)
            local dirs={}
            local cmds=os.iorunv("otool",{"-l",binary})
            for block in cmds:gmatch("cmd LC_RPATH\n([^\n]*\n[^\n]*\n[^\n]*)") do
                local dir=block:match("path (.-) %(offset %d+%)")
                if dir then dirs[#dirs+1]=expand(dir,binary) end
            end
            local llama_prefix = profile=="torch" and os.getenv("WEB_LLAMA_PREFIX")
            if llama_prefix and (tail:match("^libllama[.]") or tail:match("^libggml[%w%-]*[.]")) then
                dirs[#dirs+1]=path.join(llama_prefix,"lib")
            end
            for _,dir in ipairs(prefixes) do dirs[#dirs+1]=dir end
            for _,dir in ipairs(dirs) do
                local candidate=path.join(dir,tail)
                if os.isfile(candidate) then return path.absolute(candidate) end
            end
            return nil
        end
        local file=expand(name,binary)
        return os.isfile(file) and path.absolute(file) or nil
    end
    local function scan(binary)
        local out=os.iorunv("otool",{"-L",binary})
        local found={}
        for line in out:gmatch("[^\n]+") do
            local name=line:match("^%s+(.+)%s+%(compatibility version ")
            if name then found[#found+1]={name=name,file=resolve(binary,name),binary=binary} end
        end
        return found
    end
    for _,binary in ipairs(inputs) do
        for _,link in ipairs(scan(binary)) do links[#links+1]=link end
    end
    local function linked_component(ref,name,file,license)
        if linked[ref] then return end
        linked[ref]=true
        local c=component(ref,name,file and "external linked library" or
            "external linked library; binary unavailable",license)
        if file then
            evidence(c,"linked/"..ref:gsub(":","-").."/"..path.filename(file),file)
            c.hashes={{alg="SHA-256",content=hash.sha256(file)}}
            local pc=({["dep:libsodium"]="libsodium",["dep:sqlite"]="sqlite3",
                ["dep:openssl"]="openssl",["dep:libcrypto"]="libcrypto",["dep:llama"]="llama",
                ["dep:ggml"]="ggml",["dep:ggml-base"]="ggml",["dep:ggml-cpu"]="ggml",
                ["dep:ggml-blas"]="ggml"})[ref]
            if pc then
                local metadata=path.join(path.directory(file),"pkgconfig",pc..".pc")
                if os.isfile(metadata) then
                    c.version=os.iorunv("pkg-config",{"--modversion",metadata}):trim()
                    assert(c.version~="","Missing pkg-config version: "..pc)
                    evidence(c,"metadata/"..ref:gsub(":","-")..".pc",metadata)
                    local upstream=({["dep:libsodium"]="jedisct1/libsodium",["dep:openssl"]="openssl/openssl",
                        ["dep:libcrypto"]="openssl/openssl",["dep:sqlite"]="sqlite/sqlite"})[ref]
                    if upstream then c.purl="pkg:github/"..upstream.."@"..c.version:gsub("%+","%%2B") end
                end
            end
            if not c.version then
                local commands=os.iorunv("otool",{"-l",file})
                local version=commands:match("cmd LC_ID_DYLIB.-current version ([%d.]+)")
                if version and version~="0.0.0" then
                    c.version=version
                    c.properties[#c.properties+1]={name="winlua:version:source",value="Mach-O LC_ID_DYLIB current version"}
                end
            end
        end
    end
    local function find_link(name, collection)
        for _,link in ipairs(collection or links) do
            if path.filename(link.name):match(name) then return link end
        end
    end
    local lua_link=find_link("^liblua[%d%.]*%.dylib$")
    if lua_link and lua_link.file then
        evidence(runtime,"runtime/"..path.filename(lua_link.file),lua_link.file)
    end
    if profile~="minimal" then
        local sodium=assert(find_link("^libsodium"),"Missing linked libsodium")
        linked_component("dep:libsodium","libsodium",assert(sodium.file,"Unresolved linked libsodium"),"ISC")
        local sqlite=assert(find_link("^libsqlite3"),"Missing SQLite link")
        linked_component("dep:sqlite","SQLite",sqlite.file)
        assert(sqlite.file or not managed,"Unresolved managed SQLite library")
    end
    local ssl_link,crypto_link=find_link("^libssl"),find_link("^libcrypto")
    local ssl_library=ssl_link and assert(ssl_link.file,"Unresolved libssl")
    local crypto_library=crypto_link and assert(crypto_link.file,"Unresolved libcrypto")
    assert(ssl_library and crypto_library,"Expected linked OpenSSL libraries")
    linked_component("dep:openssl","OpenSSL libssl",ssl_library,"Apache-2.0")
    linked_component("dep:libcrypto","OpenSSL libcrypto",crypto_library,"Apache-2.0")
    if profile=="torch" then
        local llama_link=assert(find_link("^libllama"),"Missing libllama link")
        local llama=assert(llama_link.file,"Unable to resolve libllama")
        linked_component("dep:llama","libllama",llama,"MIT")
        local queue={llama}
        local scanned={}
        local i=1
        while i<=#queue do
            local file=queue[i]
            i=i+1
            if not scanned[file] then
                scanned[file]=true
                for _,link in ipairs(scan(file)) do
                    local stem=path.filename(link.name):match("^(libggml[%w%-]*)[%.]")
                    local key=stem and ({["libggml"]="ggml",["libggml-base"]="ggml-base",
                        ["libggml-cpu"]="ggml-cpu",["libggml-blas"]="ggml-blas"})[stem]
                    if key then
                        local dependency=assert(link.file,"Unable to resolve "..stem)
                        linked_component("dep:"..key,key,dependency,"MIT")
                        queue[#queue+1]=dependency
                    end
                end
            end
        end
        -- Some llama builds load ggml backends dynamically. Preserve the
        -- historical sibling inventory, using file metadata for versions.
        local siblings=path.directory(llama)
        for _,spec in ipairs({{"ggml","libggml"},{"ggml-base","libggml-base"},
            {"ggml-cpu","libggml-cpu"},{"ggml-blas","libggml-blas"}}) do
            local ref="dep:"..spec[1]
            if not refs[ref] then
                local candidates=os.files(path.join(siblings,spec[2]..".*.dylib"))
                local unversioned=path.join(siblings,spec[2]..".dylib")
                if os.isfile(unversioned) then table.insert(candidates,1,unversioned) end
                table.sort(candidates)
                if candidates[1] then
                    linked_component(ref,spec[1],candidates[1],"MIT")
                    refs[ref].properties[#refs[ref].properties+1]={
                        name="winlua:inventory:discovery",value="Installed llama sibling library"}
                end
            end
        end
    end
    edge("web:framework",{"dep:cqueues-n","dep:lua-http","dep:lua"})
    local http_deps={"dep:lpeg","dep:lpeg-patterns","dep:fifo","dep:luaossl"}
    if managed then
        http_deps[#http_deps+1]="dep:basexx"
        http_deps[#http_deps+1]="dep:binaryheap"
    end
    edge("dep:lua-http",http_deps)
    local ssl_deps={"dep:openssl","dep:libcrypto"}
    edge("dep:luaossl",ssl_deps)
    edge("dep:cqueues-n",ssl_deps)
    edge("dep:cqueues-n",{"dep:lua"})
    edge("dep:lpeg-patterns",{"dep:lpeg"})
    edge("dep:openssl",{"dep:libcrypto"})
    if profile=="torch" then
        local ggml={}
        for _,ref in ipairs({"dep:ggml","dep:ggml-base","dep:ggml-cpu","dep:ggml-blas"}) do
            if refs[ref] then ggml[#ggml+1]=ref end
        end
        edge("dep:llama",ggml)
    end
    local assets,required={},{"crypto:tls"}
    if profile~="minimal" then required={"crypto:tls","crypto:argon2id","crypto:random"} end
    local function crypto(ref,name,primitive,provider,usage,description)
        assets[#assets+1]={ref=ref,name=name,primitive=primitive,provider=provider,
            usage=usage,evidence=description}
    end
    if profile~="minimal" then
        crypto("crypto:argon2id","Argon2id","kdf","libsodium","configured",
            "native/web_native.cpp: crypto_pwhash_str_alg with ARGON2ID13")
        crypto("crypto:random","Secure random bytes","other","libsodium","configured",
            "native/web_native.cpp: randombytes_buf for identifiers and sessions")
    end
    if ssl_library then
        crypto("crypto:tls","TLS","other","dep:openssl","included",
            "cqueues-n and luaossl link libssl. Loopback HTTP does not configure TLS.")
    end
    local coverage={
        statement="Local source, runtime modules and discoverable native dependencies for the selected profile.",
        scope="External runtimes, libraries and model files are evidence inputs only and are not packaged.",
        gaps="OS shared-cache libraries, transitive dependencies beyond inspected binaries, toolchains and optional providers are not exhaustively inventoried.",
        licenses="Known upstream license identifiers are recorded where established; local source and platform library licenses require independent review."
    }
    if profile=="minimal" then coverage.profile="No chat source, native Web storage module, or Torch-N model."
    elseif profile=="password" then coverage.profile="Chat, SQLite and password support; no Torch-N or model."
    else coverage.profile="Chat, native storage, Torch-N and the selected external GGUF model." end
    return {name="WinLua.Web "..profile,version=revision,coverage=coverage,
        components=components,dependencies=dependencies,
        crypto={assets=assets,required=required,
            coverage="Configured password and random operations are distinguished from linked TLS availability. Other platform cryptography is outside scope."}},files
end
