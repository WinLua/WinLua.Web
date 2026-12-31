local json = require "web.json"
local views = require "web.views"
local logging = require "web.log"
local M = {}
local bad_input = {}
local defaults = {
    ["cache-control"] = "no-store",
    ["content-security-policy"] = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'",
    ["x-content-type-options"] = "nosniff"
}

local function decode(s, plus, path, multiline)
    local out, i = {}, 1
    while i <= #s do
        local c = s:sub(i,i)
        if c == "%" then
            local hex = s:sub(i+1,i+2)
            if #hex ~= 2 or not hex:match("^%x%x$") then error(bad_input, 0) end
            c = string.char(tonumber(hex, 16))
            if path and (c == "/" or c == "\\") then error(bad_input, 0) end
            i = i + 2
        elseif plus and c == "+" then c = " " end
        local allowed_control = multiline and (c == "\n" or c == "\r" or c == "\t")
        if c == "\0" or (path and c == "\\") or (c:byte() < 32 and not allowed_control) or c:byte() == 127 then error(bad_input, 0) end
        out[#out+1] = c
        i = i + 1
    end
    local value = table.concat(out)
    if not utf8.len(value) then error(bad_input, 0) end
    return value
end

local function pairs_decode(s, multiline)
    local result, count = {}, 0
    if s == "" then return result end
    for pair in (s .. "&"):gmatch("(.-)&") do
        count = count + 1
        if count > 100 then error(bad_input, 0) end
        local key, value = pair:match("^([^=]*)=(.*)$")
        if not key then key, value = pair, "" end
        key, value = decode(key, true), decode(value, true, false, multiline)
        if key == "" or result[key] ~= nil then error(bad_input, 0) end
        result[key] = value
    end
    return result
end

local function segments(path, registration)
    if type(path) ~= "string" or path:sub(1,1) ~= "/" or path:find("[?#]") then
        if registration then error("invalid route path", 3) end
        error(bad_input, 0)
    end
    if path == "/" then return {} end
    local parts = {}
    for raw in (path:sub(2) .. "/"):gmatch("(.-)/") do
        local part = raw
        if registration then
            if part == "" then error("empty route segment", 3) end
        else
            part = decode(part, false, true)
            if part == "." or part == ".." then error(bad_input, 0) end
        end
        parts[#parts+1] = part
    end
    return parts
end

local function pattern(path)
    local parts, names, score = segments(path, true), {}, 0
    for i, part in ipairs(parts) do
        if part:sub(1,1) == ":" then
            local name = part:match("^:([%a_][%w_]*)$")
            assert(name and not names[name], "invalid or repeated route parameter")
            names[name], parts[i] = true, {name=name}
        else score = score + 1 end
    end
    return parts, score
end

local function overlap(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do
        if type(a[i]) == "string" and type(b[i]) == "string" and a[i] ~= b[i] then return false end
    end
    return true
end

local function match(parts, path)
    if #parts ~= #path then return nil end
    local params = {}
    for i, part in ipairs(parts) do
        if type(part) == "string" then
            if part ~= path[i] then return nil end
        else
            if path[i] == "" then return nil end
            params[part.name] = path[i]
        end
    end
    return params
end

local function fields_with_defaults(fields, mime)
    local out = {}
    for k,v in pairs(defaults) do out[k] = v end
    if mime then out["content-type"] = mime end
    for k,v in pairs(fields or {}) do out[k:lower()] = v end
    return out
end

local Context = {}
Context.__index = function(self, key)
    if key == "cancelled" then return self.request.cancelled or false end
    return Context[key]
end
function Context:defer(fn)
    assert(type(fn) == "function")
    self._cleanup[#self._cleanup+1] = fn
end
function Context:form()
    if not self._form then
        local content_type = (self.request.headers["content-type"] or ""):lower()
        if not content_type:match("^application/x%-www%-form%-urlencoded%s*$") and
            not content_type:match("^application/x%-www%-form%-urlencoded%s*;") then error(bad_input, 0) end
        self._form = pairs_decode(self.request.body or "", true)
    end
    return self._form
end
function Context:send(status, body, mime, fields)
    local headers = fields_with_defaults(fields, mime or "text/plain; charset=utf-8")
    headers["x-request-id"] = self.id
    return self.response:send(status, body, headers)
end
function Context:error(status, message, fields)
    return self:send(status, message or "Request failed.\n", "text/plain; charset=utf-8", fields)
end
function Context:json(value, status, fields)
    return self:send(status or 200, json.encode(value), "application/json; charset=utf-8", fields)
end
function Context:render(name, data)
    return self:send(200, self._render(name, data or {}), "text/html; charset=utf-8")
end
function Context:redirect(location, status)
    assert(type(location) == "string" and location:sub(1,1) == "/" and location:sub(1,2) ~= "//" and
        not location:find("[#\\%c]"), "expected local redirect path")
    local path, query = location:match("^([^?]*)%??(.*)$")
    decode(path, false, true)
    decode(query, false, false)
    status = status or 303
    assert(status == 301 or status == 302 or status == 303 or status == 307 or status == 308, "invalid redirect status")
    return self:send(status, "", "text/plain; charset=utf-8", {location=location})
end
function Context:start(fields, status)
    local headers = fields_with_defaults(fields, "text/plain; charset=utf-8")
    headers["x-request-id"] = self.id
    return self.response:start(status or 200, headers)
end
function Context:write(chunk)
    local ok=self.response:write(chunk)
    if not ok then self.cancelled=true end
    return ok
end
function Context:finish() return self.response:finish() end
function Context:log(level, event, fields)
    local entry = {}
    for k,v in pairs(fields or {}) do entry[k] = v end
    entry.id, entry.level, entry.event = self.id, level, event
    if self._log then return self._log:emit(entry) end
    return false
end

local App = {}
App.__index = App
local function register(app, method, path, chain)
    assert(#chain > 0, "route needs a handler")
    for _, fn in ipairs(chain) do assert(type(fn) == "function", "expected route function") end
    local parts, score = pattern(path)
    for _, route in ipairs(app._routes) do
        if route.method == method and route.score == score and overlap(parts, route.parts) then
            error("ambiguous route: " .. method .. " " .. path, 3)
        end
    end
    app._routes[#app._routes+1] = {method=method, parts=parts, score=score, chain=chain, path=path}
    return app
end
function App:use(fn)
    assert(type(fn) == "function")
    self._middleware[#self._middleware+1] = fn
    return self
end
for _, method in ipairs({"get", "post", "put", "patch", "delete", "head", "options"}) do
    App[method] = function(self, path, ...)
        return register(self, method:upper(), path, {...})
    end
end

local function join(prefix, path)
    assert(type(path) == "string" and path:sub(1,1) == "/", "expected absolute route")
    if prefix == "" then return path end
    if path == "/" then return prefix end
    return prefix .. path
end
local function group(app, prefix, inherited, extra)
    local scope = {}
    for _, method in ipairs({"get", "post", "put", "patch", "delete", "head", "options"}) do
        scope[method] = function(_, path, ...)
            local chain = {}
            for _, fn in ipairs(inherited) do chain[#chain+1] = fn end
            for _, fn in ipairs({...}) do chain[#chain+1] = fn end
            return register(app, method:upper(), join(prefix, path), chain)
        end
    end
    function scope:group(path, ...)
        local args, chain = {...}, {}
        for _, fn in ipairs(inherited) do chain[#chain+1] = fn end
        for i=1,#args-1 do assert(type(args[i]) == "function"); chain[#chain+1] = args[i] end
        local child = group(app, join(prefix, path), chain)
        assert(type(args[#args]) == "function", "expected group callback")
        args[#args](child)
    end
    return scope
end
function App:group(prefix, ...)
    local args, chain = {...}, {}
    for i=1,#args-1 do assert(type(args[i]) == "function"); chain[#chain+1] = args[i] end
    assert(type(args[#args]) == "function", "expected group callback")
    args[#args](group(self, prefix == "/" and "" or prefix, chain))
    return self
end
function App:asset(path, mime, bytes)
    assert(type(mime) == "string" and type(bytes) == "string")
    return self:get(path, function(ctx) return ctx:send(200, bytes, mime) end)
end

function App:ws(path, authorize, handler, options)
    assert(type(authorize) == "function" and type(handler) == "function", "expected upgrade callbacks")
    options = options or {}
    local function bound(v, default, max)
        v = v or default
        assert(type(v) == "number" and v > 0 and v <= max, "invalid WebSocket limit")
        return v
    end
    local settings = {origins=options.origins, allow_no_origin=options.allow_no_origin == true,
        max_message=bound(options.max_message, 65536, 16777216),
        max_fragments=bound(options.max_fragments, 64, 4096),
        idle_timeout=bound(options.idle_timeout, 30, 3600)}
    if settings.origins then
        assert(type(settings.origins) == "table")
        for _, value in ipairs(settings.origins) do
            assert(type(value) == "string" and value ~= "" and value ~= "null")
        end
    end
    register(self, "WEBSOCKET", path, {function(ctx)
        if not ctx.response:check_upgrade(settings) then return ctx:error(403, "Forbidden.\n") end
        local allowed = authorize(ctx)
        if ctx.response.started then return end
        if not allowed then
            if not ctx.response.started then return ctx:error(403, "Forbidden.\n") end
            return
        end
        local ws = ctx.response:upgrade(settings, ctx._ws_revalidate)
        if ws then return handler(ctx, ws) end
    end})
    return self
end

function App:handle(req, res)
    self._sequence = self._sequence + 1
    local started = self._clock()
    local id = req.id or ("%x-%x"):format(math.floor(started * 1000000), self._sequence)
    local ctx = setmetatable({services=self.services, params={}, query={}, request=req, response=res,
        _cleanup={}, _render=self._render, _log=self._log, id=id}, Context)
    local function dispatch()
        if req.target:find("#", 1, true) then error(bad_input, 0) end
        local path, query = req.target:match("^([^?]*)%??(.*)$")
        local parts = segments(path, false)
        ctx.query = pairs_decode(query)
        local best, params, allow = nil, nil, {}
        for _, route in ipairs(self._routes) do
            local found = match(route.parts, parts)
            if found then
                if route.method ~= "WEBSOCKET" then allow[route.method] = true end
                if route.method == "GET" then allow.HEAD = true end
                if (req.websocket and route.method == "WEBSOCKET") or
                    (not req.websocket and route.method ~= "WEBSOCKET" and (route.method == req.method or (req.method == "HEAD" and route.method == "GET"))) then
                    if not best or route.score > best.score or
                        (route.score == best.score and route.method == req.method) then best, params = route, found end
                end
            end
        end
        local terminal
        if not best then
            local methods = {}
            for method in pairs(allow) do methods[#methods+1] = method end
            table.sort(methods)
            terminal = function()
                if #methods == 0 then return ctx:error(404, "Not found.\n") end
                return ctx:error(405, "Method not allowed.\n", {allow=table.concat(methods, ", ")})
            end
        end
        ctx.params = params or {}
        if best then req.route = best.path end
        local chain = {}
        for _, fn in ipairs(self._middleware) do chain[#chain+1] = fn end
        for _, fn in ipairs(best and best.chain or {terminal}) do chain[#chain+1] = fn end
        local function run(i)
            local fn = chain[i]
            if not fn then return end
            local called = false
            return fn(ctx, function()
                assert(not called, "next called twice")
                called = true
                return run(i+1)
            end)
        end
        return run(1)
    end
    local function cleanup()
        local success = true
        while #ctx._cleanup > 0 do
            local fn = table.remove(ctx._cleanup)
            if not pcall(fn) then success = false end
        end
        return success
    end
    -- A closed suspended coroutine must release resources as well.
    local guard <close> = setmetatable({}, {__close=cleanup})
    local ok, err = xpcall(dispatch, function(e) return e end)
    if not cleanup() and ok then ok, err = false, "cleanup failed" end
    if self._logger then
        pcall(self._logger, {id=id, method=req.method, elapsed=self._clock()-started, ok=ok})
    end
    if not ok then
        if res.started then error("response interrupted", 0) end
        if err == bad_input then return ctx:error(400, "Bad request.\n") end
        return ctx:error(500, "Internal server error.\n")
    end
end

function M.new(options)
    options = options or {}
    local log
    if options.log then
        if type(options.log) == "table" and type(options.log.emit) == "function" then
            assert(type(options.log.drain) == "function" and type(options.log.discard) == "function")
            log = options.log
        else log = logging.new(options.log == true and {} or options.log) end
    end
    return setmetatable({_routes={}, _middleware={}, _sequence=0, services=options.services or {},
        _render=views(options.views or {}), _clock=options.clock or os.clock, _logger=options.logger,
        _log=log, _metrics=options.metrics,
        _health=options.health}, App)
end
return M
