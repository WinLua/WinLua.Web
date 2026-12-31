-- Client methods run in a cqueues coroutine when using the HTTP transport.
local json = require("web.json")
local M = {}
local MAX_OUTPUT_BYTES = 16 * 1024 * 1024
local function segment(s)
    assert(type(s) == "string" and #s <= 96 and s:match("^[%w][%w_.-]*$"), "Invalid path segment")
    return s
end
function M.new(options)
    local request = options.request or require("studio.http_client").request
    local sha = options.sha256 or require("web_native").sha256
    assert(type(options.token) == "string" and #options.token > 0 and not options.token:find("[%c%s]"))
    local max_output = options.max_output_bytes or MAX_OUTPUT_BYTES
    assert(math.type(max_output) == "integer" and max_output >= 0 and max_output <= MAX_OUTPUT_BYTES,
        "Invalid Studio output byte limit")
    local client = {}
    local function call(method, path, body, headers, max)
        headers = headers or {}
        headers.authorization = "Bearer " .. options.token
        local r = request({host=options.host or "127.0.0.1", port=assert(options.port),
            method=method, path=path, body=body, headers=headers, timeout=options.timeout}, max or 1048576)
        assert(r.status >= 200 and r.status < 300, "Job HTTP error " .. tostring(r.status) .. ": " .. (r.body or ""))
        return r
    end
    local function base(id) return "/api/jobs/" .. segment(id) end
    local function decoded(r) return json.decode(r.body) end
    function client:create(key, model, operation)
        return decoded(call("POST", "/api/jobs", json.encode({schema_version=1, submission_key=key,
            model=model, operation=operation}), {["content-type"]="application/json"}))
    end
    function client:upload(id, name, bytes, media)
        return decoded(call("PUT", base(id) .. "/inputs/" .. segment(name), bytes,
            {["content-type"]=media, ["x-content-sha256"]=sha(bytes)}))
    end
    function client:submit(id) return decoded(call("POST", base(id) .. "/submit")) end
    function client:poll(id) return decoded(call("GET", base(id))) end
    function client:trace(id) return decoded(call("GET", base(id) .. "/trace")) end
    function client:download(id, name)
        segment(name)
        local job = self:poll(id)
        assert(job.status == "succeeded", "Job has no successful result")
        local descriptor
        for _, item in ipairs(job.outputs) do if item.name == name then descriptor = item end end
        assert(descriptor, "Output not found")
        assert(math.type(descriptor.length) == "integer" and descriptor.length >= 0
            and descriptor.length <= max_output, "Output exceeds Studio download limit")
        local r = call("GET", base(id) .. "/outputs/" .. name, nil, nil, descriptor.length)
        assert(#r.body == descriptor.length and sha(r.body) == descriptor.digest
            and r.headers["x-content-sha256"] == descriptor.digest, "Output verification failed")
        return r.body, descriptor
    end
    return client
end
return M
