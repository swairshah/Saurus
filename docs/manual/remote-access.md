# Remote access and hosts

Part of the [Saurus manual](../../README.md#manual).

## Local state and remote access

Use `saurus api describe session.new_split --json` to inspect a method. For an offline API guide, use `curl --unix-socket "$HOME/.local/state/saurus/server.sock" http://localhost/llms.txt`. The same socket offers `/llms.html` and `/api/help`. Discovery includes top-level parameter types and required fields.

The private Unix socket defaults to `~/.local/state/saurus/server.sock`. The same directory holds `state.json`, logs and any device enrollment data. Use `SAURUS_HOME` for an independent profile, `SAURUS_SOCKET` for an explicit socket, and `SAURUS_CONFIG` for the config file. State includes directories, labels and trusted resume arguments and environment values. Keep it private.

Run `saurus server run` in the foreground with `--listen /absolute/path` or `--listen unix:///absolute/path`, `--state-dir DIR` and `--config FILE` to set the socket, profile and Lua file. Choose a private state directory with mode `0700`. Use `--restore=false` to skip reading or saving sessions, `--exit-empty` to shut down after ten seconds without sessions or control clients, or `--no-fs` to disable the file-copy block. A shell still has normal file access. Limits default to 64 sessions, 1,024 blocks, 64 windows per session and 64 panes per window. Use `--max-sessions`, `--max-blocks`, `--max-windows` or `--max-panes` with a number, where zero removes that limit.

Use `saurus server start` to detach the daemon. The same local profile, capacity and restoration flags apply at launch. Add `--env NAME=VALUE` for the new server. Starting it again leaves the running server and its environment unchanged. `saurus server stop --if-idle` refuses to stop a server with sessions.

Use `saurus whoami --json` to inspect the current account, client credentials, server instance, API revision and endpoint. Inside a pane the command resolves its block, window and session. An explicit `-S` ignores local pane context. The private socket checks the connecting process's user ID against the server's effective user ID.

On the development branch, `saurus client ls -s work` lists the apps and agents attached to the `work` session. Add `--all` to see command line clients, `-q` for full IDs, or `--json` for the complete reply. Use `saurus client inspect Studio` to see the sessions and actions of a client named Studio. If two clients share a label, pass the six-character ID from the table to `client inspect`.

A Lua script scoped to a session can receive its own `client_connected` event through `rex.on` or `rex.wait`. To track a particular desktop, match the event’s `client_id` to the ID from `saurus client ls`. A temporary outage sends `client_connection_changed`. Leaving the session sends `client_disconnected`.

Set a custom client label in **Settings → General → Client Info**. Saurus uses the Mac’s display name by default. The label sent to servers fits in 64 UTF-8 bytes, including any spaces and emoji.

Use `saurus server logs -n 30 --follow` to watch the detached server log. Use `--state-dir DIR` for another profile and `--all` for the full file. On launch, `--log-format json`, `--log-level warn` and `--log-max-size 50MiB` control structured logging. The detached logger clears its old contents before writing past the byte limit. Zero disables this limit. SIGHUP reopens the detached log after rotation. A foreground daemon reloads its configuration on SIGHUP.

- For a running Rex server on a tailnet, open **Settings → Remote Hosts → Add Remote Host**. Paste the full HTTPS URL or a bare machine name ending in `.ts.net`. Both use the HTTPS control endpoint. The same address works with `./dist/saurus -S machine.example.ts.net ls`. For SSH to that machine, specify `ssh://` or `user@machine`.
- For a running local Rex server, choose **Use Rex on This Mac** to fill its standard socket. Local and tailnet endpoints may serve different sessions. For a custom socket, paste the absolute path or a `unix://` URL into **Add Remote Host**. The CLI accepts both forms, including paths with spaces such as `saurus -S "/tmp/Studio One/server.sock" ls`. Use an isolated profile to experiment. A connected client can take ownership of a visible pane, resize it and change server state. Saurus detects the server at connection time. With Rex, `saurus do` runs Lua in the CLI process, including `rex.exec` and `rex.exec.start`. Use `rex.exec.session` for a command in a detached server PTY.
- For SSH, put the matching `saurus` executable in the remote noninteractive PATH. Use **Add Remote Host** with an SSH alias or run `./dist/saurus -S ssh://user@host:2222 ls`. The app uses batch-mode OpenSSH. Configure host verification and key authentication in your normal SSH client first. Use `./dist/saurus -S ssh://alias cp file :path` to copy a file.
- In **Settings → Remote Hosts** select System to use OpenSSH’s normal agent configuration or select a provider or custom socket for new SSH connections and forwards. **Check** asks the selected agent how many keys it offers. Only the count is displayed. A CLI process outside the app can use `SAURUS_SSH_AGENT_SOCKET=/absolute/path/to/socket`. This selects a local authentication agent. It does not enable agent forwarding.
- Click a localhost link in a remote terminal to open it on this Mac. Saurus uses a free local port and reuses the same forward for subsequent links to that service. Click **Copy Link** in the notice to copy the local URL.
- For the embedded Tailscale node, see **Settings → Server**. It starts disabled. An enabled node has independent sign-in state and needs tailnet HTTPS for the endpoint. Use `./dist/saurus -S https://your-machine.your-tailnet.ts.net ls` from a permitted device. Default access is restricted to matching untagged Tailscale accounts and explicitly paired devices. **A connected device can run commands as you and access files.** Only approve trusted devices. Avoid broad tailnet access.
- Device pairing uses a Saurus-specific expiring link. On the other device use `saurus pair -`, paste the link and finish stdin. Compare the displayed codes before approving. Remove a pairing in Server settings. Revoking a pairing does not remove access independently granted to a same-account device. The pairing flow has been tested with simulated identities only.
- The two Linux releases statically link libghostty-vt 1.1.0, including terminal snapshots and key encoding. The optional pure Go build has reduced snapshot support. The desktop app requires macOS.

## Reopening a remote workspace

When you relaunch Saurus, it requests the saved tab and the other known session layouts together. To do this, the Mac keeps up to 128 session IDs per Rex host for 16 recent hosts. Each list belongs to the profile, host and endpoint that supplied it. The server provides the current labels, tabs and terminal contents. See the [startup measurements](../REMOTE-PERFORMANCE.md#reopening-a-saved-remote-host).

## Reconnecting after a drop

If a connection drops, Saurus retries the saved host. When it reaches the same endpoint in time, the window can resume its client on Saurus Server or Rex Server. A tab closed just before the drop can still be reopened with **⇧⌘T** while its undo timer is running. If another viewer deliberately took control of a terminal, that viewer keeps control.

Saurus Server holds a disconnected client for up to one minute and keeps at most 256 such clients. The app keeps its single-use reconnect token in memory and sends it only to the original endpoint. Use a matching remote helper for recovery over SSH. Choosing **Disconnect**, quitting Saurus or switching to a different endpoint starts a fresh client on the next connection. Running shells survive as long as their sessions and server stay alive.

## Saved hosts

Use **Settings → Remote Hosts → Add Remote Host** to name a host, pick its icon, and order its addresses. Click the info button to edit a host. Use the plus next to Host Details for fallback addresses. Ports saved under Forwards open on this Mac when the host has a connected session. Clicking a localhost link in a remote terminal starts a forward on demand. If the local server only supports the older SSH host format, the app keeps new entries on this Mac. Those entries and the local Rex shortcut are private to the app profile. Use the full URL in the CLI. A host can have a forwarded Unix socket, an SSH alias, an HTTPS address or an explicit tailnet HTTP address. Label lookups ignore case. The CLI checks earlier endpoints before handing the command to one server. A failed command is never replayed on another machine.

In the Mac editor, entering `build.example.ts.net` selects HTTPS. In the CLI, use `saurus -S https://build.example.ts.net ls`. With no explicit HTTPS port, Saurus tries **443 and 7297 together** and uses the first connection that negotiates the control protocol. It sends the command once. Terminal data, file transfers and forwards follow that connection's port. Specify a port such as `:443` to use only that port.

For a peer offering HTTP inside Tailscale, enter the full address, such as `http://build.example.ts.net:7297`. This mode has no TLS. Use it only on a trusted tailnet. Saurus accepts a Tailscale IP or a `.ts.net` name and checks the destination address before connecting. HTTPS never falls back to HTTP. Pairing and the coordination service still require HTTPS.

```sh
saurus hosts add Studio /tmp/studio.sock ssh://studio --icon desktopcomputer
saurus hosts edit Studio --label Build --endpoint ssh://build --endpoint ssh://backup
saurus hosts list --json
saurus hosts check Build --timeout 5s --json
saurus -S Build ls
saurus hosts remove Build
```

Lua can declare a host with `rex.host{label="Studio", endpoints={"unix:///tmp/studio.sock", "ssh://studio"}}`. An edit to a Lua host stores an override on the original server and leaves the Lua file untouched. Saved host records and the server identity survive `--restore=false`.

For a single address, use `endpoint="ssh://studio"`. For fallback addresses, use only `endpoints` and list them in connection order. A typo or a malformed entry produces a warning for that host. Check `saurus config check --json` for declaration warnings and `saurus api call hosts.list '{}'` for conflicts with other declarations and saved records.

Drag remote hosts in Settings or use **Move Host Up** and **Move Host Down** in the row menu or sidebar. **Disconnect** pauses automatic retries on this Mac, including after relaunch, and closes its app-managed forwards to that host. Remote jobs keep running. **Reconnect** starts with the first address. The CLI's `hosts check` asks only the selected saved hosts for server status, or all saved hosts when no names are given. It remembers a successful address for subsequent commands until the address list changes.

When you select a terminal running a full-screen app such as Vim, Saurus asks the server to size the app for the focused pane. This also happens if you start the app after connecting or select an existing split with the keyboard. Other viewers can see the size change. An ordinary shell keeps its existing owner and Saurus reflows the history locally.

When you switch tabs, Saurus keeps recently visited terminals in the selected session up to date. A background pane can retain its terminal size. Only visible panes can send keystrokes or new size requests from their views.

You can start typing as soon as you open a tab, split or session. Saurus holds the first keystrokes until it knows which pane the server created and the terminal has a usable size. Switching away or disconnecting discards that pending input. If you press ⌘V while the pane opens and the clipboard changes before delivery, Saurus cancels the paste.

When you leave a session on Rex Server, Saurus closes its terminal streams and keeps listening for status changes. Programs keep running and completion alerts still arrive. When you return, Saurus refreshes the visible panes first. You can type while the screen refreshes. The server’s snapshot determines how much history is available.

If an image upload finishes after you switch sessions, Saurus sends the path to the original pane. It can refresh that pane without waiting for you to switch back. Saurus Server sends a single notice when a hidden session produces new output. On return, Saurus applies short updates in order or requests a fresh screen for larger updates and changed terminal sizes. Sending input directly to a hidden pane lets its view receive short echoes immediately. Older servers may continue streaming output.

When a job reports completion on Saurus Server or Rex Server, the Mac can prepare one paused pane per host. If the screen is ready, you see it as soon as you switch back. Hidden panes stay idle while the preview waits. The server can still send a late shell prompt or replace the screen if the terminal size changed.

Saurus waits for selection to download histories longer than 4,096 screen rows or of unknown length. Saurus Server also skips previews larger than 256 KiB. If the job starts streaming again, 8 KiB of new output invalidates the preview. A later visit then gets a fresh screen.

Each window keeps up to 48 background panes on its selected host. Saurus releases older views as it reaches the limit and clears background views when macOS reports memory pressure. Switching hosts or disconnecting releases the previous host’s views and size requests. The processes continue running on the server.

On Rex Server, Saurus reads ahead for up to 64 other terminals in the selected session. It opens up to eight streams at once and leaves their sizes and ownership alone. The previews share an 80 MiB buffer allowance per connection. Each terminal can buffer a 4 MiB snapshot and 1 MiB of later output. When you visit a tab, Saurus waits for Ghostty to apply the pane’s size before showing the prompt. If a buffer fills, the remote grid changes or a full-screen app needs a different size, Saurus requests a fresh screen.

When you reconnect to Rex Server or the native Saurus server, long commands still wrap as you resize the window. Copying a wrapped command keeps it on one line. If another viewer controls the terminal size, you can change your font size without losing the current prompt.

You can keep typing while Saurus checks the size of a shared full-screen app on Rex Server. If both viewers have the same grid, switching control leaves the current screen in place. For different sizes, Saurus uses resize messages to apply each part of the output at the size it was written for. A small full-screen snapshot can serve multiple switches. Saurus requests a fresh screen if it loses track of a resize or reaches the replay limits.

A Lua `session.select` action can give the selected full-screen pane control of the grid even when its window is in the background. Automatic background refreshes leave control with the current viewer.

When a script creates a session or tab, wait for `session.select` to succeed before calling `pane.send_key`. Saurus waits up to five seconds for the new layout and the pane’s first size measurement. On failure, stop the script so it won’t type into the previous shell. Rex Server can deliver concurrent calls in either order.

Use `pane.send_key` for one keystroke, such as `ctrl+u` or `alt+[KeyY]`. The server receives both the press and the release. A Lua handler can consume the key before it reaches the program. Use `client.key.forward` inside a key binding to forward the original event.

If one pane loses its display connection to Rex Server, you can keep typing while it reconnects. Saurus asks for the output since the last byte it received. If the server can’t resume there, Saurus requests a fresh screen for that pane. Other panes keep their connections as long as the host’s control connection stays up.

Saurus Server also supports resuming a Rex display. It keeps up to 512 KiB of missed output per interrupted display for up to a minute. Closing a pane or detaching the viewer ends that display. If a program exits in a pane kept open, a viewer that joins later receives the exit code too.

On servers that advertise ordered terminal writes, mouse events and keystrokes can travel together while earlier replies are still in flight.

To check this on a Mac with Rex installed, build Saurus and run `swift test`. Then run `python3 scripts/check_remote_latency.py` for private server and viewport tests and `python3 scripts/check_bash_reflow.py` to compare interactive Bash output with the server and the Mac display. Run `python3 scripts/check_session_traffic.py --reference` to compare open terminal connections and bytes received by both packaged Mac clients during a 512 KiB burst. Run `python3 scripts/check_shared_handoff.py --desktop` to compare the original display connections and grid ownership while selecting shared full-screen tabs in both apps. These checks use temporary sockets and sessions. Run `uv run --script scripts/check_terminal_stream.py` to compare size, ownership, themes, exit codes, closure and reconnects with two viewers on each server.

## Home server

Each Mac uses its own server for saved hosts by default. To share the list, expand **Settings → Remote Hosts → Home Server** and supply the address of a trusted server. You can also use the CLI.

```sh
saurus home set ssh://studio --label Studio
saurus home --json
saurus hosts list
saurus home unset
```

The last command returns to the local list. The CLI checks the selected server's identity before saving it. `SAURUS_HOME_SERVER` overrides the choice for one invocation. `SAURUS_HOME` is already used for Saurus's local state directory. Use `-S` for a session or API call. The `hosts` and `home` commands always use the configured directory.

New hosts go to the home server. Local names take priority in a collision. An edit or removal goes to the server that supplied the host. The Mac fetches the list on launch and after a change in the editor. Choose **Refresh Hosts** to pick up changes made elsewhere. The first connection to a shared entry requires approval on the Mac. Changing its addresses requires approval again. Check all listed addresses before approving. An SSH home needs the `saurus` executable in its noninteractive PATH.

If the home goes offline, Saurus uses the last saved list. Host edits queue on this machine until the next successful refresh or host command. Unsent additions have `held: true` in the JSON result. The server's host ID must still match before replay. If another device changed the same record, the new server version is preserved and a warning appears. Review the current version on the server before reapplying an edit. `home unset` keeps the saved copy and pending changes for that home. The directory shares host records only. Lua files, keyboard shortcuts and app preferences stay on each device.

## Embedded Tailscale

Open **Settings → Server** or use `saurus server tailscale on --hostname my-mac`. Use `saurus server status --json` for sign-in and HTTPS status. Choose **Pair Device with QR Code…** in the menu bar, command palette or Server settings. The sheet follows sign-in, machine approval and HTTPS readiness. If needed, it links to the Tailscale console for [device approval](https://tailscale.com/docs/features/access-control/device-management/device-approval) and [HTTPS setup](https://tailscale.com/docs/how-to/set-up-https-certificates).

The first QR code, like `saurus server tailscale pair`, contains only the address. Devices that already have access can use it. **Create Pairing Code** creates a separate five-minute Saurus link. Keep that link private. On the other computer, use `saurus pair -`, paste the link and finish stdin. Only confirm if both devices show the same code. Opening the sheet alone never grants access.

To connect to a saved peer through this server, enable **Developer mode** and **Connect through this server’s Tailscale** in **Settings → Developer**. The CLI equivalent for owner-only access is `saurus server tailscale on --outbound`. Running `on` reapplies both outbound and member access flags every time. Each defaults to off. **Allow tailnet members grants shell access to other devices admitted by the tailnet.** Review the device list and network policy before changing it.

Saurus looks up known peer names and assigned Tailscale IPs using the embedded node. It can route HTTPS, SSH and file transfers through the local server. The destination still needs a valid certificate or trusted SSH host key. Disabling outbound closes existing routed streams. Use `saurus server tailscale off` to turn off the embedded node. Use `logout` while the node is on to sign out.

For startup use `saurus server start --tailscale --tailscale-hostname my-mac --tailscale-outbound`. For one-time enrollment use `--tailscale-auth-key-file FILE` or `-` for stdin. The `on` command spells this option `--auth-key-file`. Use an absolute path for a systemd service. Use a separate `SAURUS_HOME` for each coordination service to keep device identities and pairing approvals separate.

## Public and desktop status

Use `saurus api call server.status` for the public server response. Use `saurus server status --json` to include desktop configuration details and pending browser permissions on a local Saurus server. Terminal `title` and `pwd` report the program responsible for each update when available. The `pwd` field comes from a shell-supplied OSC 7 report. To query a running process’s working directory separately, use `saurus block call process -b BLOCK_ID`.

## Web clients

**Settings → Developer → Local API** shows the private Unix socket URL. Under **Web Client Origins**, you can add or remove sites allowed to initiate browser WebSocket connections. A website with access can run commands as you. Keep this list empty unless you trust every script served by the site. Changes apply on the next server restart, which ends running jobs. Save your work first.

For a single launch, repeat `--websocket-origin-pattern` with `server run` or `server start`. Use an exact HTTPS origin, an HTTP loopback origin, or a quoted one-level wildcard such as `'https://*.example.org'`. The port must match. Sites still need a reachable, authenticated transport. Adding a pattern does not open a separate listener.
