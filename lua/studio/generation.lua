local cq = require("cqueues")
local condition = require("cqueues.condition")
local json = require("web.json")
local M = {}
local Generation = {}
Generation.__index = Generation

-- Independent per-generation limits; token counts do not bound frame counts.
local limits = {wire_bytes=1024*1024, text_bytes=256*1024, frames=8192,
    frame_bytes=65536, queue_bytes=65536, queue_items=128}

-- A deterministic, paced model used only for integration qualification.
function M.fixture(messages, limit, pin)
    local text = "Hello from " .. assert(pin.version)
    local end_at = utf8.offset(text, math.min(limit*3+1, utf8.len(text)+1)) or #text+1
    text = text:sub(1,end_at-1)
    local pos, due, closed = 1, cq.monotime(), false
    return {
        poll=function()
            if closed or pos > #text then return nil, true end
            if cq.monotime() < due then return nil, false end
            local next_pos = utf8.offset(text, 2, pos) or #text+1
            local part = text:sub(pos, next_pos-1)
            pos, due = next_pos, cq.monotime()+0.12
            return part, pos > #text, true
        end,
        close=function() closed=true end
    }
end

local function remote(endpoint, pin, messages, limit)
    local signal = condition.new()
    local queue, head, tail, size = {}, 1, 0, 0
    local closed, done, failure, response, socket = false, false, nil, nil, nil
    local timeout = endpoint.timeout or 30
    assert(type(timeout)=="number" and timeout>0 and timeout<math.huge, "invalid generation timeout")
    local deadline = cq.monotime() + timeout
    local function remaining()
        local seconds = deadline - cq.monotime()
        assert(seconds>0, "remote generation timed out")
        return seconds
    end
    local ticket = {}
    function ticket:poll()
        if failure then error(failure, 0) end
        if head <= tail then
            local part = queue[head]
            queue[head], head, size = nil, head+1, size-#part
            signal:signal()
            return part, done and head > tail, true
        end
        return nil, done or closed
    end
    function ticket:close()
        if closed then return end
        closed = true
        queue, head, tail, size = {}, 1, 0, 0
        if response then pcall(response.close, response) end
        if socket then pcall(socket.close, socket) end
        signal:signal()
    end
    function ticket:wait(timeout) return signal:wait(timeout) end
    local loop = assert(cq.running(), "remote generation requires a cqueues controller")
    loop:wrap(function()
        local ok, err = pcall(function()
            if closed then return end
            local client = require("studio.http_client")
            response = client.open({
                host=endpoint.host, port=endpoint.port, method="POST", path="/generate",
                headers={["content-type"]="application/json"},
                body=json.encode({model_id=pin.model_id, version=pin.version, digest=pin.digest,
                    messages=messages, limit=limit}), timeout=remaining(), max_bytes=limits.wire_bytes,
                on_socket=function(s) socket=s; if closed then s:close() end end
            })
            if closed then return end
            assert(response.status == 200, "remote generation rejected")
            local pending, frames, bytes, completed = "", 0, 0, false
            while not closed do
                remaining()
                local chunk = response:read_chunk()
                if not chunk then break end
                pending = pending .. chunk
                local offset = 1
                while true do
                    local e = pending:find("\n", offset, true)
                    if not e then
                        pending = pending:sub(offset)
                        assert(#pending <= limits.frame_bytes, "remote frame exceeds limit")
                        break
                    end
                    assert(e-offset <= limits.frame_bytes, "remote frame exceeds limit")
                    frames=frames+1
                    assert(frames<=limits.frames, "remote frame count exceeds limit")
                    assert(not completed, "remote frame after completion")
                    local frame = json.decode(pending:sub(offset,e-1))
                    offset=e+1
                    assert(type(frame)=="table", "invalid remote frame")
                    if frame.done == true then
                        assert(frame.text==nil, "invalid remote completion")
                        completed=true
                    else
                        assert((frame.done==nil or frame.done==false) and type(frame.text)=="string",
                            "invalid remote frame")
                        bytes=bytes+#frame.text
                        assert(bytes<=limits.text_bytes, "remote text exceeds limit")
                        -- Empty frames still consume the frame budget.
                        if #frame.text>0 then
                            while not closed and (size+#frame.text>limits.queue_bytes
                                or tail-head+1>=limits.queue_items) do
                                signal:wait(remaining())
                            end
                            if closed then return end
                            remaining()
                            tail=tail+1; queue[tail]=frame.text; size=size+#frame.text
                            signal:signal()
                        end
                    end
                end
            end
            if not closed then
                assert(completed and pending=="", "remote stream ended before completion")
                remaining()
            end
        end)
        if response then pcall(response.close, response) end
        if not ok and not closed then failure=tostring(err) end
        done=true
        signal:signal()
    end)
    return ticket
end

function M.new(registry, options)
    return setmetatable({registry=registry, options=options or {}}, Generation)
end
function Generation:submit_messages(pin, messages, limit)
    if pin.adapter == "chat-remote" then
        local endpoint = assert((self.options.remotes or {})[pin.model_id], "remote endpoint not configured")
        return remote(endpoint, pin, messages, limit)
    end
    assert(pin.adapter == "chat-local", "unsupported generation adapter")
    local provider = (self.options.locals or {})[pin.model_id]
    assert(provider, "local model not configured")
    return provider(messages, limit, pin)
end
function M.fixture_replay(bundle)
    return {text="Hello from " .. bundle.version}
end
return M
