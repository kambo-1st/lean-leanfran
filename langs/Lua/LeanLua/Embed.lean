import Leanfran.Embed
import Leanfran.Version

open Lean Leanfran Leanfran.Embed

namespace LeanLua.Embed

private def host := include_str "../support/host.py"

private def launch : Host.Launch := fun _ => return .ok ("python3", #["-I", "-c", host])

private def scan (version : String) (ctx : Context) : IO (Except Failure (Scan × Unit)) := do
  let result ← Host.scan launch Leanfran.version version ctx
  let packages ← Workspace.packages ctx.root ctx.settings.require
  return result.map fun (s, _) =>
    let inputs := sha256 (toJson (s.inputs, s.blocks, Leanfran.version)).compress
    let blocks := s.blocks.map fun b => {b with hash := sha256 (b.prelude ++ b.text)}
    let functions := s.functions.map fun f => {f with hash := sha256 f.data.compress}
    let key := sha256 (toJson (inputs, packages, ctx.settings.require, functions.map (·.hash))).compress
    let field := fun k => ((s.data.getObjValAs? String k).toOption.getD "").replace "@key@" key
    let workspace : Array WorkspaceFile := #[
      {path := "lua.json", text := field "jobs"},
      {path := "lua-modules.txt", text := field "modules"},
      {path := "build-lua.sh", text := include_str "../support/build-lua.sh"}]
    let data := Json.mkObj [("models", toJson (field "models")), ("snapshots", (s.data.getObjVal? "snapshots").toOption.getD .null)]
    ({s with inputs, proofInputs := inputs, blocks, functions, workspace, data}, ())

private def base (version : String) : Backend := {
  lang := "lua"
  generatorVersion := version
  State := Unit
  projectFile? := none
  scan := scan version
  translate := Host.translate launch Leanfran.version version
  requireRetained := true
  lakefile := "name = \"lua_project\"\ndefaultTargets = [\"LeanLuaLib\", \"LeanLuaEmbed\", \"LeanLuaCsimp\"]\n" ++
    String.join (["LeanLuaLib", "LeanLuaModel", "LeanLuaEmbed", "Proofs"].map fun name =>
      s!"\n[[lean_lib]]\nname = \"{name}\"\nglobs = [\"{name}.+\"]\n") ++ "\n[[lean_lib]]\nname = \"LeanLuaModels\"\n\n[[lean_lib]]\nname = \"LeanLuaCsimp\"\n"
  supportFiles := #[
    {path := "LeanLuaLib/VM.lean", text := include_str "../support/VM.lean"},
    {path := "LeanLuaLib/Bindings.lean", text := include_str "../support/Bindings.lean"}]
  csimp := "LeanLuaCsimp"
  ownedDirs := #["LeanLuaEmbed"]
  verificationDir := "."
  columnUnit := .codePoint
  generate := fun _ _ _ _ => return .ok #[]
  extraOutputs := fun _ _ _ _ => return .ok #[]
}

-- Use the same proved targets for direct calls and for callbacks from compiled Lean.
def backend (version : String) : Backend := {base version with
  extraOutputs := fun ctx _ scan _ => do
    let .ok lock ← Verify.readLock ctx.root "lua" | return .error (.content "cannot read leanfran.lock")
    let .ok saved := lock.section? "lua" | return .error (.content "invalid Lua lock")
    let applied ← Csimp.applied (base version) ctx.root scan (saved.getD {})
    return applied.map fun (replacements : Array Leanfran.Embed.Csimp) =>
      let header : Header := {lang := "lua", generator := version}
      let field := fun k => (scan.data.getObjValAs? String k).toOption.getD ""
      let flags := replacements.toList.filterMap fun r => do
        let id ← r.extern.dropPrefix? "lua:"
        return "[" ++ (toJson r.spec).compress ++ "] = " ++ (toJson id.toString).compress
      let text := "-- " ++ header.text ++ "\nlocal models = " ++ field "models" ++
        "\nlocal sources = {\n" ++ field "snapshots" ++ "\n}\nlocal replaced = {" ++
        String.intercalate ", " flags ++ "}\n" ++ include_str "../support/runtime.lua"
      #[{path := "leanfran_lua.lua", text}]
}

end LeanLua.Embed
