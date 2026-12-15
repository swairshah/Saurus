-- Copy the plugins/ folder next to init.lua, then add any of these pairs
-- to init.lua. Each action can also run from the command palette.
require("plugins.git_title")
rex.bind("ctrl+alt+g", "git_title")

require("plugins.scratch_shell")
rex.bind("ctrl+alt+s", "scratch_shell")

require("plugins.agent_inbox")
rex.bind("ctrl+alt+i", "agent_inbox")
