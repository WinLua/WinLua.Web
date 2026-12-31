-- The application owns this schema. No HTTP or model calls inside transactions.
local Store = {}
Store.__index = Store
local function add_text_column(table_name, column_name)
    return function(db)
        for _, column in ipairs(db:query("PRAGMA table_info("..table_name..")")) do
            if column.name == column_name then return end
        end
        db:exec("ALTER TABLE "..table_name.." ADD COLUMN "..column_name.." TEXT")
    end
end
local migrations = {
    {
        [[CREATE TABLE users(id INTEGER PRIMARY KEY, username TEXT NOT NULL UNIQUE)]],
        [[CREATE TABLE passwords(user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
              encoded TEXT NOT NULL)]],
        [[CREATE TABLE conversations(id TEXT PRIMARY KEY NOT NULL, owner INTEGER NOT NULL
              REFERENCES users(id) ON DELETE CASCADE, title TEXT NOT NULL, updated INTEGER NOT NULL)]],
        [[CREATE INDEX chat_owner ON conversations(owner,updated)]],
    },
    {
        [[CREATE TABLE turns(id INTEGER PRIMARY KEY, chat TEXT NOT NULL
              REFERENCES conversations(id) ON DELETE CASCADE, request_id TEXT NOT NULL,
              prompt TEXT NOT NULL, reply TEXT NOT NULL DEFAULT '',
              status TEXT NOT NULL CHECK(status IN ('pending','complete','failed','interrupted')),
              UNIQUE(chat,request_id))]],
        [[CREATE UNIQUE INDEX one_pending ON turns(chat) WHERE status='pending']],
        [[CREATE INDEX history ON turns(chat,id)]],
    },
    {
        [[CREATE TABLE api_keys(id TEXT PRIMARY KEY NOT NULL, user_id INTEGER NOT NULL REFERENCES users(id),
              label TEXT NOT NULL, digest TEXT NOT NULL, created_at INTEGER NOT NULL,
              expires_at INTEGER NOT NULL, revoked_at INTEGER)]],
        [[CREATE INDEX api_key_owner ON api_keys(user_id,created_at)]],
        [[CREATE TABLE api_usage(id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id),
              key_id TEXT NOT NULL REFERENCES api_keys(id), model TEXT NOT NULL,
              started_at INTEGER NOT NULL, finished_at INTEGER, elapsed_ms INTEGER,
              outcome TEXT NOT NULL CHECK(outcome IN ('pending','complete','disconnected','failed','rejected','interrupted')),
              prompt_tokens INTEGER, output_tokens INTEGER)]],
        [[CREATE INDEX api_usage_owner ON api_usage(user_id,started_at)]],
    },
    {
        add_text_column("conversations","model_alias"),
        add_text_column("turns","model_trace"),
        add_text_column("api_usage","model_trace"),
    }
}

