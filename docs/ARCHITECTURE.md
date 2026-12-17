# Architecture

This page is a map for someone reading the code for the first time. It says which process does what, how they talk, and which file to open for a given change. File names are relative to the repository root.

## The pieces

Saurus has two programs.

- **The Mac app** is written in Swift and lives in `Sources/`. It draws windows, the sidebar and terminal panes. It does not own any pseudoterminal.
- **The `saurus` binary** is written in Go and lives in `server/`. One executable plays three roles, chosen by its arguments: the server, the command line client, and the bridge that the Mac app talks to.

The server owns the pseudoterminals, the layout of sessions, tabs and panes, the scrollback, the Lua runtime and every client connection. The Mac app and the CLI are both clients of it. Closing the app does not stop the server.

The server speaks the same control protocol as Rex Server (`rex.control.v1`), so the Rex CLI can drive a Saurus server and the Saurus clients can drive a Rex server. [PARITY.md](PARITY.md) records how far that has been checked.

## Process model

```
Saurus.app (Swift, one process)
   |  one helper process per connected host
   |  stdin/stdout, one JSON object per line
   v
Contents/Helpers/saurus bridge        (Go, client role)
   |  WebSocket over a Unix socket, or SSH, or HTTPS
   v
saurus server run                     (Go, server role)
   |  one PTY per terminal pane
   v
shells and programs
```

`scripts/build.sh` builds the Go binary with `-tags ghostty` and puts it in the app bundle at `Contents/Helpers/saurus`, with a `saurus-open` link beside it. `scripts/server-bundle.sh` copies the same binary into a second, headless bundle, `SaurusServer.app`, so the standalone server can be signed and notarized on its own. The build also links `dist/saurus` to the helper.

### How the app reaches the server

The app never opens the socket itself. The Swift class `Bridge` (in `Sources/Saurus/Transport`) starts the helper as a child process with the arguments `bridge`, plus `-S <endpoint>` for anything other than the default local server. It writes requests to the helper's stdin and reads replies and events from its stdout, one JSON object per line. `Workspace.connect` creates one `Bridge` for each `Host`.

Inside the helper, `run` in `server/main.go` connects to the server and then picks one of two bridge implementations:

- If the server's `welcome` message names itself `saurus`, the helper runs `bridge` in `server/wire.go`. This is a plain relay between stdio and the WebSocket. It also turns the binary terminal frames described in `server/desktop_frames.go` back into JSON lines.
- For any other server, the helper runs `publicClient.desktopBridge` in `server/public_bridge.go`. The app still sends its private `saurus.*` requests, and the helper translates them into calls of the public Rex API.

For an `ssh://` endpoint the helper runs OpenSSH and starts `saurus bridge` on the remote machine (`sshRun` in `server/ssh.go`), so the app sees the same line protocol locally and remotely. For network endpoints it dials the control WebSocket directly (`dialControl` in `server/endpoint.go`).

### How the server starts

`dialWithStart` in `server/wire.go` connects to the Unix socket. If nothing is listening and autostart is allowed, `startDetached` in `server/start.go` runs the same executable as `server run` in a new session, with its output appended to the server log in the state directory, and the client retries the connection.

`serve` in `server/wire.go` is the server's main function. It takes an exclusive lock on a `lock` file in the state directory so that only one server runs per directory, opens the socket, loads the Lua configuration and the saved state, starts plugins, and then serves HTTP on the socket. Its loop saves state after changes, scans foreground programs on a timer and handles signals.

Which local server the app uses (Saurus Server, Rex Server, or whichever is running) is decided once per launch by `LocalServerLaunch` in `Sources/Saurus/Transport/LocalServer.swift`.

## Inside the Go binary

All Go code is in package `main` in `server/`, apart from `server/internal/terminal`, which holds the public shell launch options.

### Server role

