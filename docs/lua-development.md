# Lua development

## Layout

`langs/Lua/LeanLua/Cli.lean` registers the shared module and proof commands. `Embed.lean` uses the common workspace and lock. The embedded Python host implements the scan and translate protocol. `Generate.lean` consumes the C backend's typed exports and emits the native adapter.

## Conventions

Read the Lean block and model directive from leading Lua comments. Return the block and its source map through the shared scan protocol. Keep proofs under `lean/Proofs/`. Use the shared installation step for the generated Lua wrapper. Keep native build artifacts in the workspace or the requested output directory. Review each new opcode against PUC Lua's compiler and VM. Update the model, diagnostics and negative cases together. Bump the generator version for changes affecting an obligation, translation or generated code.

Resolve calls from the compiled closure captures. Track the known callee in each register across forward branches and reject ambiguous targets. Translate reachable helpers in definition order. Each call runs in a fresh register frame. Keep the helper prototypes in the lock and report separately modeled callees through the shared dependency field.

`Csimp.lean` reads the replacements selected by `Leanfran.Embed.Csimp.applied` and checks the compiled signatures. The Lua build uses the C backend's call rewriter on Lake modules and the generated export module. The adapter scopes callbacks to the active Lua state. The bridge checks integer range and consumes owned Lean arguments only on successful dispatch. Plain C callers and the property oracle keep the original bodies.

## Testing

Run `make check BACKENDS=Lua` or enter `nix develop .#lua` and run `make -C langs/Lua check`. Outside Nix set `LUA_SRC` to the built stock Lua 5.4.9 src directory and put it on PATH. The verification tests inspect individual lock records. The native tests use the Lean specification as an oracle. `maint/Lua/test-project.sh` checks the generated wrapper, proof-driven dispatch, withdrawal of stale replacements, property testing and shrinking. The test counts Lua calls from compiled code, checks the oracle separately and loads the standalone module in a fresh process.

## Publishing

The compiler bundles the scanner and support files. There is no separate Lua package or registry upload.
