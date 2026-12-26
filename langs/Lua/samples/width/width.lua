--[[leanfran:lean
def widthSpec (remaining size : Int) : Int := min remaining size
def positive (n k : Int) : Bool := n > 0 && k > 0
def bounded (n k w : Int) : Bool := w > 0 && w ≤ n && w ≤ k
]]

-- leanfran:model refines=widthSpec requires=positive ensures=bounds:bounded
return function(remaining, size)
    if remaining < size then
        return remaining
    end
    return size
end
