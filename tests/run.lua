for _,suite in ipairs({"router","readme","views","sqlite","auth","store","openai","remote"}) do
    dofile("tests/"..suite..".lua")
end
