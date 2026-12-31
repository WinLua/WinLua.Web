-- Local authentication and server-side sessions. Each instance owns its state.
local M = {}
local origin = require("web.origin")

local function same(a, b)
    if type(a) ~= "string" or type(b) ~= "string" or #a ~= #b then return false end
    local diff = 0
    for i = 1, #a do diff = diff | (a:byte(i) ~ b:byte(i)) end
    return diff == 0
end

local function memory(random, clock, capacity)
    assert(type(random) == "function" and type(clock) == "function")
    assert(math.type(capacity) == "integer" and capacity > 0)
    local entries, count, sequence = {}, 0, 0
    local store = {}
    local function remove(id)
        if entries[id] then entries[id] = nil; count = count - 1 end
    end
    function store:get(id)
        local entry = entries[id]
        if entry and entry.expires <= clock() then remove(id); return nil end
        return entry
    end
    function store:create(user_id, ttl, csrf, username)
        assert(math.type(user_id) == "integer" and ttl > 0)
        local id
        for _ = 1, 4 do
            local candidate = random(32)
            if not entries[candidate] then id = candidate; break end
        end
        assert(id, "session identifier collision")
        local now = clock()
        for key, entry in pairs(entries) do
            if entry.expires <= now then remove(key) end
        end
        if count >= capacity then
            local oldest, seq
            for key, entry in pairs(entries) do
                if not seq or entry.sequence < seq then oldest, seq = key, entry.sequence end
            end
            remove(oldest)
        end
        sequence = sequence + 1
        entries[id] = {user_id = user_id, username = username, csrf = csrf,
            expires = now + ttl, sequence = sequence}
        count = count + 1
        return id
    end
    function store:refresh(id, ttl)
        assert(ttl > 0)
        local entry = self:get(id)
        if entry then entry.expires = clock() + ttl end
        return entry
    end
    function store:revoke(id) remove(id) end
    function store:revoke_all(user_id)
        for id, entry in pairs(entries) do
            if entry.user_id == user_id then remove(id) end
        end
    end
    return store
end
M.memory = memory

local function cookie_id(headers)
    local cookie = headers.cookie
    if type(cookie) ~= "string" then return nil end
    local found
    for part in cookie:gmatch("[^;]+") do
        local key, value = part:match("^%s*([^=]+)=([^%s]*)%s*$")
        if key == "winlua_session" then
            if found or #value ~= 64 or not value:match("^[0-9a-f]+$") then return nil end
            found = value
        end
    end
    return found
end

local function loopback_authority(host)
    if type(host) ~= "string" then return false end
    return host == "localhost" or host == "127.0.0.1" or host == "[::1]"
        or host:match("^localhost:%d+$") or host:match("^127%.0%.0%.1:%d+$")
        or host:match("^%[::1%]:%d+$")
end

