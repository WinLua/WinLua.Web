-- HTTP/1 socket facade for cqueues-n. The facade owns its read/write buffers.
local native = require "cq_native"
local cq = require "cqueues"
local errno = {
    ETIMEDOUT = native.timedout, EILSEQ = 10001, E2BIG = 10002,
    EIO = 10003, EPIPE = 10004
}
function errno.strerror(code) return "socket error " .. tostring(code) end

-- lua-http imports these cqueues compatibility modules at load time.
package.loaded["cqueues.errno"] = errno
package.loaded["cqueues.auxlib"] = {
    fileresult = function(ok, code)
        if ok then return ok end
        return nil, errno.strerror(code), code
    end
}

local Socket = {}
Socket.__index = Socket
-- Bound each header section, including its terminating CRLF.
local MAX_HEADER_BYTES = 65536
local function valid_field(line)
    local name, value = line:match("^([^:]+):(.*)\r\n$")
    if not name or not name:match("^[A-Za-z0-9!#$%%&'*+%.%^_`|~%-]+$") then
        return nil
    end
    for i = 1, #value do
        local byte = value:byte(i)
        if (byte < 32 and byte ~= 9) or byte == 127 then return nil end
    end
    return name:lower(), value
end
function Socket:invalid_header(code)
    self.errors.r = code or errno.EILSEQ
    return self:failure("read", self.errors.r)
end
function Socket:check_header(line)
    local total = (self.header_bytes or 0) + #line
    if total > MAX_HEADER_BYTES then return nil, errno.E2BIG end
    if line == "\r\n" then
        self.header_bytes, self.header_te, self.header_cl = 0, nil, nil
        return true
    end
    local name, value = valid_field(line)
    if not name then return nil, errno.EILSEQ end
    if name == "transfer-encoding" then
        if self.role ~= "client" or self.body_limit ~= nil or self.header_te or self.header_cl
            or not value:lower():match("^[ \t]*chunked[ \t]*$") then
            return nil, errno.EILSEQ
        end
        self.header_te = true
    elseif name == "content-length" then
        if self.body_limit ~= nil or self.header_te or self.header_cl
            or not value:match("^[ \t]*[0-9]+[ \t]*$") then return nil, errno.EILSEQ end
        self.header_cl = true
    end
    self.header_bytes = total
    return true
end
function Socket:setvbuf(mode, size) assert(mode == "full" and size == math.huge) end
function Socket:setmode(read, write) assert(read == "b" and write == "bf") end
function Socket:setmaxline(size) self.maxline = math.min(size, 8192) end
function Socket:onerror(handler) self.handler = handler end
function Socket:pollfd() return self.inner:pollfd() end
function Socket:events() return self.inner:events() end
function Socket:checktls() return nil end
function Socket:eof(side) return self.inner.closed or (side == "r" and self.read_eof) or false end
function Socket:pending() return #self.input + self.inner:buffered() end
function Socket:error(side) return self.errors[side] end
function Socket:seterror(side, code) self.errors[side] = code end
function Socket:clearerr(side)
    self.errors[side] = nil
    self.inner:clearerr(side)
end
-- The caller closes the connection after the response, even for unread bodies.
function Socket:shutdown(direction)
    if not direction then self.inner:close() end
    return true
end
function Socket:close() self.inner:close() end
function Socket:unget(bytes)
    self.input = bytes .. self.input
    return true
end
function Socket:failure(operation, code)
    local message, reported
    if self.handler then message, reported = self.handler(self, operation, code) end
    return nil, message or errno.strerror(code), reported or code
end
local MAX_CHUNK_BYTES = 1024 * 1024
local READ_BLOCK_BYTES = 16 * 1024

function Socket:set_body_limit(remaining)
    self.body_limit = remaining
end

