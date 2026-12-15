-- Add this action to init.lua on the Mac that opens the other hosts.
-- Declare hosts in the app or with rex.host{label="Lab", endpoint="ssh://lab"}.
-- Only the user-selected host receives the read-only session.list request.
rex.action{
    name = "browse_host_sessions",
    title = "Browse Remote Sessions",
    category = "Hosts",
    run = function()
        local hosts = rex.servers()
        if #hosts == 0 then
            rex.ui.input{title="Connect another host first", confirm="OK"}
            return
        end
        local name = hosts[1]
        if #hosts > 1 then
            name = rex.ui.pick{title="Select a host", items=hosts}
            if not name then return end
        end
        local server = rex.server(name)
        local reply = assert(server.call("session.list", {}))
        local choices = {}
        for _, session in ipairs(reply.sessions or {}) do
            table.insert(choices, {
                id = session.session_id,
                title = session.label or session.session_id,
                subtitle = name,
                icon = "terminal",
            })
        end
        local id = rex.ui.pick{title="Sessions on " .. name, items=choices}
        if not id then return end
        local view = assert(server.session.view{session_id=id})
        local tabs = {}
        for _, tab in ipairs(view.windows or {}) do
            table.insert(tabs, {
                id = tab.window_id,
                title = tab.label or tab.window_id,
                detail = tab.window_id == view.active_window_id and "Active" or nil,
            })
        end
        return rex.ui.pick{title="Tabs on " .. name, items=tabs}
    end
}
rex.bind("ctrl+cmd+h", "browse_host_sessions")