function M.new(options)
    assert(type(options) == "table" and options.accounts and type(options.random) == "function")
    local accounts, random = options.accounts, options.random
    local clock, ttl = options.clock or os.time, options.ttl or 3600
    assert(math.type(ttl) == "integer" and ttl > 0)
    local sessions = options.sessions or memory(random, clock, options.capacity or 4096)
    local public_origin = options.origin
    local public_authority = public_origin and origin.https_authority(public_origin)
    local secure = public_origin ~= nil or options.secure == true
    local identity = options.identity
    local dummy = accounts:hash(random(32))
    local auth = {sessions = sessions}
    local attempts, total, window_start = {}, 0, clock()
    local limit = options.login_limit or 5
    local global_limit = options.global_login_limit or 100
    local window = options.login_window or 60
    local max_keys = options.max_login_keys or 1024
    assert(limit > 0 and global_limit > 0 and window > 0 and max_keys > 0)
    local key_count = 0

    local function allowed(username)
        local now = clock()
        if now - window_start >= window or now < window_start then
            attempts, total, key_count, window_start = {}, 0, 0, now
        end
        local count = attempts[username]
        if total >= global_limit or (count and count >= limit) or (not count and key_count >= max_keys) then
            return false, math.max(1, window - (now - window_start))
        end
        if not count then key_count = key_count + 1 end
        attempts[username] = (count or 0) + 1
        total = total + 1
        return true
    end

    local function set_cookie(id, age)
        return "winlua_session=" .. (id or "") .. "; Path=/; HttpOnly; SameSite=Strict; Max-Age="
            .. tostring(age) .. (secure and "; Secure" or "")
    end

    local function current(ctx)
        local id = cookie_id(ctx.request.headers)
        if not id then return nil end
        return sessions:get(id), id
    end

    function auth:valid(ctx)
        local session = current(ctx)
        return session ~= nil and (not ctx.user or ctx.user.id == session.user_id)
    end

    -- The transport must validate the Origin against its configured policy
    -- before calling this cookie-only authorization hook.
    function auth:authorize_upgrade(ctx)
        local headers = ctx.request.headers
        if type(headers.origin) ~= "string" or headers.origin == "" or headers.origin == "null"
            or headers.authorization ~= nil then
            ctx:error(403, "Invalid origin or credentials")
            return nil
        end
        local session, id = current(ctx)
        if not session then ctx:error(401, "Sign in required"); return nil end
        ctx.user = {id = session.user_id, username = session.username}
        ctx.session = session
        local user_id = session.user_id
        ctx._ws_revalidate = function()
            local active = sessions:get(id)
            return active ~= nil and active.user_id == user_id
        end
        return true
    end

    auth.required = function(ctx, next)
        local session = current(ctx)
        if not session then return ctx:error(401, "Sign in required") end
        ctx.user = {id = session.user_id, username = session.username}
        ctx.session = session
        return next()
    end

    auth.csrf = function(ctx, next)
        local method = ctx.request.method
        if method == "GET" or method == "HEAD" or method == "OPTIONS" then return next() end
        local session = current(ctx)
        if not session or not same(ctx.request.headers["x-csrf-token"], session.csrf) then
            return ctx:error(403, "Invalid CSRF token")
        end
        return next()
    end

    function auth:mount(app, mode)
        mode = mode or "local"
        local function info(session)
            return {username = session.username, csrf = session.csrf, mode = mode}
        end
        app:get("/api/session", auth.required, function(ctx)
            return ctx:json(info(ctx.session))
        end)
        app:post("/api/login", function(ctx)
            local h = ctx.request.headers
            local scheme = secure and "https://" or "http://"
            local expected = public_origin or (loopback_authority(h.host) and scheme .. h.host)
            if not expected or (public_authority and h.host ~= public_authority) or h.origin ~= expected then
                return ctx:error(403, "Invalid origin")
            end
            local form = ctx:form()
            local username, password = form.username, form.password
            if type(username) ~= "string" or #username == 0 or #username > 128
                or type(password) ~= "string" or #password == 0 or #password > 1024 then
                return ctx:error(401, "Invalid username or password")
            end
            local ok, retry = allowed(username)
            if not ok then return ctx:error(429, "Try again later", {["retry-after"] = tostring(retry)}) end
            local account = accounts:lookup(username)
            local verified
            if identity then verified = identity:verify(account, password)
            else verified = accounts:verify(account and account.password_hash or dummy, password) end
            if not account or not verified then return ctx:error(401, "Invalid username or password") end
            local old = cookie_id(h)
            local csrf = random(32)
            local id = sessions:create(account.id, ttl, csrf, account.username)
            if old then sessions:revoke(old) end
            return ctx:json(info({username = account.username, csrf = csrf}), 200, {["set-cookie"] = set_cookie(id, ttl)})
        end)
        app:post("/api/logout", auth.required, auth.csrf, function(ctx)
            local id = cookie_id(ctx.request.headers)
            if id then sessions:revoke(id) end
            return ctx:json({ok = true}, 200, {["set-cookie"] = set_cookie(nil, 0)})
        end)
        return self
    end
    return auth
end

return M