function Socket:fill(count, timeout)
    if self.errors.r then return self:failure("fill", self.errors.r) end
    -- lua-http fills the entire chunk plus its CRLF before yielding it.
    if self.body_limit and count > math.min(self.body_limit, MAX_CHUNK_BYTES) + 2 then
        return self:failure("fill", errno.E2BIG)
    end
    if #self.input >= count then return true end
    local bytes, code = self.inner:xread(count - #self.input, "b", timeout)
    if code then return self:failure("fill", code) end
    if bytes then self.input = self.input .. bytes else self.read_eof = true end
    if #self.input >= count then return true end
    return nil
end
local function read_some(self, count, timeout)
    if self.errors.r then return self:failure("read", self.errors.r) end
    if #self.input > 0 then
        local bytes = self.input:sub(1, count)
        self.input = self.input:sub(count + 1)
        return bytes
    end
    local deadline = timeout and cq.monotime() + timeout
    while not self.inner.closed do
        -- The facade wraps plain cqueues-n loopback sockets. Native receive
        -- uses buffered bytes first, then attempts one bounded receive.
        local bytes, code = self.inner.stream:receive(count)
        if bytes then
            if bytes ~= "" then return bytes end
            self.read_eof = true
            return nil
        end
        if code ~= native.again then return self:failure("read", code) end
        local left = deadline and deadline - cq.monotime()
        if left and left <= 0 then return self:failure("read", errno.ETIMEDOUT) end
        if left then cq.poll(self.inner, left) else cq.poll(self.inner) end
    end
    return self:failure("read", errno.EPIPE)
end
function Socket:xread(format, mode, timeout)
    if type(mode) == "number" then timeout = mode end
    if type(format) == "number" then
        if format < 0 and self.body_limit then
            -- At the exact limit a close-delimited response needs a one-byte
            -- lookahead to distinguish EOF from a body over the limit.
            return read_some(self, math.min(-format, READ_BLOCK_BYTES, math.max(1, self.body_limit)), timeout)
        end
        local count = math.abs(format)
        local ok, message, code = self:fill(count, timeout)
        if not ok and (code or #self.input == 0) then return nil, message, code end
        local bytes = self.input:sub(1, count)
        self.input = self.input:sub(count + 1)
        return bytes
    end
    assert(format == "*L" or format == "*h", "unsupported HTTP socket read")
    local newline = self.input:find("\n", 1, true)
    if not newline then
        if self.errors.r then return self:failure("read", self.errors.r) end
        local room = self.maxline - #self.input
        if room <= 0 then return self:failure("read", errno.E2BIG) end
        local bytes, code = self.inner:readline(room, timeout)
        if code then return self:failure("read", code) end
        if bytes then self.input = self.input .. bytes end
        if not bytes or bytes:sub(-1) ~= "\n" then
            self.read_eof = true
            return nil
        end
        newline = #self.input
    end
    local line = self.input:sub(1, newline)
    if #line > self.maxline then return self:invalid_header(errno.E2BIG) end
    if line:sub(-2) ~= "\r\n" then return self:invalid_header() end
    if format == "*h" then
        local ok, code = self:check_header(line)
        if not ok then return self:invalid_header(code) end
    end
    if format == "*h" and line == "\r\n" then return nil end
    self.input = self.input:sub(newline + 1)
    if format == "*h" then return (line:gsub("\r\n$", "")) end
    return line
end
function Socket:flush(timeout)
    local bytes = table.concat(self.output)
    self.output = {}
    if bytes == "" then return true end
    local ok, code = self.inner:xwrite(bytes, "bn", timeout)
    if not ok then return self:failure("flush", code) end
    return true
end
function Socket:xwrite(bytes, mode, timeout)
    assert(mode == "f" or mode == "n")
    self.output[#self.output + 1] = bytes
    if mode == "n" then return self:flush(timeout) end
    return true
end
return {
    wrap = function(inner, options)
        local role = options and options.role or "server"
        assert(role == "server" or role == "client", "invalid HTTP socket role")
        return setmetatable({inner = inner, role = role, input = "", output = {}, errors = {}, maxline = 8192}, Socket)
    end,
    errno = errno
}
