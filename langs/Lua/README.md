# Leanfran for Lua

## Install

Build with `lake build leanfran` at the repository root. Put `.lake/build/bin`, Python 3.10+ and stock Lua 5.4.9 on PATH. The Linux development shell is `nix develop .#lua`.

## First Lean block

The [width project](https://github.com/conao3/lean-leanfran/tree/master/langs/Lua/samples/width) returns the smaller of two positive integers. In [width.lua](https://github.com/conao3/lean-leanfran/blob/master/langs/Lua/samples/width/width.lua), a long comment defines the specification and a short comment names the obligations. Stock Lua ignores both comments.

```lua
--[[leanfran:lean
def widthSpec (remaining size : Int) : Int := min remaining size
def positive (n k : Int) : Bool := n > 0 && k > 0
def bounded (n k w : Int) : Bool := w > 0 && w ≤ n && w ≤ k
]]

-- leanfran:model refines=widthSpec requires=positive ensures=bounds:bounded
return function(remaining, size)
    if remaining < size then
        return remaining
    end
    return size
end
```

[Width.lean](https://github.com/conao3/lean-leanfran/blob/master/langs/Lua/samples/width/lean/Proofs/Width.lean) proves that the result equals the specification and that it is positive and bounded by both inputs. Run these commands from `langs/Lua`.

```sh
cd samples/width
leanfran --lang lua sync
leanfran --lang lua check --require proved
leanfran --lang lua status --require proved
lua -e 'assert(dofile("width.lua")(8, 3) == 3)'
```

The workspace under `.leanfran/lua/` holds the Lean block, bytecode model and generated obligations. Each obligation has its own record in `leanfran.lock`.

To reuse external Lean code, add a Lake dependency with `[[require]]` in `leanfran.toml` and name the module in the opening comment, for example `--[[leanfran:lean imports=Support`. Use `uses=limits` to bring definitions from a block in `limits.lua` into scope. Keep verification proofs under `lean/Proofs/`.

### Generated wrapper

`sync` writes `leanfran_lua.lua`. In the Lua development shell, run the following from the width project to build the native Lean specification and check the Lua implementation against it.

```sh
bash .leanfran/lua/workspace/build-lua.sh
lua -e 'local api = require("leanfran_lua"); assert(api.call("width", 8, 3) == 3)'
LEANFRAN_SEED=42 lua -e 'require("leanfran_lua").checkModel("width")'
```

A file can also return a table of functions. Use one directive per named export, as in the [verification fixture](https://github.com/conao3/lean-leanfran/blob/master/maint/Lua/fixtures/functions.lua). The supported scalar types are `Int`, `Bool` and `String`. A model can have a refinement, labeled postconditions or both. Preconditions are optional. A function can call earlier immutable local functions, save intermediate results and pass them to other helpers.

The project wrapper and compiled Lean callers can invoke proved Lua functions with no explicit precondition. Build the native modules after `check` to apply replacements inside compiled functions. Mark a Lean specification `@[noinline]` to keep its calls available for replacement. Values outside Lua’s signed 64-bit range use the original Lean definition. The width example has a precondition, so its wrapper calls Lean. Property tests always use the original Lean definitions.

## Next steps

See the [Lua guide](https://github.com/conao3/lean-leanfran/blob/master/docs/lua-guide.md) for the verified subset, the proof assumptions and generated code for a native module. See [Lua development](https://github.com/conao3/lean-leanfran/blob/master/docs/lua-development.md) for testing.
