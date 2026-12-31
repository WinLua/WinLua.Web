-- Run the isolated remote fixture using the verified checked-in bundle.
local entries = dofile("tests/fixtures/studio/model/loader.lua").load()
local entry = assert(entries["chat-remote"])
local native = require("web_native")
local bundle = require("studio.bundle")
local manifest = bundle.verify(entry.manifest, entry.artifacts, native.sha256)
local identity = {model_id=manifest.model_id, version=manifest.version, digest=bundle.hash(native.sha256, entry.manifest)}
local port=assert(tonumber(arg[1]), "Usage: model_service_server PORT [STOP_FILE]")
local stop=arg[2]
require("web.transport").serve(require("examples.studio.model_service").app(identity), {
    port=port, max_body=1024*1024, max_connections=32,
    on_listen=function(bound) print("Model service listening on 127.0.0.1:"..bound); io.stdout:flush() end,
    should_stop=stop and function()
        local f=io.open(stop,"rb"); if f then f:close(); return true end
    end
})
