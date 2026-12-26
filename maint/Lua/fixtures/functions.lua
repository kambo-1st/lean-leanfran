--[[leanfran:lean
@[noinline] def difference (x y : Int) : Int :=
  (x - y + 9223372036854775808) % 18446744073709551616 - 9223372036854775808
def zero (_x _y : Int) : Int := 0
def reverseDiff (x y : Int) := difference y x
def fits (_x _y : Int) : Bool := true
def wide (x : Int) := difference (x + 1) x
@[noinline] def invert (x : Bool) : Bool := !x
@[noinline] def append (x y : String) : String := x ++ y
def small (x y z : Int) : Bool := x ≥ 0 && y ≥ 0 && z ≥ 0 && x ≤ 100 && y ≤ 100 && z ≤ 100
def sum (x y z : Int) : Int := x + y + z
def same (x result : String) : Bool := x == result
]]

-- leanfran:model name=reverse requires=fits refines=reverseDiff
-- leanfran:model name=diff refines=difference
-- leanfran:model name=composed refines=zero
-- leanfran:model name=flip args=Bool result=Bool refines=invert
-- leanfran:model name=join args=String,String result=String refines=append
-- leanfran:model name=add requires=small refines=sum
-- leanfran:model name=identity args=String result=String ensures=equal:same
local function invert(x) return not x end
local function forward(x) return invert(x) end
local function diff(x,y) return x-y end
local function reverse(x,y) return diff(y,x) end
local function composed(x,y)
    local d = reverse(x,y)
    return diff(d, diff(y,x))
end
return {
    diff = diff,
    reverse = function(x, y) return diff(y, x) end,
    composed = composed,
    flip = forward,
    join = function(a,b) return a .. b end,
    add = function(a,b,c) return a+b+c end,
    identity = function(s) return s end
}
