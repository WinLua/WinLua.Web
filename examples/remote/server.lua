local cq = require("cqueues")
local web = require("web")
local transport = require("web.transport")
local origins = require("web.origin")

local database = assert(arg[1], "Usage: remote DATABASE [PORT [STOP_FILE]]")
local port, stop = tonumber(arg[2] or "8090"), arg[3]
local chat_origin = assert(os.getenv("WEB_CHAT_ORIGIN"), "Set WEB_CHAT_ORIGIN")
local api_origin = assert(os.getenv("WEB_API_ORIGIN"), "Set WEB_API_ORIGIN")
local chat_host = origins.https_authority(chat_origin)
local api_host = origins.https_authority(api_origin)
assert(chat_host:gsub(":%d+$", "") ~= api_host:gsub(":%d+$", ""),
    "chat and API require distinct hostnames")

local function bounded(name, default, minimum, maximum)
    local value = math.tointeger(tonumber(os.getenv(name) or tostring(default)))
    assert(value and value >= minimum and value <= maximum, "invalid " .. name)
    return value
end

local slots = bounded("WEB_OPENAI_SLOTS", 4, 1, 16)
local context = bounded("WEB_OPENAI_CONTEXT", 4096, 128, 32768)
local threads = bounded("WEB_OPENAI_THREADS", 4, 1, 32)
local per_user = bounded("WEB_USER_GENERATIONS", math.min(2, slots), 1, slots * 2)
local max_output = bounded("WEB_OPENAI_MAX_TOKENS", 128, 1, context - 1)
local template = assert(require("examples.openai.prompt")[os.getenv("WEB_OPENAI_TEMPLATE") or "qwen"],
    "unknown GGUF prompt template")
local tool_stream = os.getenv("WEB_OPENAI_TOOL_STREAM") or "incremental"
assert(tool_stream == "incremental" or tool_stream == "buffered", "invalid WEB_OPENAI_TOOL_STREAM")

local inference = require("torch").inference
local model = inference.open_gguf(assert(os.getenv("WEB_GGUF"), "Set WEB_GGUF"), context)
local worker = model:batch(slots, threads, false, false)
assert(worker.submit_messages and worker.submit_formatted, "Torch-N needs both GGUF submission methods")
local subscribe = require("web.generation_wait").configure(inference.supports_wakeup)

local store, auth = require("examples.chat.providers")({path = database, origin = chat_origin})
local repository = require("examples.remote.repository").new(store.db)
local acquire = require("web.generation_limit").new(per_user)
local chat_model = {
    subscribe = subscribe,
    submit_messages = function(_, messages, limit) return worker:submit_messages(messages, limit) end
}
local chat = require("examples.chat.app")(store, auth, chat_model, "gguf", slots * 2, acquire)
local api = web.new({clock = cq.monotime, logger = function(event)
    if not event.ok then io.stderr:write("API request failed (", event.id, ")\n") end
end})
require("web.openai").mount(api, {
    model = os.getenv("WEB_OPENAI_MODEL") or "torch-n-local",
    max_output = max_output, deadline = 180, clock = cq.monotime, sleep = cq.sleep,
    prepare = template.format, parse = template.parse,
    stream_parse = tool_stream == "incremental" and template.stream_parse or nil,
    subscribe = subscribe,
    submit = function(prompt, limit) return worker:submit_formatted(prompt, limit) end
}, require("examples.remote.access").new(repository, acquire, cq.monotime))

local ok, failure = pcall(transport.serve, nil, {
    port = port, https_sites = {[chat_origin] = chat, [api_origin] = api},
    max_body = 1024 * 1024, max_connections = 64,
    on_listen = function(bound)
        store:recover()
        repository:recover()
        print(("HTTPS upstream listening on 127.0.0.1:%d"):format(bound))
        io.stdout:flush()
    end,
    should_stop = stop and function()
        local file = io.open(stop, "rb")
        if file then file:close(); return true end
    end
})
store:close()
if not ok then error(failure, 0) end
