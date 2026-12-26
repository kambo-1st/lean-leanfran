-- Generated tables above this line identify the sources and native entry points.
assert(_VERSION == "Lua 5.4" and math.maxinteger == 9223372036854775807,
    "expected Lua 5.4 with signed 64-bit integers")
local M, byId, loaded, libraries = {}, {}, {}, {}
for _, model in ipairs(models) do byId[model.id] = model end

local function fresh()
    for path, expected in pairs(sources) do
        local file <close> = io.open(path, "rb")
        if not file or file:read("a") ~= expected then
            error(path .. " is stale; run leanfran --lang lua sync", 0)
        end
    end
end

local function implementation(m)
    if not loaded[m.source] then
        -- Match loadfile's handling of a UTF-8 BOM and interpreter line.
        local text = sources[m.source]:gsub("^\239\187\191", ""):gsub("^#[^\n]*", "")
        local chunk = assert(load(text, "@" .. m.source, "t", {}))
        loaded[m.source] = chunk()
    end
    local fn = loaded[m.source]
    if m.name then fn = fn[m.name] end
    return fn
end

local function native(m, oracle)
    local name = m.library
    if not libraries[name] then
        local path = ".leanfran/lua/workspace/native/" .. name .. "/" .. name .. ".so"
        local init, err = package.loadlib(path, "luaopen_" .. name)
        if not init then
            error(err .. "; run bash .leanfran/lua/workspace/build-lua.sh", 0)
        end
        local targets = {}
        for _, id in pairs(replaced) do
            if byId[id] then targets[id] = implementation(byId[id]) end
        end
        libraries[name] = {public = init(targets), oracle = init()}
    end
    return oracle and libraries[name].oracle or libraries[name].public
end

local function valid(kind, value)
    if kind == "Int" then return math.type(value) == "integer" end
    if kind == "Bool" then return type(value) == "boolean" end
    return type(value) == "string" and utf8.len(value) ~= nil
end

function M.call(id, ...)
    fresh()
    local m = assert(byId[id], "unknown model " .. id)
    assert(m.refines, "no refinement specification")
    assert(select("#", ...) == #m.args, "wrong argument count")
    for i, t in ipairs(m.args) do assert(valid(t, select(i, ...)), "expected " .. t) end
    if m.requires then assert(native(m)[m.requires](...), "precondition failed") end
    local target = byId[replaced[m.spec]]
    if target and target.spec == m.spec and not target.requires
        and target.result == m.result and #target.args == #m.args then
        local compatible = true
        for i, t in ipairs(m.args) do
            if target.args[i] ~= t then compatible = false end
        end
        if compatible then return implementation(target)(...) end
    end
    local lib = native(m)
    return lib[m.refines](...)
end

-- Keep the oracle independent of the replacement selected by check.
local function evaluate(m, lib, fn, args)
    if m.requires and not lib[m.requires](table.unpack(args)) then return "discard" end
    local output = table.pack(pcall(fn, table.unpack(args)))
    if not output[1] then return "call", "failed: " .. tostring(output[2]) end
    if output.n ~= 2 or not valid(m.result, output[2]) then return "call", "invalid result" end
    local result = output[2]
    if m.refines then
        local expected = lib[m.refines](table.unpack(args))
        if expected ~= result then
            return "refines", ("expected %q, got %q"):format(expected, result)
        end
    end
    for _, post in ipairs(m.ensures) do
        local inputs = {table.unpack(args)}
        inputs[#inputs+1] = result
        if not lib[post[2]](table.unpack(inputs)) then return post[1], "postcondition failed" end
    end
end

local function candidates(x)
    if type(x) == "string" then
        if x == "" then return {} end
        local half = utf8.offset(x, utf8.len(x) // 2 + 1)
        return {"", x:sub(1, half-1)}
    elseif type(x) == "boolean" then
        return x and {false} or {}
    elseif x == 0 then return {}
    elseif x == -1 or x == 1 then return {0} end
    return {0, x < 0 and -1 or 1, x // 2}
end

local function shrink(m, lib, fn, args, label, detail)
    for i = 1, #args do
        while true do
            local old = args[i]
            for _, x in ipairs(candidates(old)) do
                args[i] = x
                local ok, reason, message = pcall(evaluate, m, lib, fn, args)
                if ok and reason == label and (label ~= "call" or message == detail) then
                    detail = message
                    break
                end
                args[i] = old
            end
            if old == args[i] then break end
        end
    end
    return detail
end

local edges = {0, 1, -1, math.mininteger, math.maxinteger, 2, 9007199254740993}
local strings = {"", "a", "\0", "é", "λ", "😀", "a\0b"}
local function generate(kind, n, random)
    if kind == "Bool" then return random() & 1 == 0 end
    if kind == "String" then
        if strings[n] then return strings[n] end
        return strings[random() % #strings + 1] .. tostring(random() % 1000)
    end
    if edges[n] then return edges[n] end
    local x = random()
    return n % 2 == 0 and x or x % 201 - 100
end

local function check(m, runs, seed)
    local lib, fn = native(m, true), implementation(m)
    local state, accepted = seed, 0
    local function random()
        state = state * 6364136223846793005 + 1442695040888963407
        return state ~ (state >> 29)
    end
    for n = 1, runs * 101 do
        local args = {}
        for i, kind in ipairs(m.args) do args[i] = generate(kind, n, random) end
        local ok, label, detail = pcall(evaluate, m, lib, fn, args)
        if not ok then error("the spec failed: " .. tostring(label), 0) end
        if label ~= "discard" then
            if label then
                detail = shrink(m, lib, fn, args, label, detail)
                for i, x in ipairs(args) do args[i] = ("%q"):format(x) end
                error(("[%s] seed=%d run=%d input=(%s) %s"):format(
                    label, seed, accepted, table.concat(args, ", "), detail), 0)
            end
            accepted = accepted + 1
            if accepted == runs then return end
        elseif n - accepted >= runs * 100 then break end
    end
    error(("only %d of %d inputs satisfied requires"):format(accepted, runs), 0)
end

function M.checkModel(id, runs, seed)
    assert(#models > 0, "no extracted Lua models")
    fresh()
    runs = tonumber(runs or os.getenv("LEANFRAN_RUNS") or "200")
    seed = tonumber(seed or os.getenv("LEANFRAN_SEED") or "1")
    assert(math.type(runs) == "integer" and runs >= 1 and runs <= 2147483647, "invalid runs")
    assert(math.type(seed) == "integer" and seed >= 0, "invalid seed")
    if id then assert(byId[id], "unknown model " .. id) end
    local errors = {}
    for _, m in ipairs(models) do
        if not id or m.id == id then
            local ok, err = pcall(check, m, runs, seed)
            if not ok then errors[#errors+1] = m.id .. " " .. tostring(err) end
        end
    end
    if #errors > 0 then error(table.concat(errors, "\n"), 0) end
    return true
end

fresh()
return M
