local native = require("web_native")
local Repository = {}
Repository.__index = Repository

function Repository.new(db, clock)
    return setmetatable({db = db, clock = clock or os.time}, Repository)
end

local function valid_id(id)
    return type(id) == "string" and #id == 32 and id:match("^[0-9a-f]+$")
end

function Repository:issue(username, label, days)
    assert(type(label) == "string" and #label <= 80 and utf8.len(label)
        and label:find("%S") and not label:find("%c"), "invalid key label")
    days = days or 90
    assert(math.type(days) == "integer" and days >= 1 and days <= 365, "key lifetime must be 1–365 days")
    local id, secret = self.db:random(16), self.db:random(32)
    local now = self.clock()
    local changes = self.db:exec([[INSERT INTO api_keys(id,user_id,label,digest,created_at,expires_at)
        SELECT ?,id,?,?,?,? FROM users WHERE username=?]],
        {id, label, native.key_digest(secret), now, now + days * 86400, username})
    assert(changes == 1, "unknown account")
    return "wl_" .. id .. "_" .. secret
end

function Repository:list(username)
    return self.db:query([[SELECT k.id,k.label,k.created_at,k.expires_at,COALESCE(k.revoked_at,0) AS revoked_at
        FROM api_keys k JOIN users u ON u.id=k.user_id WHERE u.username=?
        ORDER BY k.created_at,k.id]], {username})
end

function Repository:revoke(id)
    assert(valid_id(id), "expected the public key ID")
    return self.db:exec("UPDATE api_keys SET revoked_at=? WHERE id=? AND revoked_at IS NULL",
        {self.clock(), id}) == 1
end

function Repository:authenticate(header)
    if type(header) ~= "string" or #header > 110 then return end
    local scheme, id, secret = header:match("^([A-Za-z]+) wl_([0-9a-f]+)_([0-9a-f]+)$")
    if not scheme or scheme:lower() ~= "bearer" or not valid_id(id) or #secret ~= 64 then return end
    local key = self.db:query([[SELECT user_id,digest FROM api_keys
        WHERE id=? AND revoked_at IS NULL AND expires_at>?]], {id, self.clock()})[1]
    if key and native.key_matches(secret, key.digest) then
        return {user_id = key.user_id, key_id = id}
    end
end

function Repository:begin(principal, model, trace)
    local _, id = self.db:exec([[INSERT INTO api_usage(user_id,key_id,model,started_at,outcome,model_trace)
        VALUES (?,?,?,?,'pending',?)]], {principal.user_id, principal.key_id, model, self.clock(),
        trace and require("web.json").encode(trace) or native.null})
    return id
end

function Repository:finish(id, result, elapsed_ms)
    local changes = self.db:exec([[UPDATE api_usage
        SET finished_at=?,elapsed_ms=?,outcome=?,prompt_tokens=?,output_tokens=?
        WHERE id=? AND outcome='pending']], {
        self.clock(), elapsed_ms, result.outcome, result.prompt_tokens or native.null,
        result.output_tokens or native.null, id
    })
    assert(changes == 1, "usage record already closed or missing")
end

function Repository:recover()
    return self.db:exec("UPDATE api_usage SET outcome='interrupted',finished_at=? WHERE outcome='pending'", {self.clock()})
end

function Repository:usage(username)
    return self.db:query([[SELECT a.key_id, a.model, a.outcome, COUNT(*) AS requests,
        COALESCE(SUM(a.prompt_tokens),0) AS prompt_tokens,
        COALESCE(SUM(a.output_tokens),0) AS output_tokens,
        COUNT(*) - COUNT(a.output_tokens) AS unknown_output_counts
        FROM api_usage a JOIN users u ON u.id=a.user_id WHERE u.username=?
        GROUP BY a.key_id,a.model,a.outcome ORDER BY a.key_id,a.model,a.outcome]], {username})
end

return Repository
