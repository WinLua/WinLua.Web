-- Focused facade tests using in-memory header lines.
local facade = require "web.http1_socket"
local function socket(bytes, role)
    local s = facade.wrap({}, {role = role or "server"})
    s.input = bytes
    return s
end
local function invalid(bytes, role, expected)
    local s = socket(bytes, role)
    local line, message, code = s:xread("*h", 0)
    assert(line == nil and message and code == (expected or facade.errno.EILSEQ))
    assert(s:error("r") == code)
end

local s = socket("X-Example: café\r\nEmpty:\r\n\r\n")
assert(s:xread("*h", 0) == "X-Example: café")
assert(s:xread("*h", 0) == "Empty:")
assert(s:xread("*h", 0) == nil)
assert(s:xread(2, 0) == "\r\n")
invalid("Example: value\n")
invalid("Example Name: value\r\n")
invalid("Example: value" .. string.char(1) .. "\r\n")
invalid("Exámple: value\r\n")
invalid("Transfer-Encoding: chunked\r\n", "server")
invalid("Transfer-Encoding: gzip\r\n", "client")

s = socket("Transfer-Encoding: Chunked\r\n\r\n", "client")
assert(s:xread("*h", 0) == "Transfer-Encoding: Chunked")
assert(s:xread("*h", 0) == nil and s:xread(2, 0) == "\r\n")
s.input = "Example: trailer\r\n\r\n"
assert(s:xread("*h", 0) == "Example: trailer")
assert(s:xread("*h", 0) == nil)

s = socket("Content-Length: 3\r\nTransfer-Encoding: chunked\r\n", "client")
assert(s:xread("*h", 0))
local line, message, code = s:xread("*h", 0)
assert(line == nil and message and code == facade.errno.EILSEQ)

-- Many individually valid fields exceed the section limit.
s = socket(string.rep("Example: " .. string.rep("a", 1000) .. "\r\n", 65) .. "\r\n")
for _ = 1, 64 do assert(s:xread("*h", 0)) end
line, message, code = s:xread("*h", 0)
assert(line == nil and message and code == facade.errno.E2BIG)
print("HTTP/1 header facade tests passed")
