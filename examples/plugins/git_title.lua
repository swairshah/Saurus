-- Name this tab after the Git checkout of the pane that invoked the action.
-- Optional shortcut in init.lua: rex.bind("ctrl+alt+g", "git_title")
local function git(block, ...)
    local result, err = rex.exec.session({"git", ...}, {
        block = block, shell = "none", timeout = 3, max_bytes = 4096,
    })
    if not result then return nil, err end
    if not result.ok or result.truncated then return nil, result.output end
    return (result.output:gsub("[\r\n]+$", ""))
end

rex.action{
    name = "git_title",
    title = "Name Tab After Git Branch",
    category = "Examples",
    run = function(ctx)
        local id = assert(ctx.block_id, "Select a terminal first")
        local tab = assert(rex.session.describe_block{block_id = id}).block.window_id
        assert(tab, "This pane is not in a tab")

        local root = git(id, "rev-parse", "--show-toplevel")
        assert(root, "Open a Git working tree first")
        local branch = git(id, "branch", "--show-current")
        if not branch or branch == "" then
            branch = assert(git(id, "rev-parse", "--short", "HEAD"), "No current revision")
        end

        local project = root:match("[^/]+$") or root
        local title = (project .. " · " .. branch):gsub("%c", " ")
        assert(rex.session.set_window_label{window_id = tab, label = title})
        return title
    end,
}
