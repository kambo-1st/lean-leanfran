#!/usr/bin/env bash
# End-to-end project checks for the Lua wrappers, replacements and native oracle.
set -euo pipefail
export LEANFRAN_CLI
LEANFRAN_CLI=$(realpath "$1")
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -R "$here/fixtures/." "$work/"
cp "$here/../../lean-toolchain" "$work/"
cd "$work"
cli=("$LEANFRAN_CLI" --lang lua)
lua=${LEANFRAN_LUA:-lua}

"${cli[@]}" sync
"${cli[@]}" check --require proved
"${cli[@]}" status --require proved
python3 - <<'PY'
import json
from pathlib import Path
lua = json.loads(Path("leanfran.lock").read_text())["languages"]["lua"]
rows = {f["id"]: f for f in lua["functions"]}
assert {k for k, f in rows.items() if f.get("csimp")} == {
    "functions.flip", "functions.join", "functions.diff", "functions.composed"
}
assert rows["functions.composed"]["dependencies"] == ["functions.diff"]
assert len(rows["functions.composed"]["data"]["helpers"]) == 2
assert [o["label"] for o in rows["functions.identity"]["obligations"]] == ["equal"]
assert all(o["status"] == "proved" for f in rows.values() for o in f["obligations"])
PY
# Only proved unrestricted specifications work before the native build.
"$lua" - <<'LUA'
local api = require("leanfran_lua")
assert(api.call("functions.flip", false))
assert(api.call("functions.diff", math.mininteger, 1) == math.maxinteger)
assert(api.call("functions.diff", math.maxinteger, -1) == math.mininteger)
assert(api.call("functions.composed", math.mininteger, math.maxinteger) == 0)
assert(not pcall(api.call, "functions.diff", 1.0, 2))
assert(api.call("functions.join", "a\0", "λ") == "a\0λ")
assert(not pcall(api.call, "functions.flip", 1))
assert(not pcall(api.call, "functions.join", "\xff", "b"))
assert(not pcall(api.call, "functions.add", 1, 2, 3))
LUA
bash .leanfran/lua/workspace/build-lua.sh
LEANFRAN_RUNS=200 LEANFRAN_SEED=1 "$lua" - <<'LUA'
local api = require("leanfran_lua")
assert(api.call("functions.add", 1, 2, 3) == 6)
assert(not pcall(api.call, "functions.add", 101, 2, 3))
assert(not pcall(api.call, "functions.identity", "x"))
-- Count actual calls into functions.lua. The requires guard keeps reverse in Lean.
local count = 0
debug.sethook(function()
    if debug.getinfo(2, "S").source == "@functions.lua" then count = count + 1 end
end, "c")
assert(api.call("functions.reverse", 3, 10) == 7 and count == 1)
-- A single test calls Lua reverse and its helper once each. The oracle stays in Lean.
assert(api.checkModel("functions.reverse", 1, 1) and count == 3)
debug.sethook()
assert(api.checkModel())
assert(api.checkModel("functions.join", 10, 4))
assert(not pcall(api.checkModel, "functions.flip", 0))
LUA

# A standalone module carries its own proved implementations, without require("leanfran_lua").
cp "$here/../../langs/Lua/samples/width/lakefile.toml" .
lake build LeanLuaEmbed
lake env "${cli[@]}" module generate --module-name LeanLuaEmbed.functions --output-dir out --prefix verified \
    --roots LeanLuaEmbed.functions.wide LeanLuaEmbed.functions.append LeanLuaEmbed.functions.invert LeanLuaEmbed.functions.reverseDiff
lake env "${cli[@]}" build --output-dir out
leanlib="$(lean --print-prefix)/lib/lean"
inc=${LUA_INC:-${LUA_SRC:?set LUA_SRC to the Lua 5.4.9 src directory}}
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -I"$inc" -Iout -fPIC -shared out/verified_lua.c \
    out/libverified.a -L"$leanlib" -Wl,-rpath,"$leanlib" -lleanshared -o out/verified.so
(cd out && "$lua" -E - <<'LUA'
local v = assert(package.loadlib("./verified.so", "luaopen_verified"))()
local count = 0
debug.sethook(function()
    if debug.getinfo(2, "S").source == "@verified" then count = count + 1 end
end, "c")
-- wide computes difference(x+1,x). The first argument can exceed Lua's range.
assert(v.wide(math.maxinteger) == 1 and count == 0)
assert(v.wide(math.mininteger) == 1 and count == 1)
assert(v.reverse_diff(3, 10) == 7 and count == 2)
assert(v.append("λ\0", "b") == "λ\0b" and count == 3)
assert(v.invert(false) and count == 5)
debug.sethook()
LUA
)

# A proof edit withdraws replacement, leaving the original Lean implementation.
echo '-- changed' >>lean/Proofs/Functions.lean
"${cli[@]}" sync
"$lua" - <<'LUA'
local api = require("leanfran_lua")
assert(api.call("functions.join", "a\0", "λ") == "a\0λ")
assert(api.call("functions.flip", true) == false)
assert(api.call("functions.diff", math.mininteger, 1) == math.maxinteger)
local count = 0
debug.sethook(function()
    if debug.getinfo(2, "S").source == "@functions.lua" then count = count + 1 end
end, "c")
assert(api.call("functions.reverse", 3, 10) == 7 and count == 0)
debug.sethook()
assert(not io.open(".leanfran/lua/workspace/LeanLuaCsimp/LeanLuaEmbed/functions.lean"))
LUA
# Verify freshness on load and shrink an observable failure to a small input.
sed -i 's/return a \.\. b/return a .. b .. "!"/; s/return not x/return x/; s/return a+b+c end/if a == 0 then return a+b+c end return a+b+c+1 end/' functions.lua
"$lua" -e 'local ok,err=pcall(require,"leanfran_lua"); assert(not ok and err:find("stale"))'
"${cli[@]}" sync
bash .leanfran/lua/workspace/build-lua.sh
"$lua" - <<'LUA'
local api = require("leanfran_lua")
local ok, err = pcall(api.checkModel, nil, 20, 1)
assert(not ok and err:find("functions.flip [refines]", 1, true), err)
assert(err:find("functions.join [refines]", 1, true), err)
assert(err:find("input=(false)", 1, true), err)
assert(err:find("functions.add [refines] seed=1 run=1 input=(1, 0, 0)", 1, true), err)
assert(err:find('input=("", "")', 1, true), err)
local _, again = pcall(api.checkModel, nil, 20, 1)
assert(err == again)
LUA

# Changing only the private helper must invalidate the caller's proof.
cp "$here/fixtures/functions.lua" functions.lua
sed -i 's/return diff(y,x) end/return diff(x,y) end/' functions.lua
if "${cli[@]}" check --require proved >check.log 2>&1; then
    echo "unexpected proof of composed after reversing its arguments" >&2
    exit 1
fi
grep -F 'functions.composed [refines]: failed' check.log
grep -F 'functions.diff [refines]: proved' check.log
