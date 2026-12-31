local json = require("web.json")
local bundle = require("studio.bundle")
local registry = require("studio.registry").new({digest=require("web_native").sha256})
local numeric = require("studio.numeric").new(registry)
local generation = require("studio.generation")
local fixtures = dofile("tests/fixtures/studio/model/loader.lua")
local entries, pins = fixtures.load(), {}
for name, entry in pairs(entries) do
    local pin=registry:register(entry.manifest, entry.artifacts)
    local spec=entry.spec
    spec.replay=function(b,a)
        if b.operation=="predict" then return numeric:replay(b,a) end
        return generation.fixture_replay(b)
    end
    registry:promote(name, pin, spec)
    pins[name]=registry:resolve(name, json.decode(entry.manifest).operation)
end
local svm=pins["svm-a"]
local b=registry:bundle(svm)
local rows=b.reference.inputs.rows
local function csv_quote(s) return '"' .. s:gsub('"','""') .. '"' end
local lines, names={},{}
for i,v in ipairs(b.feature_order) do names[i]=csv_quote(v) end
lines[1]=table.concat(names,",")
for _, row in ipairs(rows) do
    local fields={}
    for i,v in ipairs(row) do fields[i]=tostring(v) end
    lines[#lines+1]=table.concat(fields,",")
end
local outputs, actual=numeric:execute(svm,{["input.csv"]={media_type="text/csv",bytes=table.concat(lines,"\n")}})
assert(actual.backend=="cpu" and actual.deployment_id==svm.deployment_id)
assert(bundle.equal(b.reference.outputs,json.decode(outputs["output.json"].bytes),b.reference.tolerance))
assert(not pcall(numeric.execute,numeric,svm,{["input.csv"]={media_type="text/csv",bytes="bad\n1"}}))
local cnn=pins.cnn
local cb=registry:bundle(cnn)
local co=numeric:execute(cnn,{["input.json"]={media_type="application/json",bytes=json.encode(cb.reference.inputs)}})
assert(bundle.equal(cb.reference.outputs,json.decode(co["output.json"].bytes),cb.reference.tolerance))
local selector=require("studio.model_selection").new(registry,{"chat-local","chat-remote"},"chat-local")
assert(selector:resolve("chat-local").version==pins["chat-local"].version)
assert(not pcall(selector.resolve,selector,"unknown"))
local gen=generation.new(registry,{locals={chat=generation.fixture}})
local pin=selector:resolve("chat-local")
local a=gen:submit_messages(pin,{{role="user",content="hello"}},96)
local c=gen:submit_messages(pin,{{role="user",content="hello"}},96)
assert(a:poll() and c:poll())
a:close(); c:close()
assert(select(2,a:poll()) and select(2,c:poll()))
-- Identity mismatches must be rejected before generation starts.
local service=require("examples.studio.model_service").app(pins["chat-remote"])
local response={}
function response:send(status, body) self.status,self.body=status,body; return true end
function response:start(status) self.status=status; return true end
function response:finish() return true end
local pin_remote=pins["chat-remote"]
service:handle({method="POST",target="/generate",headers={["content-type"]="application/json"},
    body=json.encode({model_id=pin_remote.model_id,version=pin_remote.version,digest="wrong",
        messages={{role="user",content="hello"}},limit=96})},response)
assert(response.status==400)
print("Studio routing checks passed")
