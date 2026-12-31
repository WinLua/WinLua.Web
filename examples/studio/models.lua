local M = {}
function M.new(selector, generation)
    return {selector=selector, submit_pinned=function(_, pin, messages, limit)
        return generation:submit_messages(pin, messages, limit)
    end}
end

-- Build a per-request OpenAI engine. Formatting and parsing remain supplied
-- by the application profile for the selected model.
function M.openai(selector, generation, profiles, options)
    local base = {}
    for k,v in pairs(options) do base[k]=v end
    base.models = selector.aliases
    base.model = selector.default
    base.select_model = function(alias)
        if not selector:valid(alias) then return nil end
        local pin = selector:resolve(alias)
        local profile = profiles[alias] or {}
        local engine = {}
        for k,v in pairs(options) do engine[k]=v end
        for k,v in pairs(profile) do engine[k]=v end
        engine.model, engine.trace = alias, pin
        engine.submit = function(prompt, limit)
            -- The chat adapter takes messages. Keep the formatted-prompt
            -- interface for existing profiles via an explicit request adapter.
            return generation:submit_messages(pin, {{role="user",content=prompt}}, limit)
        end
        engine.submit_messages = function(messages, limit)
            return generation:submit_messages(pin, messages, limit)
        end
        return engine
    end
    return base
end
return M
