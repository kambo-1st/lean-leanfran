import LeanLuaEmbed.width

private def row (x y : Int) : IO Unit :=
  IO.println s!"{x} {y} {LeanLuaEmbed.width.widthSpec x y}"

def main : IO Unit := do
  let edges : List Int := [1, 2, 3, 9007199254740992, 9007199254740993, 9223372036854775806, 9223372036854775807]
  for x in edges do
    for y in edges do row x y
  let mut seed : UInt64 := 20261226
  for _ in [:10000] do
    seed := seed * 6364136223846793005 + 1442695040888963407
    let x := seed.toNat % 9223372036854775807 + 1
    seed := seed * 6364136223846793005 + 1442695040888963407
    row x (seed.toNat % 9223372036854775807 + 1)
