# rexd, service panes and block plugins

Part of the [Saurus manual](../../README.md#manual).

## rexd and rex-stack

The local Mac server can load [rex-stack](https://github.com/swairshah/rex-stack) through [rexd](https://github.com/swairshah/rexd). Use the updated server and CLI together. A running older server keeps its original code when you rebuild the app. Save work before stopping a live server, since stopping it ends its processes.

With rexd 0.4.0, Go, Xcode command line tools, Node.js 24 or newer and npm on PATH, run these commands from the checkout. Setup edits the Saurus Lua configuration. Installation builds and runs plugin code from the specified repository.

```sh
./dist/saurus rexd setup
./dist/saurus rexd install swairshah/rex-stack
./dist/saurus rexd background on
```

**Background plugins** are available in source builds after 0.4.0. On a Mac that uses Saurus Server, open **Settings → Integrations → Background Plugins** and enable **Run rexd with Saurus Server**. The last command above does the same thing. Saurus starts the installed Lua event scripts, including rex-stack’s automatic checkpoints and resume. You can close the terminal. The local server remembers this choice and restarts rexd if it exits.

Use `./dist/saurus rexd background status` for the managed process and `./dist/saurus rexd status` for individual scripts. Use `./dist/saurus rexd background off` to stop the managed process and disable automatic startup. If a separate `saurus rexd daemon` is already running, stop it in its original terminal before enabling management. Saurus leaves that process alone. With Homebrew 0.4.0, keep `saurus rexd daemon` running in a terminal for automatic checkpoints and resume.

**Using the plugin.** Open a new Saurus pane to get the plugin environment. Press Control-Option-Shift-E to toggle Files or Control-Option-Shift-M for Monitor. For two-key shortcuts, run the following command once.

```sh
./dist/saurus rexd set tornikegomareli.rex-stack leader=cmd+p
```

Press and release ⌘P, then press **E** for Files, **M** for Monitor, **O** for GitHub, **A** for Claude Review, **C** for Checkpoints or **I** for Snapshot. This takes over the standalone ⌘P shortcut. The command palette lists all seven actions under **rex-stack**, including TUI Setup.

Use the Mac app for these two-step shortcuts. The desktop remembers the ⌘P prefix. Both CLIs treat `send-key cmd+p e` as independent keystrokes, so the program in the pane receives an `e`.

**Use the remote host’s installation.** By default the Mac loads its local Lua actions. If your servers use different plugin paths, install rex-stack on each one. In a remote tab, open **Settings → Shortcuts → Lua Shortcuts → Choose Actions…** and select the actions to run on that host. For example, select **Claude Code: Start With Rex Review** and press ⌘P then A. The server launches its own helper beside your active pane. Switch to a local tab and the same keys run the local plugin.

Only actions with a matching name and a shortcut on the Mac are offered. You can keep different keys on the server. Saurus sends the arguments configured for your Mac shortcut to the chosen host. **Select All Matching Actions** applies to the current list. New actions require a new selection. The choice stays on this Mac and is tied to the host’s addresses. If a selected action disappears, the Mac reports it as unavailable. Remote Control can stay off.

**Files and Monitor through Lua.** If you prefer to route these two shortcuts in `init.lua`, copy [remote_stack.lua](../../examples/plugins/remote_stack.lua) into `plugins/` beside your local `init.lua`. Add this line after rexd loads the plugin and reload the local configuration.

```lua
require("plugins.remote_stack")
```

This optional example assigns ⌘P then E and ⌘P then M to the current host’s Files and Monitor actions. Local tabs continue to use the local plugin. Remote tabs pass the selected session and pane IDs to that host, which runs its own installed helper. A missing remote action reports an error. The other rex-stack shortcuts keep their existing bindings.

**Checkpoints on remote hosts.** Select a remote tab where rex-stack is installed, open the command palette and choose **Checkpoints: Browse…** with the remote host’s name. Pick a checkpoint, then choose **Review this turn** or **Compare with now**. Press Q to close the diff. Remote Control can stay off for these pickers.

To give that host a separate shortcut, highlight its action in the palette, press ⌘Return and select **Record sequence**. Press and release ⌘P, press C, then click **Save**. You can assign the same sequence on another server. Switching back to a local tab restores the local binding.

If an older server is still hosting your sessions and only sets `SAURUS_BLOCK`, run `scripts/rexstack-legacy.sh --install` after setup and installation. This wraps only the private rex-stack executable so it uses Saurus’s CLI and pane ID. Run `scripts/rexstack-legacy.sh --remove` after switching to the updated server or before updating the plugin. This preserves running shells but cannot add newer server APIs to an older process.

The wrapper defaults to the current local Saurus socket and skips login service installation. It keeps plugins, logs, daemon state and a private `rex` link under `$SAURUS_HOME/rexd` (by default `~/.local/state/saurus/rexd`). Ordinary shells keep their PATH. With this integration enabled, new panes receive Rex block and session identifiers. On macOS they may use a shorter TMPDIR alias pointing to the same directory so the TUI can open its Unix socket. After moving the app, rerun setup to refresh the link.

The fork declares the plugin ID `tornikegomareli.rex-stack`. Use that ID for `./dist/saurus rexd logs tornikegomareli.rex-stack` or `./dist/saurus rexd remove tornikegomareli.rex-stack`. To disconnect the manager as well, run `./dist/saurus rexd teardown`. This disables managed startup. Stop any separate foreground daemon yourself. Claude Code hook and MCP setup are separate operations that can affect other projects.

To repeat the integration test, run `python3 scripts/check_rexd.py /path/to/rex-stack` with a trusted checkout. It builds the plugin in a temporary profile and leaves the normal installation alone. After building the Mac tests with `swift test`, set `SAURUS_TEST_REXD_DESKTOP=1` to test both shortcut layouts and the command palette. Add `SAURUS_TEST_REXD_LEGACY=1` to test the compatibility wrapper. See the [test coverage and limits](../PARITY.md).

With Pi 1.9.1 and Node available, run `python3 scripts/check_live_pi.py` to exercise the interactive agent against both servers using an isolated profile and a loopback model. Add `--live-pi` to the rex-stack integration test to check background recovery and a real Lua checkpoint. With Claude Code installed, add `--claude-mcp` to register rex-tui in a temporary home, read its pane over MCP and activate its button. This runs the local Claude CLI without a model request. Run `python3 scripts/check_rexd_background.py --desktop` after `swift test` to verify server restart, manual daemon ownership and the Mac settings controller.

To test Claude Review, run `python3 scripts/check_claude_review.py /path/to/rex-stack` with a trusted checkout and Claude Code installed. A loopback model proposes two files in a temporary project. The test accepts the first edit, restarts the server and rejects the second. Add `--legacy` to exercise the older launcher. After running `swift test`, add `--desktop` to start the first review with ⌘P then A on a second server. The Mac test checks that the diff opens in a floating pane and that focus returns to Claude after accepting.

To check how rexd itself handles Saurus, run `python3 scripts/check_rexd_upstream.py /path/to/rexd` with a trusted checkout of [rexd 0.4.0](https://github.com/swairshah/rexd/tree/f5a20cd1f5d13d2f58f9948008e8f300c73ce5ad). This runs 19 of its integration tests against `dist/saurus` in temporary profiles. It skips tests that manage macOS login services.

## Built-in service panes

Lua can put a file transfer, audio device or tunnel in a tab or split. This action body opens a speaker pane in the selected session.

```lua
local tab = assert(rex.session.new_window {
    layout = rex.layout.block { flavor = "com.superlogical.audio.speaker", label = "Speaker" },
    focus = true
})
return tab.block_ids[1]
```

On the Mac, choose **status** and click **Run** to check the device. Opening the pane alone sends no audio. The other built-in flavors are `com.superlogical.audio.microphone`, `com.superlogical.fs.fs`, `com.superlogical.tunnel.listen` and `com.superlogical.tunnel.dial`. Tunnel panes expose **info**. File transfers use a separate data connection for the file contents.

When session restoration is enabled, Saurus Server restores audio panes, dial endpoints, Unix socket listeners and loopback listeners. File transfer panes disappear on restart. Public listeners and SSH agent routes require a new request. A listener that cannot bind its address is skipped. Restored panes keep their IDs and await a new owner.

## Executable block plugins

The [counter example](../../examples/counter.go) implements a standalone block with `value`, `add` and `stats` methods. Try it without touching your running server or config by running `python3 scripts/check_plugins.py` after a build. The check creates disposable servers and also runs against the installed Rex helper when available.

Build the example with `(cd server && go build -o ../.build/counter ../examples/counter.go)`. To use it in the Mac app, put the absolute path to the new executable in your Saurus Lua config and reload it.

```lua
rex.plugin {
  name = "counter",
  program = "/absolute/path/to/Saurus/.build/counter"
}
```

Choose **Pane → Open Block…** in an existing session, pick **Counter**, and enter `{"begin":35}`. Choose **add**, enter `{"amount":7}`, and click **Run**. The result should contain 42. The pane shares the usual tab, split, float, rename and close controls. You can also call `saurus block call value -b BLOCK_ID` or `assert(rex.block(id)):add({amount=7})` in Lua.

Only load trusted executables. They run with your account's permissions and inherit the server environment. The server accepts repeated `--block-dir DIR` options to launch regular executables directly inside those directories, and `--block-plugin-reload` to watch for executable changes. Configured plugins also support `args`, `env`, `settings` and `disabled`. Relative paths starting with `./` resolve from the configuration folder. Saurus passes settings as JSON in `REX_BLOCKSERVER_SETTINGS`. Local `saurus api call saurus.plugins` shows names and state. Restart one with `saurus api call server.plugin_restart '{"name":"counter"}'`.

The [protocol notes](../PLUGINS.md) cover lifecycle messages, recovery, and compatibility limits.
