local M = {defaults={svm="svm-a",cnn="cnn",["local-chat"]="chat-local",["remote-chat"]="chat-remote"}}
function M.load(root)
    root = root or "tests/fixtures/studio/model"
    local function read(path)
        local f = assert(io.open(path, "rb"))
        local bytes = f:read("*a")
        f:close()
        return bytes
    end
    local entries = {}
    for _, name in ipairs({"svm-a","svm-b","cnn","chat-local","chat-remote"}) do
        local dir = root .. "/" .. name
        local raw = read(dir .. "/bundle.json")
        local b = require("web.json").decode(raw)
        local artifacts = {}
        for _,d in ipairs(b.artifacts) do artifacts[d.name] = read(dir .. "/" .. d.name) end
        entries[name] = {manifest=raw,artifacts=artifacts,spec={
            id="deployment-" .. name,backend=b.backend,adapter=b.adapter,
            runtime="WinLua4 CPU reference fixture",target=b.backend,
            configuration={fixture=true}}}
    end
    return entries
end
return M