| File | What it holds |
| --- | --- |
| `server/model.go` | The data model: `Server`, `State`, `Session`, `Window` (a tab), `Layer`, `Node` (a split tree). Also `save` and `load`. |
| `server/terminal.go` | `Block`, one pane. For a terminal it owns the PTY, the emulator state and the status fields. `spawn` starts the program. |
| `server/wire.go` | `Peer` (one connected client), the control handler `control`, event publishing (`publish`, `event`), `serve`, and the client-side `dial`, `rpc` and `bridge` helpers. |
| `server/api.go` | `Server.call`, the entry point for every request. It takes the server lock and resolves the session, tab and pane that the request names. |
| `server/request_tables.go`, `server/request_*.go` | The handler tables (`serverMethods`, `sessionMethods`, `blockMethods`, `windowMethods`) and the handlers themselves, grouped by how much of the target they need. |
| `server/session.go`, `server/layout_*.go`, `server/layer_state.go` | Session operations, layout change events, validation of layout requests and floating layer state. |
| `server/protocol.go` | Protocol constants: the subprotocol name, `apiRevision` and the message size limit. |
| `server/catalog.go`, `server/catalog_schema.go`, `server/catalog_outputs.go` | The method catalog and the schemas generated from it. |
| `server/data.go` | The data channel at `/api/data`, which carries terminal bytes, file transfers and audio on their own WebSockets. |
| `server/desktop_state.go`, `server/desktop_frames.go`, `server/desktop_selection.go` | The extra state and framing that the Mac app subscribes to. |
| `server/lua*.go`, `server/rex.lua`, `server/keymap.go` | The Lua runtime, the embedded `rex` API and key bindings. |
| `server/plugins.go`, `server/plugin_*.go` | Executable block plugins, which are separate processes. |
| `server/service_block.go`, `server/service_state.go` | The built-in service panes. |
| `server/service.go`, `server/activation.go` | Installing the server as a user service, and taking over a socket passed in by the service manager. |
| `server/resume*.go`, `server/agent_resume.go` | Restoring foreground programs after a restart. |
| `server/hosts.go`, `server/home*.go`, `server/pairing.go`, `server/tailnet.go`, `server/tailroute.go`, `server/origins.go` | Saved hosts, the home server, device pairing, embedded Tailscale and allowed web origins. |
| `server/forward_*.go`, `server/tunnel.go`, `server/transfer.go`, `server/drop*.go` | Port and agent forwarding and file transfer. |
| `server/audio*.go` | The audio blocks and the platform backends. |

### Client role

The files named `public_*.go` are the adapter for servers that speak the public Rex API and do not implement the Saurus extensions. The header of `server/public_client.go` describes the design: control calls share one serialized writer, and a reader keeps receiving events while a request is in flight. `public_bridge.go` builds the app's view of a server from public calls. The other `public_*` files each cover one concern, such as startup, input, replay, tab edits and Lua.

Adapted CLI commands use the same `publicClient`, so `send`, `capture`, `block call` and similar commands behave the same against either server.

### CLI role

`run` in `server/main.go` parses arguments and handles most verbs. Larger commands have their own files: `actions_cli.go`, `audio_cli.go`, `client_cli.go`, `copy_cli.go`, `forward_cli.go`, `hosts_cli.go`, `keymap_cli.go`, `resource_cli.go` and `terminal_cli.go`. `do.go`, `do_args.go` and `scripts.go` implement `saurus do`. `help.go` and `completion.go` produce help and shell completion.

## The wire protocol

The server serves HTTP on its Unix socket (`Server.mux` in `server/tailnet.go`):

- `/api/control` is the control channel.
- `/api/data` is the data channel.
- `/api/help`, `/llms.txt` and `/llms.html` return the API guide.

The control channel is a WebSocket with subprotocol `rex.control.v1`. The exchange is:

1. The client sends `{"type":"hello","api_revision":N,"client":{...}}`. It may include a `reconnect_token`.
2. The server answers with `{"type":"welcome", ...}`. The reply carries the negotiated `api_revision` (the lower of the client's number and the server's `apiRevision`, currently 41), `api_server_revision`, the client ID, a reconnect token, the host ID, the message size limit and a `server` object with its name and version.
3. After that the client sends requests: `{"type":"request","id":"...","method":"session.create","payload":{...}}`.
4. The server answers each one with `{"type":"response","id":"...","payload":{...}}`, or with an `error` object that has `code`, `status` and `message`.
5. The server also sends `{"type":"event","payload":{...},"seq":N}` whenever state changes. `seq` is a counter that increases with every published event, and responses carry the current value.

