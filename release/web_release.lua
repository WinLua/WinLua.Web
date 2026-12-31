-- XMake module for the native Web release archive. The package recipe owns
-- resource acquisition and pins the archive SHA-256 independently.
local bytes = import("core.base.bytes")
local limit = 128 * 1024 * 1024
local function digest(data)
    assert(#data > 0)
    return hash.sha256(bytes(data))
end
local function identity(version, plat, arch)
    assert(type(version) == "string" and version:match("^[%w][%w_.+-]*$") and #version <= 80,
        "Invalid release version")
    assert(plat == "macosx" or plat == "linux" or plat == "windows", "Unsupported release platform")
    assert(arch == "arm64" or arch == "x86_64", "Unsupported release architecture")
    return plat == "windows" and "web_native.dll" or "web_native.so"
end
local function le(s, pos, count)
    local n = 0
    for i = count-1, 0, -1 do
        local b = s:byte(pos+i)
        assert(b, "Truncated native header")
        n = n*256+b
    end
    return n
end
local function native_header(data, plat, arch)
    if plat == "macosx" then
        assert(data:sub(1,4) == "\207\250\237\254", "Expected thin little-endian Mach-O")
        assert(le(data,5,4) == (arch == "arm64" and 0x0100000c or 0x01000007),
            "Mach-O architecture mismatch")
        local kind = le(data,13,4)
        assert(kind == 6 or kind == 8, "Expected Mach-O library or bundle")
        local count, size = le(data,17,4), le(data,21,4)
        assert(count <= 4096 and 32+size <= #data, "Invalid Mach-O load commands")
        local pos = 33
        for _=1,count do
            local cmd, length = le(data,pos,4), le(data,pos+4,4)
            assert(length >= 8 and pos+length <= 33+size, "Invalid Mach-O load command")
            if cmd==0xc or cmd==0xd or cmd==0x20 or cmd==0x80000018 or cmd==0x8000001f or cmd==0x80000023 then
                local offset = le(data,pos+8,4)
                assert(offset >= 24 and offset < length, "Invalid Mach-O library name")
                local name = data:sub(pos+offset,pos+length-1):match("^([^%z]+)%z")
                assert(name and (name:match("^@rpath/") or name:match("^@loader_path/")
                    or name:match("^@executable_path/") or name:match("^/usr/lib/")
                    or name:match("^/System/Library/")), "Nonrelocatable Mach-O library dependency")
            end
            pos = pos+length
        end
        assert(pos==33+size, "Invalid Mach-O command size")
    elseif plat == "linux" then
        assert(data:sub(1,6) == "\127ELF\2\1", "Expected 64-bit little-endian ELF")
        assert(le(data,17,2) == 3 and le(data,19,2) == (arch == "arm64" and 183 or 62),
            "ELF type or architecture mismatch")
    else
        assert(data:sub(1,2) == "MZ", "Expected PE library")
        local pe = le(data,61,4)+1
        assert(data:sub(pe,pe+3) == "PE\0\0", "Invalid PE signature")
        assert(le(data,pe+4,2) == (arch == "arm64" and 0xaa64 or 0x8664)
            and le(data,pe+22,2) & 0x2000 ~= 0, "PE type or architecture mismatch")
    end
end
local function metadata(version, plat, arch, name, data)
    return table.concat({"winlua-web-native/1", version, plat, arch, name, digest(data), ""}, "\n")
end
local function pad(s,n)
    assert(#s <= n)
    return s .. string.rep("\0",n-#s)
end
local function header(name,size)
    local first = pad(name,100) .. "0000644\0" .. "0000000\0" .. "0000000\0"
        .. ("%011o"):format(size) .. "\0" .. "00000000000\0"
    local last = "0" .. string.rep("\0",100) .. "ustar\0" .. "00" .. string.rep("\0",247)
    local h = first .. "        " .. last
    assert(#h == 512)
    local sum = 0
    for i=1,#h do sum=sum+h:byte(i) end
    return first .. ("%06o"):format(sum) .. "\0 " .. last
end
local function member(name,data)
    return header(name,#data) .. data .. string.rep("\0",(-#data)%512)
end
local function read(path)
    assert(os.isfile(path) and os.filesize(path) <= limit+16384, "Missing or oversized release file")
    return assert(io.readfile(path,{encoding="binary"}))
end
local function extract(data,pos,name,max)
    local h=data:sub(pos,pos+511)
    assert(#h==512 and h:sub(157,157)=="0" and h:sub(258,265)=="ustar\00000",
        "Invalid release USTAR header")
    assert(h:sub(1,100)==pad(name,100) and h:sub(346,500)==string.rep("\0",155),
        "Unexpected release member")
    local sizefield=h:sub(125,135)
    assert(sizefield:match("^[0-7]+$") and h:byte(136)==0, "Invalid release member size")
    local size=tonumber(sizefield,8)
    assert(size>0 and size<=max, "Oversized release member")
    -- Comparing the complete canonical header also checks its checksum and
    -- excludes links, alternate paths, extensions and unexpected metadata.
    assert(h==header(name,size), "Noncanonical release header")
    local start=pos+512
    local body=data:sub(start,start+size-1)
    local padding=(-size)%512
    assert(#body==size and data:sub(start+size,start+size+padding-1)==string.rep("\0",padding),
        "Truncated release member")
    return body,start+size+padding
end

function create(root, native_file, version, plat, arch, archive)
    local name=identity(version,plat,arch)
    assert(not os.exists(archive) and not os.islink(archive), "Refusing to replace release archive")
    local data=read(path.absolute(native_file,root))
    assert(#data<=limit, "Oversized native module")
    native_header(data,plat,arch)
    local content=member(name,data) .. member("web-release.txt",metadata(version,plat,arch,name,data))
        .. string.rep("\0",1024)
    io.writefile(archive,content,{encoding="binary"})
    assert(os.isfile(archive) and hash.sha256(archive)==digest(content), "Archive write failed")
    return hash.sha256(archive)
end

function verify(archive, sha256, version, plat, arch)
    local name=identity(version,plat,arch)
    assert(type(sha256)=="string" and #sha256==64 and sha256:match("^[a-f0-9]+$"),
        "Pinned archive SHA-256 required")
    assert(os.isfile(archive) and os.filesize(archive)<=limit+16384, "Missing or oversized archive")
    local data=read(archive)
    assert(#data>0 and digest(data)==sha256, "Release archive SHA-256 mismatch")
    local module,pos=extract(data,1,name,limit)
    local manifest,finish=extract(data,pos,"web-release.txt",1024)
    assert(data:sub(finish)==string.rep("\0",1024), "Invalid release archive ending")
    assert(manifest==metadata(version,plat,arch,name,module), "Release identity or module digest mismatch")
    native_header(module,plat,arch)
    return module,name
end

function install(archive, sha256, version, plat, arch, dest)
    local module,name=verify(archive,sha256,version,plat,arch)
    os.mkdir(dest)
    local output=path.join(dest,name)
    assert(not os.islink(output), "Refusing symlink destination")
    io.writefile(output,module,{encoding="binary"})
    assert(hash.sha256(output)==digest(module), "Installed module digest mismatch")
    return output
end
