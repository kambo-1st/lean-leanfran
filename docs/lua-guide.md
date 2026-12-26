# Lua guide

## Install

Build `lake build leanfran` at the repository root with Lean 4.35.0. Add `.lake/build/bin` to PATH. Verification uses Python 3.10+ and stock PUC Lua 5.4.9 on Linux x86-64. Set `LEANFRAN_LUA` to the Lua executable if it is not named `lua`. The development shell `nix develop .#lua` includes the compiler inputs and Lua headers.

## Quick start

In the [width sample](../langs/Lua/samples/width), run

```sh
leanfran --lang lua sync
leanfran --lang lua check --require proved
leanfran --lang lua status --require proved
lua -e 'assert(dofile("width.lua")(3, 5) == 3)'
```

The [application](../langs/Lua/samples/width/width.lua) runs on stock Lua. Verification reads the file without modifying it or invoking the chunk.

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

## Lean blocks

Put the specification and predicates in a Lua long comment with `leanfran:lean` on its opening line. Use matching delimiters such as `--[=[leanfran:lean` and `]=]` if the Lean text contains `]]`. The short `leanfran:model` comment refers to declarations in that block. Ordinary comments are ignored.

`sync` builds the block as `LeanLuaEmbed.width` and records it in the manifest. Lean diagnostics refer back to lines in the Lua file. `check` generates `LeanLuaModel.width` from the bytecode and checks the [proofs](../langs/Lua/samples/width/lean/Proofs/Width.lean).

### Imports and shared blocks

