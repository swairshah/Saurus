# Coding agents and restoring programs

Part of the [Saurus manual](../../README.md#manual).

## Coding agents

Open **Settings → Integrations → Coding Agents** to preview the files Saurus will change. Choose **Install…** for a new integration or **Update…** to refresh an older Saurus guide. In source builds after 0.4.0, the guide explains how to locate a pane, use another host, and run a Lua action. Try asking an agent to list your actions and open a worker split beside its own pane.

- **[Claude Code](https://code.claude.com/docs/en/hooks) and [Codex](https://developers.openai.com/codex/hooks/)** get the pane, tab and session IDs from the local server at startup. The hooks ignore prompt text and report the conversation ID to the local server for [session restore](#restoring-foreground-programs). Review pending hooks with `/hooks` in Codex. A sandbox can still block terminal commands. Review [Codex socket permissions](https://developers.openai.com/codex/config-reference/) before granting access. Access to the Saurus socket allows control of other sessions on that server.
- **[Pi](https://docs.pi.dev/latest/skills) and [OpenCode](https://opencode.ai/docs/skills/)** can load the shared guide. In Pi, use `/skill:saurus`. In OpenCode, ask it to load the Saurus skill.
- **[Antigravity CLI](https://antigravity.google/docs/hooks/?tab=cli)** gets a startup reminder to check the current pane with `saurus whoami --json`. This keeps an old pane ID out of conversations that resume elsewhere. The hook lives in `~/.gemini/config/hooks.json` for your account or `.agents/hooks.json` for a project.

Claude Code has a separate guide. Codex, Pi, OpenCode and Antigravity CLI share `~/.agents/skills/saurus`. Removing it affects all four. Run setup on the machine where the agent runs.

```sh
saurus skill status
saurus skill show
saurus skill setup --agent claude --agent codex --dry-run
saurus skill setup --agent agy --project --dry-run
```

Omit `--dry-run` to apply changes. Add `--session-naming` to let agents name unnamed sessions. Use `saurus skill remove --agent codex` to remove managed entries. Project setup targets the repository root, skips Codex hooks and uses Claude’s local settings. Setup preserves edited guides unless you pass `--force`. Applying changes reformats hook JSON files.

## Restoring foreground programs

Quitting the Mac app leaves jobs running on the server. **Stopping a server ends its PTYs.** Save work before restarting to upgrade a server. With restore enabled, startup reconstructs the saved layout and opens new shells. A matching program may restart in its previous directory. Only the program itself can restore its in-memory work.

### Agent conversations

In source builds after 0.4.0, **Settings → Server → Session Restore** lists programs reporting on this Mac. Choose **Show Pane** to visit a conversation. The list updates as you work and when Lua rules change. **Restart Saurus Server…** checks again before you confirm. The local `saurus server status --json` command includes the same information in `program_restore`.

- **Claude Code** — Open **Settings → Integrations** and install the Claude Code skill and hooks. In a new terminal, start Claude and send a message. The SessionStart hook tracks the active conversation, including changes after `/clear` or `/resume`. If Claude runs on another Saurus server, run `saurus skill setup --agent claude --dry-run` on that host to review the files, then omit `--dry-run` to install.
- **Codex** — Recent builds can report a saved conversation directly. The Saurus SessionStart hook also supports agents that need it. Review any pending hooks in Codex with `/hooks`.
- **Pi** — Start `pi` in a project directory and complete a turn. Saurus recognizes the managed Node launcher outside the project and its standard `pi --session UUID` report. Ephemeral sessions and custom launch options that change the report may leave you at a shell after restart.

**Claude Review after a server restart.** If you start Claude with **⌘P then A** from Saurus’s rexd installation, the Claude Code SessionStart hook can restore the conversation and reconnect the floating review window. Install the hook on the machine running Claude. Keep rex-stack’s default `--review-all` setting and check **Settings → Server → Session Restore** before restarting. Recovery needs the installed launcher, the native Claude executable and a Lua rule that allows the review settings. It does not replay an unanswered permission prompt.

The native agent path works without rexd. Keep the agent running if you want it to return. A deliberate exit clears its resume record. A resumed conversation uses the agent’s own saved history. Unsaved input and in-flight operations can be lost. The server checks the local hook’s process ancestry and the pane’s foreground program before accepting an ID. Native reports take precedence.

To check this locally, run `python3 scripts/check_agent_resume.py` with Claude Code, Codex, Pi and Node installed. Use `--agent claude`, `--agent codex` or `--agent pi` for a single agent. Add `--compare` to repeat against installed Rex. The test uses temporary profiles, a loopback model, a Lua listener and two server restarts per agent. It checks that a follow-up includes the earlier exchange and that an intentional exit leaves a working shell.

### Lua resume rules

By default, Saurus recognizes authenticated [program resume reports](https://www.superlogical.com/rex/docs/build/program-resume) for Claude, Codex, Copilot, Crush, Gemini, OpenCode, Pi and Vibe. A rule can instead opt into inspecting the foreground command with `detect = true`. The [Lua example](../../examples/resume.lua) limits automatic detection to an argument-free `htop` under `~/code`, changes how Claude’s model flag is handled and removes Codex’s environment override. Check the example before copying the relevant rules to the server’s configuration.

```sh
./dist/saurus config check examples/resume.lua
./dist/saurus config check --json
./dist/saurus block call program_resume_records -b BLOCK_ID
```

The first command checks the example. The second prints the effective rules for your configured Lua file, including omitted rules and diagnostics. The last inspects a running terminal. Replace `BLOCK_ID` with its ID from `./dist/saurus block ls`.

Use `rex.set("resume.trust.codex", false)` to remove one default or `rex.set("resume.defaults", false)` to turn off all built-ins. Explicit whole rules remain active. Configure only programs, commands and directories you trust. **Kept arguments and environment values are stored in plaintext** in the server’s private `state.json` and visible in the block’s resume record. Avoid secrets. The server rechecks the rule, executable and directory before starting a program. Removing the rule or a required file falls back to a shell. Running as root or with `--restore=false` disables program resume.
