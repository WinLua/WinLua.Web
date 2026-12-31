-- Only these first-party files are shipped in the local sample archives.
-- Keys identify inventory entries. Values are relative to the project root.
function modules(profile)
    assert(profile=="minimal" or profile=="password" or profile=="torch","Unknown Web profile")
    local result={"init","views","json","transport","http1_socket","origin","log","metrics",
        "health","websocket","generation_limit","generation_wait","openai"}
    if profile~="minimal" then
        table.insert(result,"auth")
        table.insert(result,"sqlite")
    end
    return result
end
function files(profile)
    local modules=modules(profile)
    local result={["web/bootstrap.lua"]="bootstrap.lua", ["web/site.lua"]="examples/site/server.lua"}
    if profile~="minimal" then
        result["web-native/web_native.so"]="build/modules/web_native.so"
        for _,name in ipairs({"account.lua","controller.lua","inference.lua","providers.lua",
            "server.lua","store.lua","views/index.lp","public/chat.js","public/chat.css"}) do
            result["chat/"..name]="examples/chat/"..name
        end
    end
    for _,name in ipairs(modules) do
        local file="lua/web/"..name..".lua"
        result["web/"..file]=file
    end
    return result
end
