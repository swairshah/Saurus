# Lua

Part of the [Saurus manual](../../README.md#manual).

Use **Open Configuration File** or `./dist/saurus config path`. The default is `~/.config/saurus/init.lua`. [examples/init.lua](../../examples/init.lua) defines two actions, a picker, a prompt, a split layout and a keyboard mode. Saurus only reads its own configuration unless you explicitly set `SAURUS_CONFIG`. Lua can execute commands under your user account. Only load trusted files.

```lua
rex.action {
    name = "work",
    title = "Open Work Tab",
    run = function()
        local window = assert(rex.session.new_window {
            window_label = "Work",
            layout = rex.layout.block { flavor = "com.superlogical.terminal.shell" },
            focus = true
        })
        return window.window_id
    end
}
rex.bind("ctrl+cmd+w", "work")
```

To open two shells in the same tab, use `rex.layout.horizontal(0.65, left, right)` for the layout. Create each side with `rex.layout.block` and specify its `flavor`, as in [the split example](../../examples/init.lua). Saurus checks the entire layout before it starts commands. If a pane is missing its flavor, the error identifies which side of the split to fix.

Check a trusted configuration with `./dist/saurus config check [PATH] --json`. It runs Lua in a separate local runtime, including top-level code and required modules. It reports key bindings, removals, actions, settings, resume rules and diagnostics. It does not reload the server or verify which actions a particular Mac client offers.

Press **⌃⇧⌘R** or choose **Reload** under **Settings → Developer → Configuration** with Developer Mode on to reload each connected server’s own `init.lua`. Errors and warnings include the host and source line. The Mac keeps the details in Settings until the next reload. Use `./dist/saurus config reload` to target one server. A Lua load failure keeps the previous runtime. Invalid individual settings or actions produce diagnostics, and valid declarations still apply. Use lowercase letters, digits and underscores for action names. Dotted names are reserved for clients and block types.

Shortcuts keep the arguments you passed to `rex.bind`, even if you reuse that Lua table later. Use `rex.bindings{key="cmd+x"}` to inspect a shortcut. Editing a returned row leaves the binding unchanged. To remove that specific binding, pass the row to `rex.unbind`. If you define an action twice in the same file and the second declaration is invalid, the first one still works.

List server actions with `./dist/saurus actions`. Use `./dist/saurus actions -C CLIENT` for the commands a connected app offers. The final column lists argument names. A trailing `?` marks an optional argument. Add `--json` to see the full schemas.

Use `rex.client.queue` inside a configured action to run desktop commands in order. This shortcut selects the first tab and briefly shows its pane header.

```lua
rex.action {
    name = "show_first_tab",
    title = "Show First Tab and Pane Header",
    run = function()
        rex.client.queue("client.tab.goto", { index = 1 })
        rex.client.queue("client.pane_header.reveal")
    end
}
rex.bind("ctrl+cmd+1", "show_first_tab")
```

A shortcut runs in the window that invoked it, even with **Remote Control** off. For a CLI invocation, enable **Remote Control** on the receiving desktop and use `saurus do -C Desk show_first_tab`, replacing `Desk` with its client label. If that desktop refuses a command, the CLI stops there.

When a [Lua action](https://www.superlogical.com/rex/docs/reference/lua) queues a tab switch followed by `pane.send_key`, Saurus delivers the key to that tab before advancing to the next one. A queued `pane.focus`, `pane.focus_next` or `pane.focus_previous` waits for the server's layout update before the next command runs. Manually switching tabs during either operation cancels pending input and the rest of the queue. A Lua error discards the queue before it runs.

If several clients share a session, relative pane actions use the server’s active tab. Each Mac window keeps its own visible tab. To send text to a specific pane regardless of focus, use a block handle.

Inside a shortcut, `local pane = assert(rex.block())` captures the focused pane. Use `pane:process()` to inspect its program or `pane:event{type="paste", text="hello"}` to paste text. The handle stays with that pane when focus changes. If the pane closes or moves to another session, the old handle returns an error. In a CLI script, select a pane with `-b` or look one up by label within the selected session.

Pass the handle itself to `rex.session.describe_block{block_id=pane}` to use the pane’s session. The helper fills in `session_id` on the argument table. An explicit ID takes precedence, so use a fresh table when changing sessions. In a script, attach to another session with `rex.session.attach{session_id=pane.session_id}` before controlling its panes. Raw `rex.call` requests need all required IDs.

To try a method that only newer servers support, use `pcall`. An unknown method such as `rex.session.new_spilt{}` raises a Lua error suggesting `new_split`. A known method that fails returns `nil` and an error message.

```sh
./dist/saurus do -e 'return rex.args' word=hello count=3
./dist/saurus do -s work -b tests -e 'return assert(rex.block()):process()'
./dist/saurus do -e 'return rex.args' --args '{"word":"007","count":3}'
./dist/saurus do -s work examples/jobs.lua --json
./dist/saurus do --all --for 30s -e 'rex.on("session_created", function(c,e) print(e.session.label) end)'
./dist/saurus do --all --for 30s -e 'rex.on("terminal.ports_changed", function(c,e) print(c.block_id, #e.ports) end)'
```

Pass a configured action name after `do`, or use `do file.lua -a NAME` to call an action declared in a script. For a declaration such as `args={word="string",flag="boolean?"}`, `word=123 flag=yes` passes a string and a boolean to `run(ctx,args)`. Explicit JSON preserves the supplied types. Use `--args @input.json` for a file or `--args -` for stdin. A script can also come from stdin via `do -`. Only one source can read stdin per invocation.

On Unix sockets and HTTPS connections, the CLI runs inline and file scripts in its own process. Configured actions run on the server. A script receives `rex.args` and any selected session, block or client IDs. It prints the return value before its timers and event handlers run. Use `--for` to limit the listener phase or `--fail-fast` to stop on a callback error. Press Control-C to stop a listener.

In a configured action, use `run(ctx, args)` to read the target pane from `ctx.block_id` and the arguments from `args`. To call the action above, use `local window_id, err = rex.invoke("work")`. The nested action gets its own context with `origin = "script"`. It returns its first result and `nil` on success, or `nil` and an error message if the action raises an error.

In a `saurus do` script, callbacks run one at a time. Events that arrive during `rex.exec` or `rex.sleep` wait their turn. If you use `rex.wait` inside a callback, registered handlers still receive the matching event and any events the wait skipped, in order. A script can queue up to 32,768 events or 16 MiB of event data. At either limit Saurus drops incoming events and reports how many it dropped.

A successful configuration reload cancels actions still running in the previous `init.lua`. If the replacement fails to load, those actions keep running. Separate `saurus do` listeners keep running in either case.

For listeners that also work in Rex, use a `do` script. Saurus additionally runs handlers registered in `init.lua`. If a handler waits for a subprocess, you can still run a shortcut while it waits. The next event handler waits for the current one to return.

A terminal event carries its session, block and creator on the event itself. For example, `e.block_id` identifies the pane and `e.payload.ports` lists its current TCP listeners. The server samples active jobs, so a listener that opens and closes between samples can be missed. `terminal.program_resume_changed` reports a reason and public program summaries. It omits launch commands, arguments and retained environment values.

Saurus also reports [terminal mouse events](https://www.superlogical.com/rex/docs/reference/events). Run this inside Saurus to watch selection sizes in the current session for 30 seconds.

```sh
./dist/saurus do -s "$SAURUS_BLOCK" --for 30s -e 'rex.on("terminal.selection_copied", function(ctx, e) print(ctx.block_id, e.bytes) end)'
```

A short selection includes `e.text`. When the encoded payload exceeds 48 KiB, use `e.id` with the terminal’s `blob_read` method. Clicking an OSC 8 hyperlink emits `terminal.url_clicked` with `e.url`. With a rebuilt Saurus app and server, these events also work in scrollback and with Option-drag rectangles. The Mac sends cell coordinates and a digest of the selection or clicked row. The server checks its own terminal and skips the event if the text or grid has changed. With Rex Server and older Saurus servers that support mouse events, the Mac reports links and linear selections on the live screen. It skips ranges that the public mouse events cannot express.

Control clients can send a `wheel` event through `block.event`. Its payload takes zero-based cell coordinates `x` and `y`, pixel deltas `delta_x` and `delta_y`, and optional `mods`. Mouse-aware programs receive a wheel report. Otherwise the vertical delta scrolls the server viewport, and subsequent mouse positions refer to that viewport.

Use `session_view_changed` to refresh the layout once after an edit, even when several panes changed owners. Closing a tab can leave the session empty. Check for an absent window ID on `active_window_changed` before looking up a pane.

In scripts, `print` goes to stdout and `rex.log` goes to stderr. Add `-v` to show debug messages. Use `rex.exec` for processes. The Lua runtime rejects `io.popen` and `os.execute`.

By default, `saurus run -- COMMAND` uses the login shell environment. Add `--interactive` before the separator to read interactive startup files or `--shell=none` to run the command directly.

A named action can pause for `rex.ui.input` or `rex.ui.pick`. Return submits input or toggles the highlighted item in a multi-select picker. Press ⌘Return to submit all checked rows, or Escape to cancel. Other windows showing the same prompt close it when the first answer arrives. Lua receives selected IDs in the original list order. With `allow_other=true` typed answers are tables with a `text` field.

[examples/hosts.lua](../../examples/hosts.lua) uses `rex.servers()` and `rex.server(label)` to browse sessions and tabs on connected hosts. Add it to your local configuration, reload and press ⌃⌘H. The Mac app routes calls from local configuration through connections it has already opened. A remote server cannot use this route to call a different host or This Mac. When a remote pane is focused, a local action's default session and block refer to that host.

## Loading Lua modules

To share a module between `init.lua` and `saurus do`, check `rex.args` when the module loads. It’s `nil` in the configuration and a table in a script, even when the script has no arguments.

In `init.lua` or a file passed to `saurus do`, `require("plugins.git_title")` looks for `plugins/git_title.lua`, then `plugins/git_title/init.lua` beside the entry file. This works even when the shell is in a different directory. For a symlink, the module directory is the folder containing the link.

Inline scripts (`saurus do -e`) and standard input (`saurus do -`) start with an empty `package.path`. To load a module from disk, set `package.path` explicitly in the script. The shell’s `LUA_PATH` does not change the lookup order.

## Three Lua plugins to try

Copy the [plugins folder](../../examples/plugins) beside the server’s `init.lua`. Add the `require` and optional `rex.bind` lines for the plugins you want from [examples/plugins.lua](../../examples/plugins.lua) to that file. Check the configuration and reload it. These actions use the built-in Lua API and work without rexd. Existing app shortcuts take priority.

| Shortcut | Action | What it does |
| --- | --- | --- |
| ⌃⌥G | [git_title](../../examples/plugins/git_title.lua) | Names the current tab after the focused pane’s Git checkout and branch. A detached checkout shows the short commit ID. Run again after switching branches. |
| ⌃⌥S | [scratch_shell](../../examples/plugins/scratch_shell.lua) | Opens a floating shell in the current directory. Run again to hide it or return to it. The shell and its history stay alive. Reserve the label `Scratch shell` for this pane. |
| ⌃⌥I | [agent_inbox](../../examples/plugins/agent_inbox.lua) | Lists terminals reporting a blocked or error state in the current session. Pick an agent to open its tab and focus its split, even if the agent moved while the list was open. |

For a disposable test with no changes to your configuration, run `python3 scripts/check_lua_plugins.py` after building the Mac app with Rex installed. After `swift test`, add `--mac` to exercise the picker across local and remote tabs in hidden windows.
