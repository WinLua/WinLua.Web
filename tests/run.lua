for _,suite in ipairs({"json","router","readme","views","sqlite","auth","store","openai","remote","fragments",
    "http1_headers","studio_http_limits","studio_generation_limits",
    "studio_registry","studio_jobs","studio_routing","studio_auth","studio_trace",
    "metrics","logging","websocket"}) do
    dofile("tests/"..suite..".lua")
end
