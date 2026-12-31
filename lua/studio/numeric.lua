local json = require("web.json")
local M = {}
local Numeric = {}
Numeric.__index = Numeric
local function finite(n)
    return type(n) == "number" and math.abs(n) < math.huge
end
local function vector(v, size)
    assert(type(v) == "table" and #v > 0 and (not size or #v == size), "invalid vector size")
    for _, n in ipairs(v) do assert(finite(n), "invalid vector value") end
    return v
end
local function calculate(bundle, artifacts, input)
    local model = json.decode(assert(artifacts["model.json"]))
    local prep = json.decode(assert(artifacts["preprocessing.json"]))
    local mean = vector(prep.mean)
    local scale = vector(prep.scale, #mean)
    for _, n in ipairs(scale) do assert(n ~= 0, "zero preprocessing scale") end
    assert(type(input.rows) == "table" and #input.rows > 0 and #input.rows <= 10000, "invalid rows")
    local predictions, scores = json.array(), json.array()
    if model.kind == "svm-rbf" then
        assert(finite(model.gamma) and model.gamma > 0 and finite(model.intercept), "invalid SVM")
        assert(type(model.support_vectors) == "table" and #model.support_vectors > 0, "invalid support vectors")
        vector(model.dual_coef, #model.support_vectors)
        assert(type(model.labels) == "table" and #model.labels == 2, "invalid labels")
        for _, v in ipairs(model.support_vectors) do vector(v, #mean) end
    elseif model.kind == "cnn-conv1d" then
        vector(model.kernel)
        assert(#model.kernel <= #mean and finite(model.bias), "invalid convolution")
    else error("unsupported numeric model") end
    for _, row in ipairs(input.rows) do
        vector(row, #mean)
        local x = {}
        for j = 1, #mean do x[j] = (row[j] - mean[j]) / scale[j] end
        local score
        if model.kind == "svm-rbf" then
            score = model.intercept
            for i, support in ipairs(model.support_vectors) do
                local distance = 0
                for j = 1, #x do distance = distance + (x[j] - support[j]) ^ 2 end
                score = score + model.dual_coef[i] * math.exp(-model.gamma * distance)
            end
            predictions[#predictions+1] = model.labels[score >= 0 and 2 or 1]
        else
            score = 0
            for start = 1, #x - #model.kernel + 1 do
                local value = model.bias
                for j, weight in ipairs(model.kernel) do value = value + weight * x[start+j-1] end
                score = math.max(score, value)
            end
            predictions[#predictions+1] = score >= 0.5 and 1 or 0
        end
        assert(finite(score), "nonfinite score")
        scores[#scores+1] = score
    end
    return {predictions=predictions, scores=scores}
end
function M.new(registry) return setmetatable({registry=registry}, Numeric) end
function Numeric:replay(bundle, artifacts)
    return calculate(bundle, artifacts, bundle.reference.inputs)
end
local function csv_line(line)
    local fields, i = {}, 1
    while true do
        local field = ""
        if line:sub(i,i) == '"' then
            i=i+1
            while true do
                local stop=assert(line:find('"',i,true), "unterminated CSV field")
                field=field..line:sub(i,stop-1)
                i=stop+1
                if line:sub(i,i) ~= '"' then break end
                field=field..'"'; i=i+1
            end
        else
            local stop=line:find(",",i,true) or #line+1
            field=line:sub(i,stop-1); i=stop
        end
        fields[#fields+1]=field
        if i > #line then break end
        assert(line:sub(i,i)==",", "invalid CSV separator")
        i=i+1
    end
    return fields
end
local function csv(bytes, features)
    local lines={}
    for raw in (bytes.."\n"):gmatch("(.-)\n") do
        local line=raw:gsub("\r$","")
        if line~="" then lines[#lines+1]=line end
    end
    assert(#lines>=2 and #lines<=10001, "invalid CSV row count")
    local header=csv_line(lines[1])
    assert(#header==#features, "invalid CSV header size")
    for i, name in ipairs(features) do assert(header[i]==name, "CSV feature order mismatch") end
    local rows={}
    for n=2,#lines do
        local row=csv_line(lines[n])
        assert(#row==#features, "invalid CSV row size")
        for i, value in ipairs(row) do
            row[i]=assert(tonumber(value), "invalid CSV number")
        end
        rows[#rows+1]=row
    end
    return {rows=rows}
end
function Numeric:execute(pin, inputs)
    assert(pin.backend=="cpu" and (pin.adapter=="svm-cpu" or pin.adapter=="cnn-cpu"),
        "unsupported numeric deployment")
    local bundle, artifacts = self.registry:bundle(pin)
    local data
    if inputs["input.csv"] then
        local input=inputs["input.csv"]
        assert(input.media_type=="text/csv", "expected CSV input")
        data=csv(input.bytes,assert(bundle.feature_order))
    else
        local input=assert(inputs["input.json"], "missing input.json")
        assert(input.media_type=="application/json", "expected JSON input")
        data=json.decode(input.bytes)
    end
    local result = calculate(bundle, artifacts, data)
    return {["output.json"]={bytes=json.encode(result), media_type="application/json"}},
        {backend="cpu",deployment_id=pin.deployment_id}
end
return M
