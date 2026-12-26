import LeanLua.Generate
import Leanfran.Check

open Lean Leanfran

namespace LeanLua.Cli

def generatorVersion : String := "5"

def policy : Check.Policy := {library := #[`LeanLuaLib], models := #[`LeanLuaModel], ok := #[``Option.some]}

def generateBackend : Leanfran.Generate.Backend := {LeanC.Cli.generateBackend with lang := "lua"}

def program : Leanfran.Cli.Program := {
  name := "leanfran --lang lua"
  synopsis := #["leanfran --lang lua <command> [options]", "leanfran --lang lua --version",
    "leanfran --lang lua --generator-version"]
  commands := #[Module.command (language generatorVersion), LeanLua.buildCommand,
    Check.command "lua" policy, Check.theoremsCommand "lua" policy] ++
    Leanfran.Embed.commands (LeanLua.Embed.backend generatorVersion) }

unsafe def main (args : List String) : IO UInt32 := do
  enableInitializersExecution
  match args with
  | ["--version"] => IO.println Leanfran.versionLine; return 0
  | ["--generator-version"] => IO.println generatorVersion; return 0
  | _ => Leanfran.Cli.dispatch program args

end LeanLua.Cli