The handshake and the read loop are in `Server.control` in `server/wire.go`. The client side is `welcomeClient` and `rpc` in the same file.

**Where the methods are listed.** `interfaceSpec` in `server/catalog.go` is the catalog of public methods. Each line names one method and its fields. `+` marks a required field, `?` allows JSON null, and a field without a type is a string. The API help and shell completion read it. A new public method needs a line there and a handler in one of the tables in `server/request_tables.go`.

**Private extensions.** Methods that start with `saurus.` are Saurus additions used by the Mac app and the Saurus CLI, for example `saurus.subscribe`, `saurus.watch` and `saurus.state`. A peer counts as a public API client when it sent an API revision and is not the Mac app (`Peer.publicAPI` in `server/protocol.go`). Those peers get the public shapes of sessions, blocks and errors.

**Ordering.** The read loop handles most requests inline, in the order they arrive. `orderedRPC` in `server/wire.go` lists the methods (input, focus and layout changes) that go through a per-connection queue instead. The queue runs them one after another, so a keystroke cannot overtake an action that is still running. `lua.run`, `saurus.wait` and `client.perform` each run on their own goroutine.

## Locking

`Server` embeds one `sync.Mutex`. It guards the whole model: sessions, blocks, peers and the event counter.

- `Server.call` takes the lock before the main dispatch and holds it until the method returns, so most request handlers run with the lock held and must not block.
- A small set of methods is handled before that point and manages the lock itself, because it waits or does slow work: configuration reload, plugin restart, `client.action`, `lua.run`, `client.perform`, `saurus.wait`, `saurus.agent_resume`, `saurus.rexd` and the Tailscale commands. Read the top of `Server.call` before adding to that list.
- Goroutines that read a PTY or watch a process take the lock when they touch the model.
- A few subsystems have their own mutex: `Server.pluginMu` for hosted plugins, the mutex in each Lua `Runtime`, and the ones inside `publicClient`.

Functions that expect the caller to hold the lock usually say so in a comment, for example `updateIdleDeadline`.

## Build variants

The Go code builds in two ways.

- **With `-tags ghostty` and cgo.** `server/ghost.go`, `input_ghostty.go` and `mouse_ghostty.go` link the libghostty-vt static library. `scripts/ghostty-vt.sh` downloads the checksum-pinned archive into `.build/`. The app bundle is built this way, and `ghost.go` also has link settings for a static Linux build.
- **Portable, without the tag or without cgo.** `server/portable.go`, `input_portable.go`, `mouse_portable.go`, `kitty_input_portable.go`, `kitty_modes_portable.go` and `terminal_modes_portable.go` provide pure Go replacements. `go build` with `CGO_ENABLED=0` gives a server with no C dependency. In this build `supportsTerminalReplies` is false and the replay functions return nothing.

Both builds keep a `charmbracelet/x/vt` emulator in each `Block`. The ghostty build adds a `ghostScreen` beside it.

Platform code follows Go's file suffix rule. `_darwin.go`, `_linux.go` and `_other.go` files hold the per-platform parts of process details, audio, identity, drops, resume and port discovery. Some macOS files also need cgo, such as `audio_hal_darwin.go` and `privacy_darwin.go`, and have a non-cgo counterpart. `scripts/test.sh` runs the Go tests in both variants.

## Lua configuration and plugins

The server loads `~/.config/saurus/init.lua` (`configPath` in `server/model.go`; `SAURUS_CONFIG` overrides it). `Server.reload` in `server/lua.go` builds a new `Runtime`, runs the file and reads the actions, key bindings, plugin declarations and event subscriptions it registered. `server/rex.lua` is embedded in the binary and defines the `rex` table that configuration files call. `server/scripts.lua` adds timers and events for `saurus do` scripts.

Executable block plugins are separate programs that the server starts and talks to over the same control protocol. [PLUGINS.md](PLUGINS.md) describes that protocol. The user-facing Lua guide is in [manual/lua.md](manual/lua.md), and the examples are in `examples/`.

## The Swift side

`Package.swift` defines two targets.

