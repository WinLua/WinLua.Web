local cq = require("cqueues")
local web = require("web")
local transport = require("web.transport")
local api = require("web.openai")
local templates = require("examples.openai.prompt")

local port = assert(tonumber(arg[1] or "8081"), "Invalid port")
local stop_file = arg[2]
local function bounded(name, default, minimum, maximum)
    local value = math.tointeger(tonumber(os.getenv(name) or tostring(default)))
    assert(value and value >= minimum and value <= maximum, "Invalid " .. name)
    return value
end
local context = bounded("WEB_OPENAI_CONTEXT", 4096, 256, 32768)
local output = bounded("WEB_OPENAI_MAX_TOKENS", 128, 1, context-1)
local slots = bounded("WEB_OPENAI_SLOTS", 1, 1, 8)
local threads = bounded("WEB_OPENAI_THREADS", 4, 1, 32)
local template = assert(templates[os.getenv("WEB_OPENAI_TEMPLATE") or "chatml"], "Unknown GGUF prompt template")
local tool_stream = os.getenv("WEB_OPENAI_TOOL_STREAM") or "incremental"
assert(tool_stream == "incremental" or tool_stream == "buffered", "Invalid WEB_OPENAI_TOOL_STREAM")
local inference = require("torch").inference
local model = inference.open_gguf(assert(os.getenv("WEB_GGUF"), "Set WEB_GGUF"), context)
local worker = model:batch(slots, threads, false, false)
assert(worker.submit_formatted, "Build Torch-N with GgufBatch.submit_formatted support")
local app = web.new({clock = cq.monotime})
api.mount(app, {
    model = os.getenv("WEB_OPENAI_MODEL") or "torch-n-local",
    max_output = output, deadline = 180, clock = cq.monotime, sleep = cq.sleep,
    prepare = template.format, parse = template.parse,
    stream_parse = tool_stream == "incremental" and template.stream_parse or nil,
    subscribe = require("web.generation_wait").configure(inference.supports_wakeup),
    submit = function(prompt, limit) return worker:submit_formatted(prompt, limit) end
})
transport.serve(app, {
    port = port, max_body = 1024 * 1024, max_connections = 32,
    on_listen = function(bound)
        print(("Listening on http://127.0.0.1:%d"):format(bound))
        io.stdout:flush()
    end,
    should_stop = stop_file and function()
        local file = io.open(stop_file, "rb")
        if file then file:close(); return true end
    end
})
