local cq = require("cqueues")
local M = {}
-- Exercise the same poll/close API without a model. The turn number tests
-- context selection without relying on the quality of generated prose.
function M.fake()
    return {submit_messages=function(_,messages)
        local text=("Turn %d · %s"):format((#messages+1)//2,messages[#messages].content)
        local offset, next_at, closed = 1, cq.monotime(), false
        return {
            poll=function()
                if closed then return nil,true end
                if cq.monotime()<next_at then return nil,false end
                local part=text:sub(offset,offset+2)
                offset,next_at=offset+3,cq.monotime()+0.012
                return part,offset>#text
            end,
            close=function() closed=true end
        }
    end}
end
function M.gguf(slots)
    local inference=require("torch").inference
    local model=inference.open_gguf(assert(os.getenv("WEB_GGUF"),"Set WEB_GGUF"))
    local worker=model:batch(slots,2,false,false)
    return {model=model,subscribe=require("web.generation_wait").configure(inference.supports_wakeup),
        submit_messages=function(_,messages,limit)
        return worker:submit_messages(messages,limit)
    end}
end
return M
