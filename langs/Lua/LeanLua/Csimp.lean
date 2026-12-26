import LeanC.Cli
import LeanLua.Embed

open Lean LeanC LeanC.Embed.Csimp

namespace LeanLua

structure Bridge where
  native : Replacement
  id : String
  args : Array String
  result : String
  source : String
  field : Option String

-- Both Int and String compile to lean_object*. Check the imported declaration
-- as well as the ABI before selecting the corresponding object operations.
private def matchesType (result : String) : List String → Expr → Bool
  | [], ty => ty.isConstOf result.toName
  | arg :: rest, .forallE _ ty body _ => ty.isConstOf arg.toName && matchesType result rest body
  | _, _ => false

/-- Only use replacements from fresh proofs for declarations in this compilation. -/
def bridges (env : Environment) (stem : String) (scan : Leanfran.Embed.Scan)
    (applied : Array Leanfran.Embed.Csimp) : ExceptT String IO (Array Bridge) := do
  let mut found := #[]
  for c in applied do
    let some id := c.extern.dropPrefix? "lua:" | continue
    let some f := scan.functions.find? (·.id == id.toString) | continue
    let spec := c.spec.toName
    let some info := env.find? spec | continue
    let some idx := env.getModuleIdxFor? spec | continue
    unless env.header.moduleNames[idx.toNat]! == c.module.toName do continue
    let contract ← f.data.getObjVal? "contract"
    let args ← contract.getObjValAs? (Array String) "args"
    let result ← contract.getObjValAs? String "result"
    unless matchesType result args.toList info.type do continue
    let some r ← replacement? env spec s!"lf_{stem}_lua_{found.size}" | continue
    let abi := fun (t : String) => if t == "Bool" then "uint8_t" else "lean_object*"
    if args.isEmpty || args.map abi != r.params.map (·.1) || abi result != r.result then continue
    found := found.push {
      native := r, id := f.id, args, result,
      source := ← f.data.getObjValAs? String "source", field := (contract.getObjValAs? String "name").toOption}
  return found

private def tag (ty : String) := if ty == "Int" then "i" else if ty == "Bool" then "b" else "s"

private def bridgeCode (b : Bridge) : String := Id.run do
  let r := b.native
  let mut params := #[]
  let mut names := #[]
  let mut inputs := ""
  let mut release := ""
  for ty in b.args, (abi, borrowed) in r.params, i in [:b.args.size] do
    params := params.push s!"{abi} a{i}"
    names := names.push s!"a{i}"
    if abi == "lean_object*" && !borrowed then release := release ++ s!"    lean_dec(a{i});\n"
    if ty == "Int" then
      inputs := inputs ++ s!"    args[{i}].integer = (int64_t)lean_int64_of_int(a{i});\n" ++
        s!"    lean_object *v{i} = lean_int64_to_int(args[{i}].integer);\n" ++
        s!"    bool fits{i} = lean_int_dec_eq(v{i}, a{i});\n    lean_dec(v{i});\n    if (!fits{i}) goto spec;\n"
    else if ty == "Bool" then inputs := inputs ++ s!"    args[{i}].boolean = a{i};\n"
    else inputs := inputs ++ s!"    args[{i}].bytes.ptr = (char *)lean_string_cstr(a{i});\n" ++
      s!"    args[{i}].bytes.len = lean_string_size(a{i}) - 1;\n"
  let convert := if b.result == "Int" then "lean_int64_to_int(out.integer)"
    else if b.result == "Bool" then "out.boolean"
    else "lean_mk_string_from_bytes(out.bytes.ptr, out.bytes.len)"
  return "\nextern " ++ r.prototype r.symbol ++
    s!"{r.result} {r.bridge}({", ".intercalate params.toList}) " ++ "{\n" ++
    s!"    lf_lua_value args[{b.args.size}], out;\n    if (!active.call) goto spec;\n" ++ inputs ++
    s!"    if (!active.call(active.context, \"{b.id}\", \"{String.join (b.args.toList.map tag)}\", args, '{tag b.result}', &out)) goto spec;\n" ++
    release ++ s!"    return {convert};\nspec:\n    return {r.symbol}({", ".intercalate names.toList});\n" ++ "}\n"