function Store.open(path)
    assert(type(path)=="string" and path~="", "database path required")
    local db=require("web.sqlite").open(path)
    db:transaction(function(tx)
        local version = tx:query("PRAGMA user_version")[1].user_version
        assert(version <= #migrations, "database is newer than this server")
        for i=version+1,#migrations do
            for _,stmt in ipairs(migrations[i]) do
                if type(stmt)=="function" then stmt(tx) else tx:exec(stmt) end
            end
            tx:exec("PRAGMA user_version="..i)
        end
    end)
    return setmetatable({db=db},Store)
end

-- Only the sole server process recovers turns. Opening the admin tool must
-- never mark a live reply as interrupted.
function Store:recover()
    return self.db:exec("UPDATE turns SET status='interrupted' WHERE status='pending'")
end
function Store:close() self.db:close() end
function Store:random(n) return self.db:random(n) end
function Store:hash(s) return self.db:hash(s) end
function Store:verify(hash,password) return self.db:verify(hash,password) end
function Store:lookup(name)
    return self.db:query([[SELECT u.id,u.username,p.encoded AS password_hash
        FROM users u JOIN passwords p ON p.user_id=u.id WHERE u.username=?]],{name})[1]
end
function Store:add_user(name,password)
    assert(type(name)=="string" and #name<=64 and name:match("^[%w_.%-]+$"),"invalid username")
    assert(type(password)=="string" and #password>=12 and #password<=256 and utf8.len(password)
        and not password:find("%z"),"password must be 12–256 UTF-8 bytes")
    local hash=self:hash(password)
    return self.db:transaction(function(db)
        local _,id=db:exec("INSERT INTO users(username) VALUES (?)",{name})
        db:exec("INSERT INTO passwords(user_id,encoded) VALUES (?,?)",{id,hash})
        return id
    end)
end
function Store:list(owner)
    local rows=self.db:query([[SELECT id,title,model_alias FROM conversations WHERE owner=?
        ORDER BY updated DESC,rowid DESC]],{owner})
    for _,row in ipairs(rows) do
        if type(row.model_alias)~="string" then row.model_alias=nil end
    end
    return rows
end
function Store:create(owner, alias)
    local id=self:random(16)
    self.db:exec("INSERT INTO conversations(id,owner,title,updated,model_alias) VALUES (?,?,?,?,?)",
        {id,owner,"New chat",os.time(),alias or require("web_native").null})
    return {id=id,title="New chat",model_alias=alias}
end
function Store:select_model(owner,id,alias)
    return self.db:exec([[UPDATE conversations SET model_alias=? WHERE id=? AND owner=?
        AND NOT EXISTS(SELECT 1 FROM turns WHERE chat=? AND status='pending')]],
        {alias,id,owner,id})==1
end
function Store:trace_turn(owner,id,key,trace)
    return self.db:exec([[UPDATE turns SET model_trace=? WHERE chat=? AND request_id=?
        AND status='pending' AND EXISTS(SELECT 1 FROM conversations WHERE id=? AND owner=?)]],
        {require("web.json").encode(trace),id,key,id,owner})==1
end
function Store:get(owner,id,before)
    local chat=self.db:query("SELECT id,title,model_alias FROM conversations WHERE id=? AND owner=?",{id,owner})[1]
    if not chat then return end
    if type(chat.model_alias)~="string" then chat.model_alias=nil end
    chat.messages={}
    -- Page complete turns with a stable cursor even while newer replies arrive.
    local rows=self.db:query([[SELECT t.id,prompt,reply,status,model_trace FROM turns t JOIN conversations c
        ON c.id=t.chat WHERE c.id=? AND c.owner=? AND t.id<? ORDER BY t.id DESC LIMIT 51]],
        {id,owner,before or math.maxinteger})
    if #rows>50 then chat.before=rows[50].id end
    for i=math.min(#rows,50),1,-1 do
        local row=rows[i]
        table.insert(chat.messages,{role="user",content=row.prompt,status="complete"})
        table.insert(chat.messages,{role="assistant",content=row.reply,status=row.status,
            model_trace=type(row.model_trace)=="string" and require("web.json").decode(row.model_trace) or nil})
    end
    return chat
end
function Store:delete(owner,id)
    return self.db:exec("DELETE FROM conversations WHERE owner=? AND id=?",{owner,id})==1
end

function Store:begin_turn(owner,id,key,prompt)
    return self.db:transaction(function(db)
        if not db:query("SELECT 1 FROM conversations WHERE id=? AND owner=?",{id,owner})[1] then
            return nil,404
        end
        local previous=db:query("SELECT status,prompt,reply FROM turns WHERE chat=? AND request_id=?",
            {id,key})[1]
        if previous then
            if previous.prompt==prompt and previous.status=="complete" then
                return nil,200,previous.reply
            end
            return nil,409
        end
        if db:query("SELECT 1 FROM turns WHERE chat=? AND status='pending'",{id})[1] then
            return nil,409
        end
        -- Bound prompt formatting cost independently of total stored history.
        local rows=db:query([[SELECT prompt,reply FROM turns WHERE chat=? AND status='complete' AND reply<>''
            ORDER BY id DESC LIMIT 32]],{id})
        local messages={}
        for i=#rows,1,-1 do
            table.insert(messages,{role="user",content=rows[i].prompt})
            table.insert(messages,{role="assistant",content=rows[i].reply})
        end
        table.insert(messages,{role="user",content=prompt})
        local title=prompt:sub(1,(utf8.offset(prompt,49) or #prompt+1)-1):gsub("%s+"," ")
        db:exec([[UPDATE conversations SET updated=?,title=CASE WHEN NOT EXISTS
            (SELECT 1 FROM turns WHERE chat=?) THEN ? ELSE title END WHERE id=? AND owner=?]],
            {os.time(),id,title,id,owner})
        db:exec("INSERT INTO turns(chat,request_id,prompt,status) VALUES (?,?,?,'pending')",{id,key,prompt})
        return messages
    end)
end
function Store:finish_turn(owner,id,key,reply,status)
    return self.db:exec([[UPDATE turns SET reply=?,status=? WHERE chat=? AND request_id=?
        AND status='pending' AND EXISTS(SELECT 1 FROM conversations WHERE id=? AND owner=?)]],
        {reply,status,id,key,id,owner})==1
end
-- Queue rejection never started a reply. Permit an idempotent retry.
function Store:abandon(owner,id,key)
    self.db:exec([[DELETE FROM turns WHERE chat=? AND request_id=? AND status='pending'
        AND EXISTS(SELECT 1 FROM conversations WHERE id=? AND owner=?)]],{id,key,id,owner})
end
return Store
