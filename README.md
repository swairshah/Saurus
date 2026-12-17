Saurus is a macOS terminal modeled on Rex. It works with Rex Server and supports plugins written in Lua.

**Install** · `brew install --cask swairshah/tap/saurus`

**Optional CLI and standalone server** · macOS or Linux, arm64 or x86-64<br>
`brew install swairshah/tap/saurus-server`

<details>
<summary>If Homebrew says the tap is untrusted</summary>

Review the [app cask](https://github.com/swairshah/homebrew-tap/blob/main/Casks/saurus.rb) or [server formula](https://github.com/swairshah/homebrew-tap/blob/main/Formula/saurus-server.rb). To trust just the package you want, run its command and retry the install.

- **App** · `brew trust --cask swairshah/tap/saurus`
- **Server** · `brew trust --formula swairshah/tap/saurus-server`

</details>

[Run](#run) · [Lua plugins](docs/manual/lua.md#three-lua-plugins-to-try) · [Themes](docs/manual/settings.md#terminal-settings) · [Hosts](docs/manual/remote-access.md#saved-hosts)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/workspace-dark.png">
  <img width="100%" src="docs/screenshots/workspace-light.png" alt="Saurus with Neovim editing a Lua plugin configuration beside two shells showing Git changes and running sessions. The sidebar shows program icons and a blue completion dot on the Claude icon for the Landing page tab.">
</picture>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/themes-dark.png">
    <img width="49%" src="docs/screenshots/themes-light.png" alt="Themes set to follow macOS, with Coastal Linen for light mode and Ink Meridian for dark mode.">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/hosts-dark.png">
    <img width="49%" src="docs/screenshots/hosts-light.png" alt="Remote Hosts showing an active SSH connection to Studio, an HTTPS build server, and SSH agent settings.">
  </picture>
</p>

The Mac app renders each pane with libghostty. A separate Go server manages the pseudoterminals, layout, scrollback, Lua runtime and connections.

**Compatibility** — The [parity ledger](docs/PARITY.md) describes what works with the original CLI, what has been checked visually, and the remaining differences. Keep your existing Rex installation and its configuration in place.

## Run

Open Saurus from Applications or run `open -a Saurus`. With the CLI installed, run `saurus version` to check the build and `saurus ls` to list sessions.

The app and CLI share your local server by default. To run the server as a user service, use `brew services start swairshah/tap/saurus-server` before opening the app or starting sessions. If a server is already running, leave it in place until you can end its sessions. Use `brew upgrade --cask swairshah/tap/saurus` and `brew upgrade swairshah/tap/saurus-server` for updates.

## Manual

The manual lives in [docs/manual](docs/manual). Each page covers one area.

| Page | What it covers |
| --- | --- |
| [Choose the local server](docs/manual/local-server.md) | Picking Saurus Server or Rex Server for **This Mac**, and what changes when you switch. |
| [Windows, tabs and panes](docs/manual/workspace.md) | Mac shortcuts, splits and floating panes, pasting and dropping files, session links, the sidebar, Activity, notifications, Undo Close and Quick Terminal. |
| [Command line](docs/manual/cli.md) | Sessions, `send`, `send-key`, `block call`, `attach`, `capture`, addressing panes and shell completion. |
| [Terminal settings, updates and diagnostics](docs/manual/settings.md) | New-session folder, shell, typography, cursor, theme and selection settings, app updates and the diagnostics window. |
| [Shortcuts and key sequences](docs/manual/shortcuts.md) | Editing shortcuts, key sequences, find in scrollback, copy mode, jobs and links. |
| [Lua](docs/manual/lua.md) | The Lua configuration file, loading modules and three plugins to try. |
| [Coding agents and restoring programs](docs/manual/agents.md) | Agent integrations, resuming agent conversations and Lua resume rules. |
| [rexd, service panes and block plugins](docs/manual/rexd-and-services.md) | rexd and rex-stack, the built-in service panes and executable block plugins. |
| [Terminal capabilities and canvas](docs/manual/terminal.md) | Prompt marks, `TERM` and terminfo setup, and the canvas overview. |
| [Remote access and hosts](docs/manual/remote-access.md) | Local state, reconnecting, saved hosts, the home server, embedded Tailscale, status and web clients. |
| [File transfer and forwarding](docs/manual/forwarding.md) | Copying files, opening or sharing a service, port forwards and SSH agent forwarding. |
| [Audio](docs/manual/audio.md) | The virtual microphone and speaker, the Core Audio driver, Linux virtual devices and software pipes. |
| [Linux service](docs/manual/linux.md) | The personal server under a Linux account and installing it as a systemd user service. |
| [Finder, Shortcuts and AppleScript](docs/manual/mac-automation.md) | Finder services, Apple Shortcuts actions and AppleScript. |

Other references:

- [Parity ledger](docs/PARITY.md) for compatibility with Rex.
- [Executable block plugins](docs/PLUGINS.md) for the plugin protocol.
- [Remote terminal performance](docs/REMOTE-PERFORMANCE.md) for measurements and how to repeat them.

## Build from source

Run `./scripts/build.sh` and open **dist/Saurus.app**. [Building Saurus](docs/BUILDING.md) lists the requirements, the development build, the checks and the release steps.

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) explains how to set up a checkout, run the tests and add a check. [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) describes how the app, the server and the CLI fit together.

## Licence

This repository does not contain a licence file for Saurus itself yet. [docs/THIRD_PARTY.md](docs/THIRD_PARTY.md) lists the third-party components that Saurus bundles or builds against, with their licences.
