# Shortcuts and key sequences

Part of the [Saurus manual](../../README.md#manual).

The palette, shortcut editor and Settings search share action names and search terms. Try `quake` for Quick Terminal, `two finger` for the sidebar gesture or `wide gamut` for Display P3. A shortcut query such as `cmd+n` checks current assignments. The CLI exposes the action list and argument help through `saurus -C CLIENT_ID actions --json`.

Open the command palette with **⇧⌘P**, select an action, then click **Change Shortcut…** or press **⌘Return**. Press **Escape** to return to the same search. In **Settings → Shortcuts**, press **⇧⌘F** to focus the filter.

The recorder lists the active keys for that action and where each came from. Choose a key to replace it or click its minus button to remove it. **Reset** restores one key. **Restore Default** clears the app’s edits for the whole action. For example, you can move rex-stack Files from ⌘P then E to ⌃⌘L and leave ⌘P then M assigned to Monitor. Changes stay local to Saurus. If an original action or binding disappears after a reload, look under **Unavailable Shortcuts**.

For a multi-key shortcut, select **Record sequence**, press the keys in order, then click **Save**. For example, press and release ⌘P, then press C. **Clear** lets you start over. Global shortcuts use a single key combination.

Use **Settings → Shortcuts** to record a key or look up its current action. Search for `cmd+d`, `Command+D` or `⌘D`. The filter includes alternative bindings and sequences that start with the key. Toolbar hints follow the active assignment. To change ⇧⌘G, edit **Find Previous** for the search field or **Go to Directory** for the terminal. Changing one leaves the other available.

To give a key back to the focused terminal, use `rex.unbind("cmd+t", "client.tab.new")`. If you also recorded a shortcut for that action, use **Restore Default** in the recorder to remove the override.

Search for **Clear Terminal** or **Reset Terminal** in the palette or **Settings → Shortcuts**. Clear moves the current line to the top and removes scrollback. It leaves full-screen programs on the alternate screen alone. Reset erases the display and scrollback and restores terminal modes. Both commands act on the selected pane, including on a remote host that advertises them. To assign a shortcut in Lua, try `rex.bind("ctrl+k>l", "com.superlogical.terminal.clear")`.

To bind an action on another server, select a tab on that server before opening Shortcuts. The binding applies only when that server is selected and the action is available. **Copy Shortcuts as Lua** includes a comment for each host-specific assignment. Record these again on the destination Mac. For **Toggle Visibility** and **Toggle Quick Terminal**, use the recorder to make the shortcut work while another app is active.

Shortcuts set in the app take priority over your Lua configuration, which takes priority over the defaults. Keys follow the active keyboard layout. Brackets select a physical position. For example, `ctrl+[KeyK]` uses the K position on a US keyboard. A later binding decides whether the first key starts a sequence or immediately performs an action.

```lua
rex.bind("ctrl+[KeyK]>n", "client.tab.next")
rex.bind("ctrl+[KeyK]>p", "client.tab.previous")
rex.bind("ctrl+[KeyK]>h", "client.key_hints.show")
rex.bind("ctrl+[KeyK]>r", "client.mode.enter", {name="resize"})
rex.mode("resize", {exclusive=true})
rex.bind("resize/right", "pane.resize", {direction="right", amount=3})
rex.bind("resize/left", "pane.resize", {direction="left", amount=3})
```

Press Control-K, then H to see the choices. The panel waits while you read or scroll. Press N for the next tab or R to resize with the arrow keys. You can turn off automatic hints under **Settings → Terminal → Keyboard** and still request them with H. To add the same help key to a ⌘P sequence, use `rex.bind("cmd+p>h", "client.key_hints.show")` if H is free.

Escape cancels a sequence or exits the current mode. Clicking outside the hints or changing panes or windows also cancels a pending sequence. A mode can bind Escape explicitly. Use `once=true` in the enter action to leave after one shortcut. Nonexclusive modes check the next mode down before using the normal shortcuts. To block one key inside a mode, use `rex.unbind("resize/left")`.

To use **J** and **K** to move the highlight in a list, add these bindings to your local Lua config. Each mode is active only while its list is open. You can still type both letters in the terminal, rename fields and other prompts.

```lua
for _, mode in ipairs({"switcher", "palette", "activity"}) do
  rex.bind(mode .. "/j", "client.list.next")
  rex.bind(mode .. "/k", "client.list.previous")
end
```

Open the session switcher with ⌘K, the command palette with ⇧⌘P, or Activity with ⌘. when using horizontal tabs. Return opens the highlighted row. In the command palette and session switcher, Escape clears a search first, then returns to the previous list or closes the picker. Escape also cancels a pending key sequence. To keep J and K available for filtering, use `/ctrl+j` and `/ctrl+k` in the bindings. Clicking outside these lists or Insert Path dismisses the list and sends the click to the item underneath.

A function binding receives `ctx, ev`. Read the current pane, session and client from `ctx.block_id`, `ctx.session_id` and `ctx.client_id`. The corresponding `rex` globals are unset during a key callback. The event includes `keybinding`, `physical_keybinding`, `payload` and, for sequences, `prefix`. The newest matching function runs first. Return true to consume the event. If all callbacks return false or nil, the terminal receives the key, even when it would normally be a Mac app shortcut. For a sequence, only the last key goes through. Holding it preserves the prefix on repeats.

**Settings → Terminal → Keyboard → Option key** also applies when a Lua callback passes a key through or a binding uses `client.key.forward`. On a US keyboard, **Left Option sends Alt** lets you use left ⌥B to move back a word in many shells and right ⌥B to type `∫`. Both match `alt+b` in Lua. Check `ev.text` for the character and `ev.payload.consumed_mods` to see which modifiers produced it.

With **Saurus Server** selected for **This Mac**, function bindings run in your local configuration even when the selected pane is remote. Use `ctx.server` to identify the remote host and `rex.session` to query that session. A tab switch during a callback leaves the input with the original pane. This binding uses Control-B for the sidebar on a remote host and passes it to the shell locally.

```lua
rex.bind("ctrl+b", function(ctx, ev)
  if not ctx.server then return false end
  if ev.action == "press" then
    assert(rex.client.perform{action="client.sidebar.toggle"})
  end
  return true
end)
```

With **Rex Server** selected for **This Mac**, Rex advertises function bindings as `client.key.forward`. The server that owns the pane checks its own Lua functions before sending the key to the terminal. To keep an action on this Mac with either server, give it a name and bind that name. This example toggles the sidebar when the selected pane belongs to a host named Studio. The shortcut consumes Control-J on every host.

```lua
rex.action{
  name = "toggle_for_studio", title = "Toggle sidebar on Studio",
  run = function(ctx)
    if ctx.server == "Studio" then
      rex.client.perform{action="client.sidebar.toggle"}
    end
  end
}
rex.bind("ctrl+j", "toggle_for_studio")
```

Declare actions, modes, event handlers and named shortcuts when the file loads. After loading, you can change the functions bound to an existing shortcut using `rex.bind` and `rex.unbind`. The current keypress finishes with its original list of functions. Changes apply to subsequent presses. Use `rex.client.perform` inside a key callback. Only named actions can queue client actions for their caller.

A client can use `client.set_script` to install keyboard callbacks for its connection. These scripts have string, table, math and JSON helpers. Put code that needs file access, `require`, `rex.exec` or `rex.ui` in the server configuration. If a client sends a script that fails to load, the server keeps its previous bindings.

## Inspecting shortcuts

On the development branch, `saurus keymap` prints the shortcut, action, arguments and source for each binding. Higher-priority entries appear first. To check a plugin conflict, find the key and read the warnings below the table. A warning names the two definitions when a single key also starts a longer sequence.

```sh
saurus keymap
saurus keymap --json | jq '.bindings[] | select(.keys[0] == "cmd+p")'
saurus keymap --request desktop.json
echo '{"server_actions":"configured"}' | saurus keymap --request - --json
```

The default request uses the server configuration alone. Supply a `client.keymap` request with the client’s `defaults`, `overrides` and `actions` to include those layers. Configuration errors return exit status 1 after the report prints.

**Migrating from 0.4.0** · The JSON report now uses ordered arrays for bindings and actions on both servers. Scripts that need the old Saurus dictionaries or `key_steps` can use `saurus keymap --raw-config` with Saurus Server. On 0.4.0, run `saurus api call client.keymap '{}'` to get the ordered report.

## Find in scrollback

Press **⌘F** to search the focused terminal’s local history, including output from remote hosts. The counter shows the selected match and the total. For example, **1/5** starts at the newest match. Press **Return** or **⌘G** to move back through the output, and **⇧Return** or **⇧⌘G** to go the other way. Navigation wraps at either end.

The arrows are disabled when the counter reads **0/0**. Press **Escape** or click **×** to return to the terminal. Reopening Find starts with an empty field.

## Copy mode

Press **⇧⌘C** in a terminal to navigate its local scrollback, including on a remote host. Use the arrows or **H J K L** to move. Hold Shift with an arrow to select text. The next plain movement clears that selection. Press **V** for a persistent character selection, **Shift-V** for lines or **Control-V** for a rectangle. Press **Y** to copy and exit or **Q** to exit. The live terminal keeps its scroll position while you navigate the snapshot.

Press **/** to search forward or **?** to search backward from the copy cursor. Preview results with **⌘G** and **⇧⌘G** or the two arrow buttons. As in Rex, **Return** moves to the first match from your starting point in the requested direction, even after previewing other matches. **Escape** restores your original position and selection. Both leave you in copy mode. Press **N** to repeat an accepted search or **Shift-N** to repeat it in reverse.

Resizing the pane or changing the font rewraps the snapshot. The cursor and selection endpoints follow the same characters. A search can match across a soft wrap. Copy mode opens immediately and loads colors and text styles for the visible rows and the pages above and below them. If output changed before the server replied, that page keeps its original plain text.

Search for **Copy Mode** in **Settings → Shortcuts** to assign single keys. An assignment in this group only applies during copy mode. You can also put bindings like these in `init.lua`.

```lua
rex.bind("copy/g>g", "pane.copy_mode.move", { to = "history_top" })
rex.bind("copy/x", "pane.copy_mode.move", { to = "word_forward", select = true })
```

## Jobs and links

In an action defined on your Mac, `rex.exec` and `rex.exec.start` run on your Mac. To run a command on the selected tab’s host, use `rex.exec.session`. It creates a detached terminal, captures plain text and closes the terminal on completion or timeout. Pass `{block=ctx.block_id}` to follow the pane’s working directory. An explicit `cwd` takes precedence. With neither option, the command starts in the host’s home directory.

```lua
rex.action {
  name = "project_root", title = "Get Project Root",
  run = function(ctx)
    local job, err = rex.exec.session(
      {"git", "rev-parse", "--show-toplevel"}, {block = ctx.block_id, timeout = 5})
    if not job then return nil, err end
    return job.output
  end,
}
```

After loading this action, run `./dist/saurus do -b "$SAURUS_BLOCK" project_root` from a Saurus pane in this checkout to print its Git root.

Use `rex.exec.start` to stream output or write to a running process. It returns a read-only handle with a `pid`. [examples/jobs.lua](../../examples/jobs.lua) shows how to send input, close the pipe and collect output. Try it with `./dist/saurus do -s demo examples/jobs.lua`. You can also select a window and a named pane with `-w` and `-b`.

- Set `stdin = true` to use `job:write(text)`. Call `job:close_stdin()` when done. It returns no values. Output sent to a callback is omitted from the result.
- Use `job:wait(0)` to poll. It returns `nil, "timeout"` while work is pending. A background child can keep an output pipe open after `job:running()` becomes false. Use `job:wait()` to collect the remaining output. Subsequent waits return the same result table.
- If a stdout or stderr callback fails, `job:wait()` returns `nil` and an error naming the stream. You can report the error and keep using other jobs. Later waits on the failed handle return the same error.
- In a `saurus do` script, waiting on one job runs that job’s output callbacks. The outer event loop also handles output between events and timers. In a configured action, waiting on one job can run output callbacks from the action’s other jobs.
- To stop a command after a deadline, pass a positive `timeout` in seconds when launching it. Invalid arguments and option values return `nil, error` before launch. Unknown options produce a warning with the source location and are ignored.

Use `saurus open https://example.org` or `saurus open report.pdf` to send links and files to an attached desktop client. To select a client explicitly, add `-C LABEL`. The Mac helper sets `BROWSER=saurus-open` in new terminals when the launcher is available and no browser is configured. `SAURUS_BROWSER=off` disables this behavior. The app must allow remote control. Local file requests and requests from other hosts require confirmation. Remote files use the same temporary Quick Look download as ⌘Y. A remote localhost link with a port can start a loopback forward. Close that forward in Settings → Server.

When a sign-in page from a remote host redirects to a local port, Saurus can send the browser’s reply back to the remote program. Check the site, host and port in the prompt, then choose **Forward and Open**. Saurus waits until that exact port is available before opening your browser. If it’s busy, the request fails and the existing listener stays in place.

This works with `saurus open`, `rex open` and ⌘-click on an HTTPS sign-in link with an explicit HTTP callback to `localhost`, `127.0.0.1` or `[::1]` on port 1024 or higher. The temporary forward closes five seconds after the last reply, after ten minutes at most, or when the host disconnects. You can close it sooner in **Settings → Server → Port forwarding**.
