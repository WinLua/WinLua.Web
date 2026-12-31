local base=os.scriptdir()
local profiles=import("profiles",{rootdir=base})
local payload=import("payload",{rootdir=base})

function main(root,out,profile,mode)
    assert(is_host("macosx"),"This local inventory currently inspects macOS binaries only")
    assert(not os.exists(out) and not os.exists(out..".partial"),"Choose a new output directory")
    local tools=assert(os.getenv("WINLUA_BUILD_ROOT"),"Set WINLUA_BUILD_ROOT to WinLua.Build with paired inventory support")
    local shared=path.join(tools,"sbom")
    local paired=import("paired",{rootdir=shared})
    local archive=import("archive",{rootdir=shared})
    local inventory=import("inventory",{rootdir=shared})
    local revision=os.iorunv("git",{"rev-parse","HEAD"}):trim()
    profile=profile or "all"
    assert(profile=="all" or profile=="minimal" or profile=="password" or profile=="torch","Unknown inventory profile")
    if mode~="working-tree" then
        os.vrunv("git",{"diff","--quiet","HEAD","--","examples","native","lua","bootstrap.lua"})
    end
    local xmake=os.iorunv(os.programfile(),{"--version"}):match("xmake v([^,]+)")
    assert(xmake=="3.1.3+HEAD.e844abc40","Expected XMake 3.1.3+HEAD.e844abc40")
    local lua=assert(os.getenv("WEB_LUA"),"Set WEB_LUA to the WinLua4 executable")
    assert(os.iorunv(lua,{"-E","-v"}):match("^Lua 5%.5%.1%s"),"Expected Lua 5.5.1")
    local stage=out..".partial"
    for _,key in ipairs(profile=="all" and {"minimal","password","torch"} or {profile}) do
        local dir=path.join(stage,key)
        local evidence=path.join(dir,"evidence")
        local artifact=path.join(dir,"WinLua.Web-"..key..".tar")
        local manifest,files=profiles.build(key,root,revision)
        os.mkdir(dir)
        local digests=path.join(dir,"runtime-inputs.sha256")
        inventory.write(manifest,files,digests)
        archive.create(lua,root,digests,payload.files(key),artifact)
        local receipt={target="WinLua.Web-"..key,platform=os.host().."-"..os.arch(),
            mode=mode=="working-tree" and "local working-tree sample" or "local sample",
            source_revision=revision,artifact=path.filename(artifact),
            sha256=hash.sha256(artifact),build_options=table.concat({
                "xmake="..xmake,"xmake-sha256="..hash.sha256(os.programfile()),"lua=5.5.1","profile="..key,"native="..tostring(key~="minimal"),
                "gguf="..tostring(key=="torch"),"external-dependencies=true",
                "inventory="..hash.sha256(path.join(base,"profiles.lua")),
                "payload="..hash.sha256(path.join(base,"payload.lua")),
                "archive="..hash.sha256(path.join(shared,"archive.lua")),
                "ustar="..hash.sha256(path.join(shared,"ustar.lua")),
                "checks="..hash.sha256(path.join(shared,"inventory.lua")),
                "web-checks="..hash.sha256(path.join(root,"tests/w10.lua")),
                "winlua="..hash.sha256(lua),
                "runner="..hash.sha256(path.join(base,"w10.lua"))},", ")}
        paired.generate(artifact,receipt,manifest,evidence)
        print(key.." generated: "..#manifest.components.." software components, "..#manifest.crypto.assets.." crypto assets")
    end
    os.execv(os.programfile(),{"lua",path.join(root,"tests/w10.lua"),stage,profile})
    os.mv(stage,out)
end
