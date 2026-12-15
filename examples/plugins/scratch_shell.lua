-- Reserve the label "Scratch shell" for one floating shell per tab.
-- Optional shortcut in init.lua: rex.bind("ctrl+alt+s", "scratch_shell")
local label = "Scratch shell"

rex.action{
    name = "scratch_shell",
    title = "Toggle Scratch Shell",
    category = "Examples",
    run = function(ctx)
        local id = assert(ctx.block_id, "Select a terminal first")
        local source = assert(rex.session.describe_block{block_id = id}).block
        local view = assert(rex.session.view{})
        for _, tab in ipairs(view.windows) do
            if tab.window_id == source.window_id then
                for _, layer in ipairs(tab.layers) do
                    local shell = layer.blocks and layer.blocks[1]
                    if layer.kind == "floating" and shell and #layer.blocks == 1
                        and shell.label == label and shell.creator_name == "com.superlogical.terminal" then
                        -- Minimize instead of closing so jobs and scrollback survive.
                        local hide = layer.state ~= "minimized" and tab.focused_block_id == shell.block_id
                        assert(rex.session.set_layer_state{
                            layer_id = layer.layer_id,
                            state = hide and "minimized" or "normal",
                            focus = not hide,
                        })
                        return {block_id = shell.block_id, visible = not hide}
                    end
                end
                local process = assert(rex.block(id)):process{}
                local owner = process and (process.foreground or process.child)
                local created = assert(rex.session.new_layer{
                    window_id = tab.window_id, focus = true,
                    bounds = {0.12, 0.16, 0.76, 0.66},
                    layout = rex.layout.block{
                        flavor = "com.superlogical.terminal.shell", label = label,
                        options = {cwd = owner and owner.cwd},
                    },
                })
                return {block_id = created.block_ids[1], visible = true}
            end
        end
        error("The source tab closed")
    end,
}
