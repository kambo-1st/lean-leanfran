import LeanLuaModel.width

open LeanLuaEmbed.width
namespace LeanLuaModel.width

private theorem width_ok (n k : Int) (h : positive n k = true) :
    bounded n k (widthSpec n k) = true := by
  simp [positive] at h
  simp only [bounded, Bool.and_eq_true, decide_eq_true_eq]
  unfold widthSpec
  omega

theorem proof.refines : obligation.refines := by
  intro x y hx hy h
  simp [LeanLuaModel.width, LeanLua.execute, LeanLua.run, LeanLua.read, LeanLua.test,
    widthSpec, positive, LeanLua.signed] at *
  all_goals (repeat' split) <;> (try simp_all) <;> omega

theorem proof.bounds : obligation.bounds := by
  intro x y hx hy h
  exact ⟨_, proof.refines x y hx hy h, width_ok x y h⟩

end LeanLuaModel.width
