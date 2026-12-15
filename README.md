# Saurus

Saurus is an independent macOS terminal and persistent session server modeled on Rex. The Mac app hosts real libghostty surfaces. A separate Go process owns the pseudoterminals, layout, scrollback, Lua runtime and connections. Quitting the app leaves running processes on the server.

**Status** — Working development build. The [parity ledger](docs/PARITY.md) describes what works with the original CLI, what has been checked visually, and the remaining differences. Keep your existing Rex installation and its configuration in place.

## Run

Open **dist/Saurus.app** on this Mac. The local server starts on demand. The CLI lives in the bundle and is linked as **dist/saurus**.

```sh
./dist/saurus ls
./dist/saurus new demo
./dist/saurus split -s demo --split right --ratio 35
./dist/saurus block ls -s demo --json
./dist/saurus capture -s demo --trim
./dist/saurus run -s demo --wait --shell=none -- /usr/bin/true
./dist/saurus do -e 'return rex.session.list()'
```

Use `./dist/saurus attach -s demo` to attach from a terminal. Press **Ctrl+]** to detach. Use `./dist/saurus help` and `./dist/saurus api list` for commands and API names. Target a specific pane with `-b BLOCK_ID`.

| Mac shortcut | Action |
| --- | --- |
| ⌘N · ⌘T · ⇧⌘N | New session · tab · window |
| ⌘D · ⇧⌘D | Split right · down |
| ⌘[ · ⌘] | Previous · next pane |
| ⇧⌘Return · ⌥⌘Return | Zoom · float |
| ⌘W · ⇧⌘T | Close pane · undo recent close |
| ⌘K · ⌘P | Choose session · pane |
| ⇧⌘P | Command palette, including **Open Onboarding Session** and **Toggle Quick Terminal** |
| ⌘F · ⇧⌘C | Find · copy mode |
| ⌘Y | Quick Look for visible files and links |
| ⌘/ · ⌘. · ⇧⌘O | Sidebar · activity · canvas |
| ⌘, | Settings |

Right-click a tab and choose **Move Tab to New Window** to view its live terminal in another Mac window. Web links in Quick Look require choosing the link before Saurus loads it. Remote hosts never supply local file previews.

Settings → Themes has independent light and dark choices. Use **Import Theme** to read a Ghostty color theme or an iTerm color preset. Saurus imports colors only. The interface and terminal preferences are separate from the server configuration.

### Lua

Use **Open Configuration File** or `./dist/saurus config path`. The default is `~/.config/saurus/init.lua`. [examples/init.lua](examples/init.lua) defines two actions, a picker, a prompt, a split layout and a keyboard mode. Saurus only reads its own configuration unless you explicitly set `SAURUS_CONFIG`. Lua can execute commands under your user account. Only load trusted files.

```lua
rex.action {
    name = "work",
    title = "Open Work Tab",
    run = function()
        return rex.session.new_window { window_label = "Work", focus = true }
    end
}
rex.bind("ctrl+cmd+w", "work")
```

Run `./dist/saurus config reload` or press **⌃⇧⌘R**. A failed reload keeps the previous runtime. Changes to the server executable itself need a server restart. **Stopping the server ends its PTYs.** A subsequent start restores the saved layout and launches shells, with limited opt-in program resume. Save work first.

By default, `saurus run -- COMMAND` uses the login shell environment. Add `--interactive` before the separator to read interactive startup files or `--shell=none` to run the command directly.

Use `rex.exec.start` to stream output and keep a process handle. `rex.exec.session` runs a command in a separate PTY using a session pane’s working directory. [examples/jobs.lua](examples/jobs.lua) demonstrates both.

### Local state and remote access

The private Unix socket defaults to `~/.local/state/saurus/server.sock`. The same directory holds `state.json`, logs and any device enrollment data. Use `SAURUS_HOME` for an independent profile, `SAURUS_SOCKET` for an explicit socket, and `SAURUS_CONFIG` for the config file. State includes directories, labels and trusted resume arguments. Keep it private.

Run `saurus server run` in the foreground with `--listen unix:///absolute/path`, `--state-dir DIR` and `--config FILE` to set the socket, profile and Lua file. Choose a private state directory with mode `0700`. Use `--restore=false` to skip reading or saving sessions, `--exit-empty` to shut down once sessions and control clients are gone, or `--no-fs` to disable the file-copy block. A shell still has normal file access. Limits default to 64 sessions, 1,024 blocks, 64 windows per session and 64 panes per window. Use `--max-sessions`, `--max-blocks`, `--max-windows` or `--max-panes` with a number, where zero removes that limit.

- For SSH, put the matching `saurus` executable in the remote noninteractive PATH. Use **Add Remote Host** with an SSH alias or run `./dist/saurus -S ssh://alias ls`. The app uses batch-mode OpenSSH. Configure host verification and key authentication in your normal SSH client first. Use `./dist/saurus -S ssh://alias cp file :path` to copy a file.
- **Forward Port** accepts a local and target port, for example `8080:3000`. You can also use `./dist/saurus forward new -L 8080:127.0.0.1:3000` or `-R` for the reverse direction. Saurus server forwarding supports loopback TCP addresses and Unix sockets. Stop the command to release the mapping. SSH connections use the system SSH client for forwarding.
- For the embedded Tailscale node, see **Settings → Server**. It starts disabled. An enabled node has independent sign-in state and needs tailnet HTTPS for the endpoint. Use `./dist/saurus -S https://your-machine.your-tailnet.ts.net ls` from a permitted device. Default access is restricted to matching untagged Tailscale accounts and explicitly paired devices. **A connected device can run commands as you and access files.** Only approve trusted devices. Avoid broad tailnet access.
- Device pairing uses a Saurus-specific expiring link. On the other device use `saurus pair -`, paste the link and finish stdin. Compare the displayed codes before approving. Remove a pairing in Server settings. Revoking a pairing does not remove access independently granted to a same-account device. The pairing flow has been tested with simulated identities only.
- A portable Go build can run on Linux. It uses a different server-side VT implementation and has reduced snapshot support. The desktop app requires macOS.

## Build and verify

On macOS 15 or later use Xcode with Swift 6.2 or newer, Go with automatic toolchain support (module targets Go 1.27.4), and the usual macOS command line tools. First build downloads dependencies, including a pinned [libghostty Swift package](https://github.com/Lakr233/libghostty-spm) and a checksum-verified [libghostty-vt](https://lib.ghostty.org/vt/installing.html) archive.

```sh
./scripts/build.sh
./scripts/test.sh
./scripts/check_cli.sh
./scripts/interop.sh
./scripts/coverage.sh
python3 scripts/compare.py
```

The CLI tests need `jq`. The interoperability test also uses Python 3. The last three scripts require Rex installed at the usual location, or `REX_CLI` set to its helper binary. The interoperability test directs the unmodified Rex CLI to a temporary Saurus server. Coverage compares method names only. The comparison script runs the same CLI checks against disposable instances of both servers. Builds use local ad hoc signing. The app has no installer, notarization or auto-update service.

`scripts/package-source.sh` packages the source, tests and documentation as `dist/Saurus-source.zip`. `scripts/release.sh` runs the build and tests, cross-compiles both Linux servers, and packages `dist/Saurus.zip` and `dist/SHA256SUMS`.

For a portable server build use `cd server && CGO_ENABLED=0 go build -o saurus .`. Add `GOOS=linux GOARCH=arm64` or `GOOS=linux GOARCH=amd64` before `go build` to cross-compile.
