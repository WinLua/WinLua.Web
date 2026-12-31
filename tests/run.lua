for _,suite in ipairs({"router","readme","views","sqlite","auth","store","openai","remote","fragments",
    "studio_registry","studio_jobs","studio_routing","studio_auth","metrics","logging","websocket"}) do
    dofile("tests/"..suite..".lua")
end
