-- Benign in-memory response fixtures. Run with the normal Studio Lua paths.
local cq = require("cqueues")
local json = require("web.json")
local chunks, closed, options
local original_client = package.loaded["studio.http_client"]
package.loaded["studio.http_client"] = {open=function(o)
    options = o
    assert(o.max_bytes == 1024*1024)
    local i = 0
    return {status=200, read_chunk=function()
        i=i+1
        return chunks[i]
    end, close=function() closed=true end}
end}
local generation = require("studio.generation")
local pin = {adapter="chat-remote", model_id="fixture", version="v", digest="d"}
local function frame(t) return json.encode(t).."\n" end
local function run(input, expected_error)
    chunks, closed = input, false
    local loop = cq.new()
    loop:wrap(function()
        local g = generation.new(nil, {remotes={fixture={host="127.0.0.1", port=1, timeout=1}}})
        local ticket = g:submit_messages(pin, {}, 10)
        local output, deadline = {}, cq.monotime()+2
        while cq.monotime()<deadline do
            local ok, part, done = pcall(ticket.poll, ticket)
            if not ok then
                assert(expected_error and tostring(part):find(expected_error, 1, true), tostring(part))
                ticket:close()
                return
            end
            if part then output[#output+1]=part end
            if done then
                assert(not expected_error, "expected failure")
                assert(table.concat(output)=="hello")
                ticket:close()
                return
            end
            cq.sleep(0.001)
        end
        error("fixture timed out")
    end)
    assert(loop:loop())
    assert(closed and options)
end
run({frame({text="he",done=false})..frame({text=""}), frame({text="llo"})..frame({done=true})})
run({frame({done=true})..frame({done=true})}, "after completion")
run({frame({done=true})..frame({text="late"})}, "after completion")
run({frame({text="partial"})}, "before completion")
run({frame({done=false})}, "invalid remote frame")
run({frame({done=true,text="mixed"})}, "invalid remote completion")
run({string.rep(frame({text=""}),8193)}, "frame count")
local large = frame({text=string.rep("a",60000)})
-- Consume queued text while the producer advances.
run({large,large,large,large,large}, "text exceeds")
run({string.rep("x",65537)}, "frame exceeds")

-- Closing a ticket wakes a producer blocked by queue backpressure.
chunks, closed = {large,large,large}, false
local loop = cq.new()
loop:wrap(function()
    local g = generation.new(nil, {remotes={fixture={host="127.0.0.1",port=1,timeout=1}}})
    local ticket = g:submit_messages(pin, {}, 10)
    cq.sleep(0.01)
    ticket:close()
    cq.sleep(0.01)
    local part, done = ticket:poll()
    assert(part==nil and done and closed)
end)
assert(loop:loop())

-- A stalled consumer cannot hold the producer beyond its deadline.
chunks, closed = {large, large}, false
loop = cq.new()
loop:wrap(function()
    local g = generation.new(nil, {remotes={fixture={host="127.0.0.1",port=1,timeout=0.02}}})
    local ticket = g:submit_messages(pin, {}, 10)
    cq.sleep(0.04)
    local ok, err = pcall(ticket.poll, ticket)
    assert(not ok and tostring(err):find("timed out", 1, true) and closed)
    ticket:close()
end)
assert(loop:loop())
loop:close()
package.loaded["studio.http_client"] = original_client
print("studio generation limits: passed")
