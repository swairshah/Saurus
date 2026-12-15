-- Each server reads its own init.lua. Adjust this directory before use.
-- Only relaunch a foreground htop with no arguments inside this tree.
rex.set("resume.trust.monitor", {
    command = { "htop" },
    detect = true,
    dir = "~/code",
})

-- Keep the built-in Claude rule but omit the old model on restart.
rex.set("resume.trust.claude.flags.--model", "drop")

-- Discard the previous CODEX_HOME and use the new shell's value.
rex.set("resume.trust.codex.env.CODEX_HOME", false)

-- To disable one built-in rule entirely, use a whole-rule assignment.
-- rex.set("resume.trust.codex", false)
