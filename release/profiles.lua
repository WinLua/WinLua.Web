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
    local cq,builddir,rocks=env("WEB_CQUEUES_ROOT"),env("WEB_CQUEUES_BUILD"),env("WEB_HTTP_ROCKS")
    local http=os.getenv("WEB_HTTP_ROOT") or path.join(cq,"deps/lua-http")
    local web=component("web:framework","WinLua.Web","source",nil,"framework")
    web.version=revision
    evidence(web,"web/bootstrap.lua",path.join(root,"bootstrap.lua"))
    evidence(web,"web/xmake.lua",path.join(root,"xmake.lua"))
    evidence(web,"web/site.lua",path.join(root,"examples/site/server.lua"))
    for _,mod in ipairs({"init","views","json","transport","http1_socket","auth","sqlite"}) do
        if profile~="minimal" or (mod~="auth" and mod~="sqlite") then
            local file="lua/web/"..mod..".lua"
            evidence(web,"web/"..file,path.join(root,file))
        end
    end
    local cqueues=component("dep:cqueues-n","cqueues-n","external runtime")
    local function revision_of(dir)
        if os.exists(path.join(dir,".git")) then
            return os.iorunv("git",{"-C",dir,"rev-parse","HEAD"}):trim()
        end
    end
    cqueues.version=revision_of(cq)
    local sol=component("dep:sol-n","Sol-N","header dependency of cqueues-n","MIT")
    local headers=env("WEB_SOL_ROOT")
    sol.version=revision_of(headers)
    evidence(sol,"sol-n/sol.hpp",path.join(headers,"include/sol/sol.hpp"))
    evidence(cqueues,"cqueues/module.cpp",path.join(cq,"src/lua/bindings/module.cpp"))
    edge("dep:cqueues-n",{"dep:sol-n"})
    tree(cqueues,"cqueues/lua",path.join(cq,"src/lua"),"**.lua")
    local suffix=is_host("windows") and ".dll" or ".so"
    local cqbin=path.join(builddir,"cq_native"..suffix)
    evidence(cqueues,"cqueues/cq_native"..suffix,cqbin)
    local h=component("dep:lua-http","lua-http","external runtime","MIT")
    h.version=revision_of(http)
    tree(h,"lua-http/http",path.join(http,"http"),"**.lua")
    local lpeg=component("dep:lpeg","LPeg","external runtime","MIT")
    evidence(lpeg,"lpeg/lpeg"..suffix,path.join(rocks,"lib/lua/5.5","lpeg"..suffix))
    local patterns=component("dep:lpeg-patterns","lpeg_patterns","external runtime","MIT")
    tree(patterns,"lpeg-patterns",path.join(rocks,"share/lua/5.5/lpeg_patterns"),"**.lua")
    local fifo=component("dep:fifo","fifo","external runtime","MIT")
    evidence(fifo,"fifo/fifo.lua",path.join(rocks,"share/lua/5.5/fifo.lua"))
    local ssl=component("dep:luaossl","luaossl","external runtime","MIT")
    local rock=os.dirs(path.join(rocks,"lib/luarocks/rocks-5.5/luaossl/*"))
    if #rock==1 then ssl.version=path.filename(rock[1]) end
    evidence(ssl,"luaossl/openssl.lua",path.join(rocks,"share/lua/5.5/openssl.lua"))
    tree(ssl,"luaossl/openssl",path.join(rocks,"share/lua/5.5/openssl"),"**.lua")
    local sslbin=path.join(rocks,"lib/lua/5.5","_openssl"..suffix)
    evidence(ssl,"luaossl/_openssl"..suffix,sslbin)
    local runtime=component("dep:lua","Lua runtime","external runtime","MIT")
    runtime.version="5.5.1"
    local executable=program(profile=="torch" and env("WEB_THLUA") or (os.getenv("WEB_LUA") or "lua"))
    evidence(runtime,"runtime/"..(profile=="torch" and "thlua" or "lua"),executable)
    local inputs={cqbin,sslbin,executable}
    local function rpath_file(binary,name)
        for dir in os.iorunv("otool",{"-l",binary}):gmatch("path ([^\n]+) %(offset %d+%)") do
            local candidate=path.join(dir,name)
            if os.isfile(candidate) then return candidate end
        end
    end
    local dylib=rpath_file(cqbin,"liblua55.dylib")
    if dylib then evidence(runtime,"runtime/liblua55.dylib",dylib) end
    if profile~="minimal" then
        local chat=component("web:chat","WinLua.Web chat example","source",nil,"application")
        local base=path.join(root,"examples/chat")
        tree(chat,"chat",base,"**.lua")
        for _,name in ipairs({"views/index.lp","public/chat.js","public/chat.css"}) do
            evidence(chat,"chat/"..name,path.join(base,name))
        end
        local native=component("web:native","WinLua.Web native module","build output")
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

    -- Inspect direct linked libraries on macOS. System libraries may reside
    -- in the OS shared cache and cannot always be hashed as files.
    local linked,links={},{}
    for _,binary in ipairs(inputs) do links[#links+1]=os.iorunv("otool",{"-L",binary}) end
    local function linked_component(ref,name,file,license)
        if linked[ref] then return end
        linked[ref]=true
        local c=component(ref,name,file and "external linked library" or
            "external linked library; binary unavailable",license)
        if file then
            evidence(c,"linked/"..ref:gsub(":","-").."/"..path.filename(file),file)
            c.hashes={{alg="SHA-256",content=hash.sha256(file)}}
            local pc=({["dep:libsodium"]="libsodium",["dep:openssl"]="openssl",
                ["dep:libcrypto"]="openssl",["dep:llama"]="llama"})[ref]
            if pc then
                local metadata=path.join(path.directory(file),"pkgconfig",pc..".pc")
                if os.isfile(metadata) then
                    c.version=io.readfile(metadata):match("Version:%s*([%w%.%-]+)")
                    evidence(c,"metadata/"..ref:gsub(":","-")..".pc",metadata)
                end
            end
        end
    end
    local function find_link(name)
        for _,output in ipairs(links) do
            for line in output:gmatch("[^\n]+") do
                local file=line:match("^%s+(.+)%s+%(")
                if file and path.filename(file):match(name) then return file end
            end
        end
    end
    if profile~="minimal" then
        linked_component("dep:libsodium","libsodium",assert(find_link("^libsodium"),"Missing linked libsodium"),"ISC")
        local sqlite=assert(find_link("^libsqlite3"),"Missing SQLite link")
        linked_component("dep:sqlite","SQLite",os.isfile(sqlite) and sqlite or nil)
    end
    local ssl_library,crypto_library=find_link("^libssl"),find_link("^libcrypto")
    assert(ssl_library and crypto_library,"Expected linked OpenSSL libraries")
    linked_component("dep:openssl","OpenSSL libssl",ssl_library,"Apache-2.0")
    linked_component("dep:libcrypto","OpenSSL libcrypto",crypto_library,"Apache-2.0")
    if profile=="torch" then
        local llama=assert(find_link("^libllama"),"Missing libllama link")
        if llama:match("^@rpath/") then llama=rpath_file(executable,path.filename(llama)) end
        assert(llama,"Unable to resolve libllama")
        linked_component("dep:llama","libllama",llama,"MIT")
        if llama then
            local dir=path.directory(llama)
            for _,spec in ipairs({{"ggml","libggml.1.dylib"},{"ggml-base","libggml-base.1.dylib"},
                {"ggml-cpu","libggml-cpu.1.dylib"},{"ggml-blas","libggml-blas.1.dylib"}}) do
                local file=path.join(dir,spec[2])
                if os.isfile(file) then linked_component("dep:"..spec[1],spec[1],file,"MIT") end
            end
        end
    end
    edge("web:framework",{"dep:cqueues-n","dep:lua-http","dep:lua"})
    edge("dep:lua-http",{"dep:lpeg","dep:lpeg-patterns","dep:fifo","dep:luaossl"})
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
