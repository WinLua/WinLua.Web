-- Server-side adaptation of lua-http http/websocket.lua
-- The MIT License (MIT)
-- Copyright (c) 2015-2021 Daurnimator
--
-- Permission is hereby granted, free of charge, to any person obtaining a copy
-- of this software and associated documentation files (the "Software"), to deal
-- in the Software without restriction, including without limitation the rights
-- to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
-- copies of the Software, and to permit persons to whom the Software is
-- furnished to do so, subject to the following conditions:
--
-- The above copyright notice and this permission notice shall be included in
-- all copies or substantial portions of the Software.
--
-- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
-- IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
-- FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
-- AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
-- LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
-- OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
-- SOFTWARE.
-- https://github.com/daurnimator/lua-http/blob/5508ed16dea27a8955864fd7d5b77744b3bd6e4f/LICENSE.md
local cq = require "cqueues"
local headers = require "http.headers"
local M = {}
local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function base64(s)
    local out = {}
    for i=1,#s,3 do
        local a,b,c = s:byte(i,i+2)
        local n = (a << 16) | ((b or 0) << 8) | (c or 0)
        local function digit(shift) local k = ((n >> shift) & 63)+1; return alphabet:sub(k,k) end
        out[#out+1] = digit(18)..digit(12)..(b and digit(6) or "=")..(c and digit(0) or "=")
    end
    return table.concat(out)
end
local function valid_key(s)
    if type(s) ~= "string" or not s:match("^[A-Za-z0-9+/]+==$") or #s ~= 24 then return false end
    local last = alphabet:find(s:sub(22,22), 1, true)
    return last and (last-1) % 16 == 0
end
function M.valid(h, fields, version)
    local seen = false
    for token in (fields.connection or ""):lower():gmatch("[^,%s]+") do
        if token == "upgrade" then seen = true end
    end
    local key, duplicate = h:get("sec-websocket-key")
    local v, vd = h:get("sec-websocket-version")
    return version == 1.1 and fields.upgrade and fields.upgrade:lower() == "websocket"
        and seen and not duplicate and not vd and v == "13" and valid_key(key), key
end
local WS = {}
WS.__index = WS
local function write(self, opcode, data, timeout)
    local n = #data
    local prefix = string.char(0x80 | opcode)
    if n < 126 then prefix = prefix .. string.char(n)
    elseif n <= 65535 then prefix = prefix .. string.char(126) .. string.pack(">I2", n)
    else prefix = prefix .. string.char(127) .. string.pack(">I8", n) end
    return self.socket:xwrite(prefix .. data, "n", timeout or self.timeout)
end
local function authorized(self)
    if self.closed then return false end
    if not self.revalidate or self.revalidate() == true then return true end
    self:close(1008)
    return false
end
function WS:send(data, opcode)
    assert(type(data) == "string" and #data <= self.max_message, "invalid message")
    assert(opcode == nil or opcode == "text" or opcode == "binary", "invalid opcode")
    if not authorized(self) then return false end
    if opcode ~= "binary" then assert(utf8.len(data), "invalid UTF-8") end
    local ok = write(self, opcode == "binary" and 2 or 1, data)
    if not ok then self.closed, self.code, self.reason = true, 1006, "disconnect" end
    return not not ok
end
function WS:close(code)
    if self.closed then return end
    code = code or 1000
    assert(math.type(code) == "integer" and code >= 1000 and code < 5000
        and not (code >= 1004 and code <= 1006) and not (code >= 1012 and code < 3000)
        and code ~= 1015)
    self.closed = true
    self.reason = self.reason or ({[1002]="protocol", [1007]="invalid_text",
        [1008]="authorization", [1009]="limit", [1011]="error", [1006]="disconnect"})[code] or "closed"
    if code ~= 1006 then pcall(write, self, 8, string.pack(">I2", code), math.min(self.timeout, 1)) end
    self.code = code
end
local function abort(self)
    self.closed, self.code = true, 1006
    self.reason = self.reason or "disconnect"
end
local function read(self, n, deadline)
    if n == 0 then return "" end
    local left = deadline - cq.monotime()
    if left <= 0 then self.reason = self.reason or "idle"; return nil end
    local s, _, code = self.socket:xread(n, "b", left)
    if not s then self.reason = self.reason or (code == require("cq_native").timedout and "idle" or "disconnect") end
    if not s or #s ~= n then self.reason = self.reason or "disconnect"; return nil end
    return s
end
function WS:receive()
    if not authorized(self) then return nil end
    local deadline = cq.monotime() + self.idle
    local chunks, size, fragments, kind = {}, 0, 0, nil
    while true do
        local head = read(self, 2, deadline)
        if not head then self.reason = self.reason or "idle"; abort(self); return nil end
        local a,b = head:byte(1,2)
        local fin, opcode, n = (a & 128) ~= 0, a & 15, b & 127
        if (a & 112) ~= 0 or (b & 128) == 0 then self:close(1002); return nil end
        if n == 126 then
            local ext = read(self, 2, deadline)
            if not ext then abort(self); return nil end
            n = string.unpack(">I2", ext)
            if n < 126 then self:close(1002); return nil end
        elseif n == 127 then
            local ext = read(self, 8, deadline)
            if not ext then abort(self); return nil end
            if ext:byte(1) >= 128 then self:close(1002); return nil end
            n = string.unpack(">I8", ext)
            if n <= 65535 then self:close(1002); return nil end
        end
        if opcode >= 8 then
            if not fin or n > 125 or (opcode ~= 8 and opcode ~= 9 and opcode ~= 10) then
                self:close(1002); return nil
            end
        else
            if opcode == 0 then
                if not kind then self:close(1002); return nil end
            elseif opcode == 1 or opcode == 2 then
                if kind then self:close(1002); return nil end
                kind = opcode
            else self:close(1002); return nil end
            fragments = fragments + 1
            if n > self.max_message - size or fragments > self.max_fragments then
                self:close(1009); return nil
            end
        end
        local key = read(self, 4, deadline)
        local data = key and read(self, n, deadline)
        if not data then abort(self); return nil end
        if not authorized(self) then return nil end
        local blocks = {}
        for offset=1,#data,4096 do
            local decoded = {}
            for i=offset,math.min(offset+4095,#data) do
                decoded[#decoded+1] = string.char(data:byte(i) ~ key:byte((i-1)%4+1))
            end
            blocks[#blocks+1] = table.concat(decoded)
        end
        data = table.concat(blocks)
        if opcode == 8 then
            if #data == 1 then self:close(1002); return nil end
            local code = #data >= 2 and string.unpack(">I2", data) or 1000
            if code < 1000 or code >= 5000 or (code >= 1004 and code <= 1006)
                or (code >= 1012 and code < 3000) or code == 1015 then self:close(1002); return nil end
            if #data > 2 and not utf8.len(data:sub(3)) then self:close(1007); return nil end
            self:close(code); return nil
        elseif opcode == 9 then
            if not write(self, 10, data, math.max(0, deadline-cq.monotime())) then abort(self); return nil end
        elseif opcode ~= 10 then
            chunks[#chunks+1] = data
            size = size + #data
            if fin then
                local message = table.concat(chunks)
                if kind == 1 and not utf8.len(message) then self:close(1007); return nil end
                return message, kind == 1 and "text" or "binary"
            end
        end
    end
end
function M.accept(stream, key, options, timeout, id, revalidate)
    local digest = require "openssl.digest"
    local h = headers.new()
    h:append(":status", "101")
    h:append("upgrade", "websocket")
    h:append("connection", "upgrade")
    h:append("sec-websocket-accept", base64(digest.new("sha1"):final(key .. "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")))
    h:append("x-request-id", id)
    local ok = stream:write_headers(h, false, timeout)
    if not ok then return nil end
    local sock = stream.connection:take_socket()
    return setmetatable({socket=sock, timeout=timeout, idle=options.idle_timeout, revalidate=revalidate,
        max_message=options.max_message, max_fragments=options.max_fragments}, WS)
end
return M
