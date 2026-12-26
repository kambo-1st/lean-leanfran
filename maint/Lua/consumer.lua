local verified = require("verified")
assert(verified.width(8, 3) == 3)
assert(not pcall(verified.width, 8, 0))
package.loaded.verified = nil
verified = require("verified")
local original = assert(loadfile("width.lua", "t", {}))()
local count = 0
for line in io.lines("oracle.txt") do
    local x, y, z = line:match("^(%d+) (%d+) (%d+)$")
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    assert(verified.width(x, y) == z and original(x, y) == z)
    count = count + 1
end
assert(count == 10049)
for _, bad in ipairs({0, -1, math.mininteger, 1.0, 1.5, "1", false, {}, math.huge, 0/0}) do
    assert(not pcall(verified.width, bad, 2) and not pcall(verified.width, 2, bad))
end
assert(not pcall(verified.width, nil, 2) and not pcall(verified.width, 2, nil))
assert(not pcall(verified.width, 2) and not pcall(verified.width, 1, 2, 3))
assert(verified.flip(false) and not verified.flip(true))
assert(not pcall(verified.flip, 1))
assert(verified.next(math.mininteger) == math.mininteger + 1)
assert(not pcall(verified.next, math.maxinteger))
print("Lua matched the Lean oracle on " .. count .. " inputs")
