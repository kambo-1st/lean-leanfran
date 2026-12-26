import LeanLua.Csimp

open Lean LeanC Leanfran
open Leanfran.Module (Job Summary)

namespace LeanLua

/-- Preconditions of the selected specifications, read from the same directives as check. -/
private def bindings (version : String) (env : Environment) (stem : String) (mod : Name)
    (workspace : Option String) : ExceptT String IO (Std.HashMap Name Name × Array Bridge) := do
  let root := workspace.map System.FilePath.mk |>.getD (← IO.currentDir)
  let some project ← Config.load root | return ({}, #[])
  let some config := project.embed? "lua" | return ({}, #[])
  let settings : Leanfran.Embed.Settings := {config, require := project.require}
  let backend := Embed.backend version
  let ctx : Leanfran.Embed.Context := {(default : Leanfran.Embed.Context) with
    lang := "lua", root, dir := root, app := ← IO.appPath, settings}
  let (scan, _) ← match ← backend.scan ctx with
    | .error e => throw (e.message ++ e.output)
    | .ok result => pure result
  let mut found : Std.HashMap Name Name := {}
  if workspace.isNone then
    for f in scan.functions do
      let .ok fields := f.data.getObjVal? "contract" | throw "missing Lua contract"
      let get := fun k => (fields.getObjValAs? String k).toOption.getD ""
      unless get "module" == mod.toString do continue
      if get "refines" == "" || get "requires" == "" then continue
      let spec := (get "refines").toName
      let pre := (get "requires").toName
      if let some prev := found[spec]? then
        unless prev == pre do throw s!"conflicting preconditions for {spec}"
      found := found.insert spec pre
  let .ok lock ← Leanfran.Embed.Verify.readLock root "lua" | throw "cannot read leanfran.lock"
  let .ok saved := lock.section? "lua" | throw "invalid Lua lock"
  let .ok applied ← Leanfran.Embed.Csimp.applied backend root scan (saved.getD {})
    | throw "invalid Lua replacements"
  return (found, ← bridges env stem scan applied)

private def wrapper (entry : Export) (pre : Option Export) (dispatch : Option String) : Except String String := do
  if entry.io || entry.exception.isSome || !(entry.args.push entry.result).all (fun t => t == .int || t == .bool || t == .string) then
    throw s!"'{entry.name}' requires a pure Int, Bool or String signature"
  let mut checks := ""
  let mut inputs := ""
  let mut args := ""
  let mut drops := ""
  for ty in entry.args, i in [:entry.args.size] do
    let n := i + 1
    if ty == .string then
      checks := checks ++ s!"    luaL_argcheck(L, lua_type(L, {n}) == LUA_TSTRING, {n}, \"expected string\");\n"
      inputs := inputs ++ s!"    lf_str a{i};\n    a{i}.ptr = (char *)lua_tolstring(L, {n}, &a{i}.len);\n"
      args := args ++ s!"a{i}, "
      continue
    let kind := if ty == .int then "integer" else "boolean"
    checks := checks ++ s!"    luaL_argcheck(L, lua_is{kind}(L, {n}), {n}, \"expected {kind}\");\n"
    if ty == .int then
      inputs := inputs ++ s!"    lf_int a{i} = lf_int_from_i64(lua_tointeger(L, {n}));\n"
      args := args ++ s!"&a{i}, "
      drops := drops ++ s!"    lf_int_free(&a{i});\n"
    else
      inputs := inputs ++ s!"    bool a{i} = lua_toboolean(L, {n});\n"
      args := args ++ s!"a{i}, "
  let mut guardCode := "    bool valid = true;\n"
  if let some p := pre then
    unless p.args == entry.args && p.result == .bool && !p.io && p.exception.isNone do
      throw s!"invalid precondition {p.name} for {entry.name}"
    guardCode := "    bool allowed = false;\n" ++
      s!"    bool valid = {p.symbol}({args}&allowed, NULL) == LF_OK && allowed;\n"
  let convert := if entry.result == .int then
      "    int64_t value = 0;\n    ok = ok && lf_int_to_i64(&out, &value);\n    lf_int_free(&out);\n"
    else ""
  -- lua_pushlstring can raise before C regains control. A to-be-closed
  -- userdata owns the returned buffer during the copy, including on error.
  let prepare := if entry.result == .string then
      "    lf_str *pending = lua_newuserdatauv(L, sizeof(lf_str), 0);\n" ++
      "    *pending = (lf_str){0};\n    lua_newtable(L);\n" ++
      "    lua_pushcfunction(L, release_string);\n    lua_setfield(L, -2, \"__close\");\n" ++
      "    lua_setmetatable(L, -2);\n    lua_toclose(L, -1);\n"
    else ""
  let push := if entry.result == .int then "lua_pushinteger(L, value)"
    else if entry.result == .string then "*pending = out;\n    lua_pushlstring(L, out.ptr, out.len)"
    else "lua_pushboolean(L, out)"
  let enter := dispatch.map (fun stem =>
    "    lf_lua_scope scope = {L, lua_gettop(L)};\n" ++
    s!"    lf_lua_dispatch previous = lf_{stem}_lua_set_dispatch((lf_lua_dispatch)" ++ "{&scope, dispatch_lua});\n") |>.getD ""
  let leave := dispatch.map (fun stem =>
    s!"    lf_{stem}_lua_set_dispatch(previous);\n    lua_settop(L, scope.top);\n") |>.getD ""
  return s!"static int call_{entry.symbol}(lua_State *L) " ++ "{\n" ++
    s!"    if (lua_gettop(L) != {entry.args.size}) return luaL_error(L, \"wrong argument count\");\n" ++
    checks ++ prepare ++ inputs ++ enter ++ guardCode ++ "    " ++ entry.result.cName ++ " out = {0};\n" ++
    s!"    bool ok = valid && {entry.symbol}({args}&out, NULL) == LF_OK;\n" ++ leave ++ convert ++ drops ++
    "    if (!valid) return luaL_error(L, \"precondition failed\");\n" ++
    "    if (!ok) return luaL_error(L, \"Lean call failed or integer out of range\");\n" ++
    s!"    {push};\n    return 1;\n" ++ "}\n\n"

private def generate (version : String) (env : Environment) (lean : Lake.LeanInstall)
    (job : Job LeanC.Cli.Data) : ExceptT String IO Summary := do
  let target := LeanC.Cli.targetOf job
  let stem := target.cPrefix
  let some out := job.output? | throw "--output-dir is required"
  let workspace ← IO.getEnv "LEANFRAN_LUA_PROJECT"
  let (pre, targets) ← bindings version env stem job.module workspace
  let roots := if job.roots.isEmpty then LeanC.defaultRoots env job.module else job.roots
  let all := (roots ++ roots.filterMap (pre[·]?)).toList.eraseDups.toArray
  let generated ← generateFiles LeanC.Cli.generatorVersion env lean target out.path all job.data.checks job.data.renames
  let header : Header := {lang := "lua", generator := version, module? := some target.moduleName}
  let mut code := s!"/* {header.text} */\n#include <lua.h>\n#include <lauxlib.h>\n#include \"{stem}.h\"\n" ++
    "_Static_assert(LUA_VERSION_NUM == 504 && LUA_MAXINTEGER == INT64_MAX, \"expected Lua 5.4 with 64-bit integers\");\n\n"
  if !targets.isEmpty then
    writeBridges out.path stem targets
    code := code ++ "#include <string.h>\n" ++ dispatchHeader stem ++ (include_str "../support/dispatch.c")
  if generated.exports.any (fun e => roots.contains e.name && e.result == .string) then
    code := code ++ "static int release_string(lua_State *L) {\n" ++
      "    lf_str *value = lua_touserdata(L, 1);\n    lf_free(value->ptr);\n    return 0;\n}\n\n"
  let mut rows := ""
  let mut functions := #[]
  for entry in generated.exports do
    unless roots.contains entry.name do continue
    let guard? ← match pre[entry.name]? with
      | none => pure none
      | some p => do
        let some g := generated.exports.find? (·.name == p) | throw s!"missing precondition {p}"
        pure (some g)
    let name := (entry.symbol.drop (stem.length + 1)).toString
    code := code ++ (← ofExcept (wrapper entry guard? (if targets.isEmpty then none else some stem)))
    rows := rows ++ "        {\"" ++ name ++ "\", call_" ++ entry.symbol ++ "},\n"
    functions := functions.push {lean := entry.name.toString, name}
  if functions.isEmpty then throw "no Lua exports selected"
  code := code ++ s!"int luaopen_{stem}(lua_State *L) " ++ "{\n" ++
    s!"    if ({stem}_init(NULL) != LF_OK) return luaL_error(L, \"Lean initialization failed\");\n" ++
    "    static const luaL_Reg api[] = {\n" ++ rows ++ "        {NULL, NULL}\n    };\n" ++
    (if targets.isEmpty then "    luaL_newlib(L, api);\n" else
      "    luaL_newlibtable(L, api);\n" ++
      (if workspace.isSome then "    if (lua_gettop(L) > 1 && lua_istable(L, 1)) lua_pushvalue(L, 1); else lua_pushnil(L);\n"
       else standalone targets) ++
      "    luaL_setfuncs(L, api, 1);\n") ++ "    return 1;\n}\n"
  let file := out.path / s!"{stem}_lua.c"
  IO.FS.writeFile file code
  return {module := target.moduleName, functions, files := (generated.files.push file).map (·.toString)
          skipped := generated.skipped, externs := generated.externs}

def language (version : String) : Leanfran.Module.Language LeanC.Cli.Data := {
  LeanC.Cli.moduleGenerate with
  lang := "lua"
  summary := "Generate a Lua adapter and the C API for a Lean module."
  emit := fun _ => do
    let lean ← Lake.LeanInstall.get (← Lean.findSysroot)
    return fun job => do
      match ← (generate version (← getEnv) lean job).run with
      | .ok summary => return summary
      | .error message => return .failure job.module Leanfran.Cli.Exit.content message }

end LeanLua
