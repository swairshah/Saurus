-- Load after rexd on This Mac. Install rex-stack on each target server.
-- Each host uses its own helper binary and paths for Files and Monitor.
local function bind(letter, part, title)
    local name = "rexstack_" .. part
    local action = "host_stack_" .. part
    rex.action{
        name = action,
        title = title .. " on Current Host",
        category = "rex-stack",
        run = function(ctx)
            assert(ctx.session_id and ctx.block_id, "Select a terminal first")
            if not ctx.server then
                local result, err = rex.invoke(name)
                if err then error(err) end
                return result
            end

            -- Send the pane IDs captured by the shortcut. Another viewer
            -- may have changed focus by the time the request arrives.
            local reply, err = rex.server(ctx.server).call("client.action", {
                action = name,
                session_id = ctx.session_id,
                block_id = ctx.block_id,
                origin = ctx.origin,
            })
            if err then error(ctx.server .. ": " .. err) end
            return reply.result
        end,
    }
    rex.bind("cmd+p>" .. letter, action)
end

bind("e", "files", "Toggle Files")
bind("m", "monitor", "Toggle Monitor")