- **`TerminalStream`** is a small library. `DisplayStream.swift` rewrites the byte stream that goes to the renderer (for example mapping colors to the theme palette), and `VTRegion.swift` locates rows in captured output. It is compiled with optimization even in debug builds because these loops run on the main thread.
- **`Saurus`** is the app. It depends on `TerminalStream`, Sparkle, and the `GhosttyTerminal` and `GhosttyTheme` products of libghostty-spm.

The main types:

| Type | Role |
| --- | --- |
| `SaurusApp`, `AppDelegate` | The entry point and application delegate. |
| `Workspace` | The state of one Mac window: its hosts, the selected host and tab, preferences and shortcuts. Most commands are methods on it or extensions of it. |
| `Host` | One server the window is connected to: its sessions, its Lua configuration, its connection state and its `Bridge`. |
| `Bridge` | The helper child process and the line protocol described above. |
| `Surface` | One terminal pane on screen. It feeds bytes from the server into a libghostty terminal and reports size and focus back. |
| `LocalServerLaunch` | Chooses the local server for this launch. |

The Swift sources are grouped by area under `Sources/Saurus`: `App`, `Transport`, `Model`, `Workspace`, `Terminal`, `Sidebar`, `Actions`, `Shortcuts`, `Settings`, `Hosts`, `Activity`, `Diagnostics` and `Integration`. `Bridge`, `Host` and `LocalServerLaunch` are in `Transport`, `Surface` is in `Terminal`, and `Workspace` is in `Workspace`. Unit tests are in `Tests/`.

## Where state is kept

Server state is under `~/.local/state/saurus` unless `SAURUS_HOME` is set (`stateDir` in `server/model.go`). The directory must be private to the user.

| File | Contents |
| --- | --- |
| `server.sock` | The control socket. `SAURUS_SOCKET` overrides the path. |
| `lock` | Held by the running server. |
| `state.json` | Sessions, tabs, layout, saved service and plugin state, and resume records. Written by `Server.save` shortly after each change and at shutdown. |
| `host-id` | The stable ID of this server. |
| `hosts.json`, `home.json` | Saved hosts and the home server choice. |
| `paired.json`, `web-origins.json` | Paired devices and allowed web origins. |
| `tailnet/` | The embedded Tailscale node's state. |
| `uploads/` | Files received from clients. |
| `rexd/` | The rexd manager's files. |
| `server.log` | The server log. |

Starting the server with `--restore=false` turns off loading and saving `state.json`.

The Mac app keeps its own settings in `UserDefaults`: for example `preferences` (general settings), `shortcuts` (shortcut overrides), `customThemes` and the local server choice. Saurus Dev has a different bundle identifier, so its preferences are separate.

## Where do I change X

| To change | Start in |
| --- | --- |
| A public API method | `interfaceSpec` in `server/catalog.go`, then the handler tables in `server/request_tables.go` and the matching `server/request_*.go` file. |
| The handshake or event delivery | `Server.control` and `Server.publish` in `server/wire.go`, and `server/protocol.go`. |
| A CLI command or flag | `run` in `server/main.go`, or the matching `*_cli.go` file. Help text is in `server/help.go`. |
| How a terminal is started or resized | `spawn` and `resize` in `server/terminal.go`. |
| Behaviour against a Rex server | The `public_*.go` file for that concern, starting from `server/public_bridge.go`. |
| The Lua API | `server/rex.lua` and `server/lua.go`. |
| Key encoding | `server/keyboard.go`, `server/input.go` and the `input_*` variant files. |
| What is saved across restarts | `diskState`, `save` and `load` in `server/model.go`, and `server/resume*.go`. |
| How the app connects or reconnects | `Bridge` and `Host` in `Sources/Saurus/Transport`, and `Workspace.connect`. |
| A menu item, palette action or shortcut | `Sources/Saurus/Actions` and `Sources/Saurus/Shortcuts`. |
| A settings page | `Sources/Saurus/Settings`. |
| Pane rendering, copy mode or find | `Sources/Saurus/Terminal`. |
| The sidebar | `Sources/Saurus/Sidebar`. |
| The app bundle layout or signing | `scripts/build.sh` and `scripts/server-bundle.sh`. |
| The version number | `scripts/Info.plist` and `const version` in `server/wire.go`, together. See [CONTRIBUTING.md](../CONTRIBUTING.md). |
