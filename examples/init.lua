-- Optional. Save as ~/.config/saurus/init.lua and reload the configuration.
-- This script affects only the connected Saurus workspace.
rex.action{
    name = "work_pair",
    title = "New Editor and Shell Tab",
    category = "Workspace",
    run = function(ctx)
        local name = rex.ui.input{ title = "New tab", value = "work", confirm = "Create" }
        if not name then return end
        local function shell(label)
            return rex.layout.block{ flavor = "com.superlogical.terminal.shell", label = label }
        end
        local created, err = rex.session.new_window{
            window_label = name,
            layout = rex.layout.horizontal(0.65, shell("Editor"), shell("Shell")),
            focus = true
        }
        assert(created, err)
        return created.window_id
    end
}
rex.bind("ctrl+cmd+e", "work_pair")
rex.bind("ctrl+space>r", "client.mode.enter", {name="resize"})
rex.mode("resize", {exclusive=true})
for _,dir in ipairs({"up","down","left","right"}) do
    rex.bind("resize/"..dir,"pane.resize",{direction=dir,amount=3})
end
rex.bind("resize/enter", "client.mode.exit")

rex.action{
    name = "choose_pane",
    title = "Focus a Pane by Name",
    run = function(ctx)
        local items = {}
        for _,b in ipairs(assert(rex.session.list_blocks{}).blocks) do
            if b.placement == "placed" then
                local label = b.label ~= "" and b.label or b.program
                table.insert(items, {id=b.block_id, title=label, subtitle=b.cwd})
            end
        end
        local key = rex.ui.pick{title="Focus pane", items=items}
        if key then assert(rex.session.focus_block{block_id=key}) end
    end
}
rex.bind("ctrl+cmd+p","choose_pane")
