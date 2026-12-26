#!/usr/bin/env bash
set -euo pipefail
cli=$(realpath "$1")
here=$(cd "$(dirname "$0")" && pwd)
sample="$here/../../langs/Lua/samples/width"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
cp "$sample"/{width.lua,lakefile.toml,lean-toolchain,leanfran.toml} .
cp "$here"/{consumer.lua,Oracle.lean,host.c} .
sed -i '/^]]/i def Test.flip (b : Bool) : Bool := !b\ndef increment (i : Int) : Int := i + 1' width.lua
"$cli" --lang lua sync
lake build LeanLuaEmbed
lake env lean --run Oracle.lean >oracle.txt
lake env "$cli" --lang lua module generate --module-name LeanLuaEmbed.width --output-dir out --prefix verified \
    --roots LeanLuaEmbed.width.widthSpec LeanLuaEmbed.width.Test.flip LeanLuaEmbed.width.increment --rename LeanLuaEmbed.width.widthSpec=width LeanLuaEmbed.width.increment=next
lake env "$cli" --lang lua build --output-dir out
leanlib="$(lean --print-prefix)/lib/lean"
inc=${LUA_INC:-${LUA_SRC:?set LUA_SRC to the Lua 5.4.9 src directory}}
lib=${LUA_LIB:-$LUA_SRC/liblua.a}
flags=(-std=c11 -O2 -Wall -Wextra -I"$inc" -Iout)
cc "${flags[@]}" -fPIC -shared out/verified_lua.c out/libverified.a \
    -L"$leanlib" -Wl,-rpath,"$leanlib" -lleanshared -o verified.so
LUA_CPATH="$PWD/?.so" "${LEANFRAN_LUA:-lua}" -E -e 'package.cpath=os.getenv("LUA_CPATH")' consumer.lua
# shellcheck disable=SC2046
cc "${flags[@]}" host.c out/verified_lua.c "$lib" $(pkg-config --libs out/verified.pc) -o host
./host
