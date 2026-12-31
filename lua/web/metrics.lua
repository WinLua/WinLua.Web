-- Per-application, in-memory metrics. Only fixed labels are retained.
local M = {}
local Metrics = {}
Metrics.__index = Metrics

local methods = {GET=true, HEAD=true, POST=true, PUT=true, PATCH=true,
    DELETE=true, OPTIONS=true}
local outcomes = {completed=true, aborted=true, error=true, rejected=true}
local bounds = {0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10}

local function copy(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, item in pairs(value) do result[key] = copy(item) end
    return result
end

function M.new()
    local by_method, by_status, by_outcome, buckets = {}, {}, {}, {}
    for method in pairs(methods) do by_method[method] = 0 end
    by_method.other = 0
    for _, key in ipairs({"1xx", "2xx", "3xx", "4xx", "5xx", "unknown"}) do by_status[key] = 0 end
    for outcome in pairs(outcomes) do by_outcome[outcome] = 0 end
    for i, bound in ipairs(bounds) do buckets[i] = {le_seconds=bound, count=0} end
    return setmetatable({_data={
        requests_total=0, in_flight_requests=0, in_flight_streams=0, active_websockets=0,
        methods=by_method, status_classes=by_status, outcomes=by_outcome,
        latency={count=0, sum_seconds=0, max_seconds=0, buckets=buckets}
    }}, Metrics)
end

function Metrics:begin(method)
    local d = self._data
    d.requests_total = d.requests_total + 1
    d.in_flight_requests = d.in_flight_requests + 1
    local label = methods[method] and method or "other"
    d.methods[label] = d.methods[label] + 1
    return {owner=self}
end

function Metrics:stream(token)
    if not token or token.owner ~= self or token.finished or token.streaming then return end
    token.streaming = true
    self._data.in_flight_streams = self._data.in_flight_streams + 1
end

function Metrics:upgrade(token)
    if not token or token.owner ~= self or token.finished or token.upgraded then return end
    token.upgraded = true
    self._data.active_websockets = self._data.active_websockets + 1
end

function Metrics:close(token)
    if not token or token.owner ~= self or not token.upgraded or token.closed then return end
    token.closed = true
    self._data.active_websockets = self._data.active_websockets - 1
end

function Metrics:finish(token, result)
    if not token or token.owner ~= self or token.finished then return end
    token.finished = true
    result = result or {}
    local d = self._data
    d.in_flight_requests = d.in_flight_requests - 1
    if token.streaming then d.in_flight_streams = d.in_flight_streams - 1 end
    local status = result.status
    local class = type(status) == "number" and math.type(status) == "integer" and
        status >= 100 and status <= 599 and (tostring(status // 100) .. "xx") or "unknown"
    d.status_classes[class] = d.status_classes[class] + 1
    local outcome = outcomes[result.outcome] and result.outcome or "error"
    d.outcomes[outcome] = d.outcomes[outcome] + 1
    local elapsed = result.elapsed
    if type(elapsed) == "number" and elapsed >= 0 and elapsed < math.huge then
        local latency = d.latency
        latency.count = latency.count + 1
        latency.sum_seconds = latency.sum_seconds + elapsed
        latency.max_seconds = math.max(latency.max_seconds, elapsed)
        for _, bucket in ipairs(latency.buckets) do
            if elapsed <= bucket.le_seconds then bucket.count = bucket.count + 1 end
        end
    end
end

function Metrics:snapshot()
    return copy(self._data)
end

return M