The opening line accepts `imports` for Lean modules and `uses` for other Lua blocks. Separate multiple names with commas. A local Lean package can supply definitions through the shared [Lake dependency settings](generate-guide.md#settings-of-sync-check-and-status).

```toml
[[require]]
name = "support"
path = "support"
```

For example, let `support/Support.lean` define `Support.width` and let a block in `limits.lua` define `zero : Int`. Include both Lua files in `sources`. A helper block can omit the model directive. The width block can then use both definitions.

```lua
--[[leanfran:lean imports=Support uses=limits
def widthSpec (n k : Int) : Int := Support.width n k
def positive (n k : Int) : Bool := n > zero && k > 0
def bounded (n k w : Int) : Bool := w > 0 && w ≤ n && w ≤ k
]]
```

`imports` adds a Lean import. `uses` imports and opens the generated block namespace. Keep the model names local to the block and adjust the proofs to unfold the imported definitions. Changes to the local dependency or the shared block invalidate verification. For native generation, include the same dependencies in the Lake project that builds the module.

## Types

Verification binds fixed arguments by position. A successful call returns exactly one scalar. List argument types in `args` and specify the return type with `result`. Each defaults to `Int`.

| Lean type | Lua values and operations |
| --- | --- |
| `Int` | Signed 64-bit integers. The model wraps addition, subtraction, multiplication and unary minus. It uses floor division and the corresponding modulo. Division by zero fails. |
| `Bool` | Lua booleans. The model supports equality, conditions and `not`. Only `false` is false among supported scalars. |
| `String` | Valid UTF-8 strings, including embedded NUL. Equality and concatenation preserve bytes. Lua's `#` counts UTF-8 bytes. |

The native adapter rejects wrong arity, an argument of the wrong type, a false precondition or an unrepresentable result. Integers must pass `lua_isinteger`. Even `1.0` fails.

## Generated code

### Project wrapper

`sync` generates `leanfran_lua.lua` in the project root and a native build script in the workspace. From the width project in the Lua development shell, run

```sh
leanfran --lang lua sync
bash .leanfran/lua/workspace/build-lua.sh
lua -e 'local api = require("leanfran_lua"); assert(api.call("width", 8, 3) == 3)'
```

The script generates C adapters for the selected specifications and predicates, builds them and links Lua modules. Give `LEANFRAN_CLI` the absolute path to the executable if it is outside PATH. Run the wrapper from the project root. It checks the selected Lua files on load, on calls and before testing. If a file changed, rerun `sync` and rebuild. Use `status` to check the lock, external packages and proofs. Commit the wrapper alongside the manifest and lock. The wrapper contains a copy of the selected Lua source bytes for freshness checks.

`api.call(id, ...)` calls the specification with its precondition check. When `check` proves a refinement, the shared replacement machinery can select a Lua implementation for this call. The model must have no `requires`. For an `Int` parameter, the proof assumes a signed 64-bit input. The wrapper enforces this by checking the Lua integer width and rejecting floats, including integral values such as `1.0`. It also checks booleans and UTF-8 strings. When several implementations qualify, the first id in sorted order wins. The next `sync` withdraws a replacement whose proof or inputs changed. An `ensures`-only model supports testing and proof checking without exposing a callable specification.

### Calls from compiled Lean

After `check`, run `bash .leanfran/lua/workspace/build-lua.sh` to apply the proved replacements inside compiled Lean functions. The [fixture](../maint/Lua/fixtures/functions.lua) defines `reverseDiff x y := difference y x`. Even though `reverseDiff` has a precondition and runs in Lean, its call to `difference` runs the proved Lua function `diff`. Use `@[noinline]` on a specification to preserve its call sites. Calls that Lean has already inlined keep the Lean code.

A Lean caller can produce integers beyond Lua's range. In that case the call uses the original Lean definition. The same fallback applies when the Lua target is unavailable or the protected call fails. Property tests run the Lean oracle with replacement disabled. After a proof edit, run `sync` and reload the project wrapper to withdraw stale targets. Rebuild to pick up new replacements.

### Standalone native module

From the sample project, use the same toolchain as the compiler and set `LUA_INC` to the directory containing Lua 5.4.9 headers.

```sh
leanfran --lang lua sync
lake build LeanLuaEmbed
lake env leanfran --lang lua module generate --module-name LeanLuaEmbed.width \
  --roots LeanLuaEmbed.width.widthSpec --rename LeanLuaEmbed.width.widthSpec=width \
  --prefix verified --output-dir out
lake env leanfran --lang lua build --output-dir out
leanlib="$(lean --print-prefix)/lib/lean"
cc -std=c11 -O2 -fPIC -shared -I"$LUA_INC" -Iout out/verified_lua.c \
  out/libverified.a -L"$leanlib" -Wl,-rpath,"$leanlib" -lleanshared -o out/verified.so
LUA_CPATH="$PWD/out/?.so;;" lua -e 'local v=require("verified"); assert(v.width(8,3)==3); assert(not pcall(v.width,8,0))'
```

The adapter uses the C backend's export metadata. Matching `refines` declarations supply the executable `requires` check when generating from the project root. The width example has a precondition, so it runs in Lean. For eligible proofs, standalone modules embed the verified Lua source and can call it from compiled code without loading `leanfran_lua.lua`. Regenerate, rebuild and relink standalone modules after changes to proofs or inputs. A deployed binary keeps the replacements selected at generation time.

Install `verified.so` on `package.cpath` and keep the matching Lean shared runtime available at its recorded path. For static registration, compile the adapter and the [host example](../maint/Lua/host.c) against Lua's static library and the flags of `pkg-config --cflags --libs out/verified.pc`. The host puts `luaopen_verified` in `package.preload`. Both modes support repeated loads. Initialization is process-wide. Use one thread, close Lua states before exiting and keep the module and Lean runtime loaded for the life of the process. Do not unload and reinitialize them. The boundary checks and conversions run on each call.

## Commands

- `sync` writes the Lua wrapper and prepares the workspace in `.leanfran/lua/workspace`.
- `check` syncs, translates the selected functions, builds the models and proofs and writes `leanfran.lock`.
- `status` compares the current inputs and the lock. Add `--output json` for machine-readable results.
- `module generate` writes C sources and the Lua adapter. `build` builds the C archive. Link the adapter as shown above.

## Configuration

The project file `leanfran.toml` selects sources relative to its directory.

```toml
[embed.lua]
sources = ["width.lua"]
```

The default source pattern is `**/*.lua`. Hidden directories are excluded. Keep generated files outside the selected inputs.

## Verifying functions

### Marking a function

Put model directives in the leading comments. A file can return a bare function or a table of named functions. For a table, select each export by name. See the [complete fixture](../maint/Lua/fixtures/functions.lua) and its [proofs](../maint/Lua/fixtures/lean/Proofs/Functions.lean).

```lua
-- leanfran:model name=flip args=Bool result=Bool refines=invert
-- leanfran:model name=identity args=String result=String ensures=equal:same
```

Options are separated by spaces. Use simple ASCII Lean identifiers, with dots for qualification. Supply at least one of `refines` and `ensures`.

| Option | Meaning |
| --- | --- |
| `id=width` | Stable id. Defaults to the dotted source path without the extension, followed by the export name for table fields. |
| `name=flip` | Name in the returned table. Omit for a bare function. |
| `spec=functions` | Block declaring the contract. Defaults to the current file. See [mirror.lua](../maint/Lua/fixtures/mirror.lua). |
| `args=Int,Bool,String` | Argument types in order. Defaults to one `Int` per formal parameter. |
| `result=Bool` | Type of the single result. Defaults to `Int`. |
| `requires=positive` | Optional Boolean precondition on the arguments. |
| `refines=widthSpec` | Specification with the same argument and result types. |
| `ensures=bounds:bounded` | Boolean predicate on the arguments followed by the result. Repeat with distinct labels. |

### Obligations and proof status

The refinement obligation states that the interpreter terminates successfully with exactly the specified result for every allowed input. The bounds proof transfers the specification theorem using that equality. If equality fails, a weaker postcondition can still hold. Returning 1 always satisfies the width bounds under positivity, but fails refinement. Reversing the comparison returns 5 for (3, 5), where the specification returns 3.

Place proof modules under `lean/Proofs/`. Import the generated model and prove each labeled obligation in its namespace. For example, the width proof uses the refinement theorem and a lemma about the specification.

```lean
theorem proof.bounds : obligation.bounds := by
  intro x y hx hy h
  exact ⟨_, proof.refines x y hx hy h, width_ok x y h⟩
```

Commit the Lua source, generated wrapper, proof modules, lock and manifest. Use `--require proved` for CI. Unsupported inputs are `unextracted`. Proofs can be `missing`, `failed`, `sorry`, `axioms` or `proved`. Changes to the source, embedded block, directive, proof sources, settings or tool versions invalidate the recorded result. Empty selection is an error.

### Random tests

After building the native modules, run the following from the project root.

```sh
lua -e 'require("leanfran_lua").checkModel()'
LEANFRAN_RUNS=500 LEANFRAN_SEED=42 lua -e 'require("leanfran_lua").checkModel("width")'
```

`checkModel(id, runs, seed)` checks one model or all extracted models if the id is omitted. Defaults are 200 accepted inputs and seed 1. The generator includes boundary values. A false precondition discards the input, with a limit of 100 discards per requested run. The tester checks refinement against the original Lean body, then postconditions in declaration order. It shrinks a failing input while preserving the failing label, reports the original zero-based run and seed, and continues testing other functions. A failing native specification is reported separately.

The [native test](../maint/Lua/test-native.sh) compares both linkage modes and the original source with a Lean oracle on boundary cases and 10,000 seeded inputs. It also checks repeated loading, separate Lua states and invalid calls. The kernel checks the universal claims independently of these tests.

## Limits

Discovery uses text-only `loadfile` and `string.dump` under `lua -E`. It validates the dump ABI and resolves the compiled return registers and table fields without running the chunk. The supported subset includes moves, literals, scalar operations above, integer comparisons, forward branches and single returns. Functions may call earlier immutable local functions in the same chunk. Calls must have the declared number of scalar arguments and return one scalar. You can save the result in a local, use it in an expression, pass it to another call or return it directly.

In the [fixture](../maint/Lua/fixtures/functions.lua), `composed` calls `reverse`, which calls `diff`. The [caller proof](../maint/Lua/fixtures/lean/Proofs/Functions.lean) covers the compiled bodies of both helpers. It does not assume either helper meets a contract. Private helpers need no directive. The lock records helper bytecode and dependencies on separately modeled functions such as `diff`. Changing a helper invalidates the caller's recorded proof.

Dynamic, recursive and cross-file calls, mutable captures, dynamic initialization, tables as data, floats, loops, variable arguments, multiple results and LuaJIT are outside the subset. Unsupported bytecode produces `unextracted`. An operation on unsupported operand types yields no successful result in the Lean interpreter.

The trusted boundary includes the stock compiler, dump reader, instruction decoder, the agreement of [the Lean semantics](../langs/Lua/support/VM.lean) with the stock VM and the normal execution environment without debug hooks or bytecode substitution. The proof concerns the decoded function. It assumes adequate resources and the declared precondition. Native execution additionally relies on the Lean and C compilers, runtime and adapter.
