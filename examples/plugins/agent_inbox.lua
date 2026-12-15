-- Show one row per terminal that needs attention in the current session.
-- Optional shortcut in init.lua: rex.bind("ctrl+alt+i", "agent_inbox")
local function attention(block)
    local handle = rex.block(block.block_id)
    if not handle then return end  -- It may have closed during the scan.
    local status = handle:program_status{}
    local blocked
    for _, record in ipairs(status and status.records or {}) do
        if record.state == "error" then return record end
        if record.state == "blocked" then blocked = record end
    end
    return blocked
end

rex.action{
    name = "agent_inbox",
    title = "Jump to an Agent That Needs Attention",
    category = "Examples",
    run = function()
        local items = {}
        local blocks = assert(rex.session.list_blocks{}).blocks
        for _, block in ipairs(blocks or {}) do
            if block.placement == "placed" and block.creator_name == "com.superlogical.terminal" then
                local report = attention(block)
                if report then
                    items[#items + 1] = {
                        id = block.block_id, icon = "terminal",
                        title = report.title or report.app or block.label,
                        detail = report.state, subtitle = report.msg or block.label,
                    }
                end
            end
        end
        if #items == 0 then return {count = 0} end
        local chosen = rex.ui.pick{title = "Agents needing attention", items = items}
        if chosen then assert(rex.session.focus_block{block_id = chosen}) end
        return {count = #items, selected = chosen}
    end,
}
