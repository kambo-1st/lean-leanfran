import support.VM

open LeanLua

private def selectMin : List Op :=
  [.compare 1 0 (.reg 1) false, .jump 1, .ret 0, .ret 1]

#guard execute selectMin [.int 3, .int 5] == some (.int 3)
#guard execute selectMin [.int 5, .int 3] == some (.int 3)
#guard execute selectMin [.int 4, .int 4] == some (.int 4)
#guard execute [.move 2 0, .literal 0 (.int 4) false, .ret 2] [.int 8] == some (.int 8)
#guard execute [.ret 2] [.int 8] == none
#guard execute [.jump 1, .ret 0] [.int 8] == none
#guard run 0 [.ret 0] (fun _ => some (.int 1)) == none
#guard arithmetic 0 9223372036854775807 1 == some (-9223372036854775808)
#guard arithmetic 1 (-9223372036854775808) 1 == some 9223372036854775807
#guard arithmetic 2 (-3) 4 == some (-12)
#guard arithmetic 3 3 (-2) == some (-1)
#guard arithmetic 4 3 (-2) == some (-2)
#guard arithmetic 4 (-9223372036854775808) (-1) == some (-9223372036854775808)
#guard arithmetic 4 1 0 == none
#guard execute [.length 0 0, .ret 0] [.str "λ"] == some (.int 2)
#guard execute [.concat 0 2, .ret 0] [.str "a", .str "b"] == some (.str "ab")
#guard execute [.logicalNot 1 0, .ret 1] [.bool false] == some (.bool true)

private def secondArg := execute [.ret 1]

#guard execute [.prepare 0, .invoke 0 2 true secondArg] [.int 0, .int 3, .int 4] == some (.int 4)
#guard execute [.prepare 1, .invoke 1 2 false secondArg, .ret 0]
  [.int 8, .int 0, .int 3, .int 4] == some (.int 8)
#guard execute [.prepare 0, .invoke 0 1 false secondArg, .ret 0] [.int 0, .int 3] == none
