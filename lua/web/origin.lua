local M = {}

function M.https_authority(origin)
    assert(type(origin) == "string", "HTTPS origin required")
    local authority = assert(origin:match("^https://([a-z0-9.:-]+)$"), "invalid HTTPS origin")
    local host, port = authority:match("^([a-z0-9.-]+):([0-9]+)$")
    host = host or authority:match("^([a-z0-9.-]+)$")
    assert(host and #host <= 253 and host:match("^[a-z0-9]") and
        host:match("[a-z0-9]$") and not host:find("..", 1, true), "invalid HTTPS hostname")
    if port then
        local number = tonumber(port)
        assert(number >= 1 and number <= 65535 and tostring(number) == port and number ~= 443, "invalid HTTPS port")
    end
    return authority
end

return M
