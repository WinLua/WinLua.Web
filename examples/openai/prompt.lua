local function chatml(messages)
    local parts = {}
    for _, message in ipairs(messages) do
        local role, content = message.role, message.content
        assert(role == "system" or role == "user" or role == "assistant", "Unsupported message role")
        assert(not content:find("%z") and not content:find("<|", 1, true), "Invalid ChatML message content")
        parts[#parts+1] = "<|im_start|>" .. role .. "\n" .. content .. "<|im_end|>\n"
    end
    parts[#parts+1] = "<|im_start|>assistant\n"
    return table.concat(parts)
end

return {chatml = {format = chatml}, qwen = require("examples.openai.qwen")}
