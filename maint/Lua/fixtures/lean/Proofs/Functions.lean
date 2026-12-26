import LeanLuaModels

open LeanLuaEmbed.functions
namespace LeanLuaModel.functions

theorem reverse.proof.refines : reverse.obligation.refines := by
  intro x y hx hy h
  rfl

theorem diff.proof.refines : diff.obligation.refines := by
  intro x y hx hy
  rfl

theorem composed.proof.refines : composed.obligation.refines := by
  intro x y hx hy
  change some (LeanLua.wrap (LeanLua.wrap (y - x) - LeanLua.wrap (y - x))) = some 0
  rw [Int.sub_self]
  rfl

theorem flip.proof.refines : flip.obligation.refines := by
  intro x
  rfl

theorem join.proof.refines : join.obligation.refines := by
  intro x y
  simp [join, LeanLua.execute, LeanLua.run, LeanLua.concat, append]

theorem add.proof.refines : add.obligation.refines := by
  intro x y z hx hy hz h
  simp [add, LeanLua.execute, LeanLua.run, LeanLua.read, LeanLua.arithmetic,
    LeanLua.wrap, sum, small] at *
  omega

theorem identity.proof.equal : identity.obligation.equal := by
  intro s
  exact ⟨s, rfl, by simp [same]⟩

end LeanLuaModel.functions

theorem LeanLuaModel.mirror.proof.equal : LeanLuaModel.mirror.obligation.equal := by
  intro s
  exact ⟨s, rfl, by simp [same]⟩