def dispatchHeader (stem : String) := (include_str "../support/dispatch.h") ++
  s!"lf_lua_dispatch lf_{stem}_lua_set_dispatch(lf_lua_dispatch next);\n"

def writeBridges (out : System.FilePath) (stem : String) (targets : Array Bridge) : IO Unit := do
  let path := out / s!"{stem}.c"
  let text ← IO.FS.readFile path
  IO.FS.writeFile path (text ++ "\n" ++ dispatchHeader stem ++
    "static _Thread_local lf_lua_dispatch active;\n" ++
    s!"lf_lua_dispatch lf_{stem}_lua_set_dispatch(lf_lua_dispatch next) " ++ "{\n" ++
    "    lf_lua_dispatch previous = active;\n    active = next;\n    return previous;\n}\n" ++
    String.join (targets.toList.map bridgeCode))
  let path := out / "leanfran.json"
  let json ← IO.ofExcept (Json.parse (← IO.FS.readFile path))
  IO.FS.writeFile path ((json.setObjVal! "lua" (toJson (targets.map (·.native)))).compress ++ "\n")

/-- Standalone adapters carry the exact Lua bytes selected at generation time. -/
def standalone (targets : Array Bridge) : String := Id.run do
  let mut code := "    lua_newtable(L);\n"
  for source in (targets.toList.map (·.source)).eraseDups do
    let mut bytes := ""
    for ch in source.toList, i in [:source.length] do
      if i % 2 == 0 then bytes := bytes ++ "\\x"
      bytes := bytes.push ch
    code := code ++ "    {\n" ++
      s!"        static const char text[] = \"{bytes}\";\n" ++
      "        const char *src = text;\n" ++
      "        if (strncmp(src, \"\\xef\\xbb\\xbf\", 3) == 0) src += 3;\n" ++
      "        if (*src == '#') src += strcspn(src, \"\\n\");\n" ++
      "        if (luaL_loadbufferx(L, src, sizeof(text)-1-(src-text), \"@verified\", \"t\") != LUA_OK) return lua_error(L);\n" ++
      "        lua_newtable(L);\n        lua_setupvalue(L, -2, 1);\n        lua_call(L, 0, 1);\n"
    for b in targets do
      unless b.source == source do continue
      code := code ++ (match b.field with
        | some field => s!"        lua_getfield(L, -1, \"{field}\");\n"
        | none => "        lua_pushvalue(L, -1);\n") ++
        s!"        lua_setfield(L, -3, \"{b.id}\");\n"
    code := code ++ "        lua_pop(L, 1);\n    }\n"
  return code

private def build (out : System.FilePath) (shared : Bool) : ExceptT String IO Unit := do
  let path := out / "leanfran.json"
  let mut hooks := none
  if ← path.pathExists then
    let json ← Json.parse (← IO.FS.readFile path)
    if let .ok data := json.getObjVal? "lua" then
      let targets : Array Replacement ← fromJson? data
      hooks := some {rewrite := rewrite targets, objects := fun ws modules tmp =>
        LeanC.Embed.replacedObjects ws modules tmp targets : BuildHooks}
  LeanC.build LeanC.Cli.generatorVersion (← IO.currentDir) out shared hooks

def buildCommand : Leanfran.Cli.Command := {LeanC.Cli.buildCommand with
  run := fun parsed => do
    match ← (build (parsed.getD "--output-dir" "") (parsed.flag "--shared")).run with
    | .ok () => return Leanfran.Cli.Exit.ok
    | .error message => Leanfran.Cli.Exit.fail Leanfran.Cli.Exit.content message }

end LeanLua
