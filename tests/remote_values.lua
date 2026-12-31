local file <close> = assert(io.open(assert(arg[1]), "rb"))
local value = require("web.json").decode(file:read("a"))[assert(arg[2])]
assert(type(value) == "string" and value:match("^[a-zA-Z0-9_-]+$"), "invalid fixture value")
print(value)
