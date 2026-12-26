#!/usr/bin/env bash
# Run in the generated workspace. Resolve proved targets against the project lock.
set -euo pipefail
cd "$(dirname "$0")"
cli=${LEANFRAN_CLI:-leanfran}
inc=${LUA_INC:-${LUA_SRC:?set LUA_INC to the Lua 5.4.9 header directory}}
leanlib=$(lean --print-prefix)/lib/lean
LEANFRAN_LUA_PROJECT=$(cd ../../.. && pwd) lake env "$cli" --lang lua module generate --batch lua.json
while read -r name; do
    out="native/$name"
    lake env "$cli" --lang lua build --output-dir "$out"
    "${CC:-cc}" -std=c11 -O2 -Werror=implicit-function-declaration -fPIC -shared -I"$inc" -I"$out" "$out/${name}_lua.c" \
        "$out/lib$name.a" -L"$leanlib" -Wl,-rpath,"$leanlib" -lleanshared -o "$out/$name.so"
done < lua-modules.txt
