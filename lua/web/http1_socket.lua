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
function Socket:fill(count, timeout)
    if self.errors.r then return self:failure("fill", self.errors.r) end
    if #self.input >= count then return true end
    local bytes, code = self.inner:xread(count - #self.input, "b", timeout)
    if code then return self:failure("fill", code) end
    if bytes then self.input = self.input .. bytes else self.read_eof = true end
    if #self.input >= count then return true end
    return nil
end
function Socket:xread(format, mode, timeout)
    if type(mode) == "number" then timeout = mode end
    if type(format) == "number" then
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
    if format == "*h" and line == "\r\n" then return nil end
    self.input = self.input:sub(newline + 1)
    if format == "*h" then return (line:gsub("\r?\n$", "")) end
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
    wrap = function(inner)
        return setmetatable({inner = inner, input = "", output = {}, errors = {}, maxline = 8192}, Socket)
    end,
    errno = errno
}
