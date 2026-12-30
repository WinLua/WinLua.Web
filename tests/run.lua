for _,suite in ipairs({"router","readme","views","sqlite","auth","store"}) do
    dofile("tests/"..suite..".lua")
end
