-- Run through bootstrap.lua under the WinLua4 runtime and cqueues.
local cq = require("cqueues").new()
local json = require("web.json")
local command, port = arg[1], tonumber(arg[2])
assert(command and port, "Usage: client.lua COMMAND PORT [arguments]")
local token = assert(os.getenv("WINLUA_JOB_TOKEN"), "Set WINLUA_JOB_TOKEN")
local function read(path)
    local file = assert(io.open(assert(path), "rb"))
    local bytes = assert(file:read("*a"))
    file:close()
    return bytes
end
cq:wrap(function()
    local client = require("studio.job_client").new({port=port, token=token})
    local result
    if command == "create" then
        result = client:create(assert(arg[3]), assert(arg[4]), assert(arg[5]))
    elseif command == "upload" then
        result = client:upload(assert(arg[3]), assert(arg[4]), read(arg[5]), assert(arg[6]))
    elseif command == "submit" then result = client:submit(assert(arg[3]))
    elseif command == "poll" then result = client:poll(assert(arg[3]))
    elseif command == "trace" then result = client:trace(assert(arg[3]))
    elseif command == "download" then
        local bytes, descriptor = client:download(assert(arg[3]), assert(arg[4]))
        local file = assert(io.open(assert(arg[5]), "wb"))
        assert(file:write(bytes))
        assert(file:close())
        result = descriptor
    else error("Commands: create, upload, submit, poll, trace, download") end
    print(json.encode(result))
end)
assert(cq:loop())
