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

[Run](#run) · [Lua plugins](#three-lua-plugins-to-try) · [Themes](#terminal-settings) · [Hosts](#saved-hosts)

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

### Choose the local server

**Settings → Server → Local server at launch** selects the server for **This Mac**. **Current connection** shows which server Saurus is using now. When you choose a different server, click **Relaunch Saurus…** and confirm, or quit with **⌘Q** and reopen the same app. The choice applies to all windows and Quick Terminal.

Closing the last window leaves Saurus running. Avoid **Restart Saurus Server** when switching servers. It ends local jobs and keeps the app on the same server.

- **Saurus Server** is the default. It starts on demand.
- **Automatic** checks for a running Rex Server on this Mac at launch and falls back to Saurus Server if Rex is unavailable.
- **Rex Server** waits for Rex to start. Manage its lifecycle in Rex.

Switching leaves sessions on their original server. Each server remembers its own last selected tab. To see both at once, keep Saurus Server selected and use **Remote Hosts → Add Remote Host → Use Rex on This Mac**.

With Rex Server selected as **This Mac**, Saurus shows Rex’s saved hosts in **Settings → Remote Hosts**. Edits sync across open windows. For a host imported from Rex, click **Connect** and review its addresses once. If another client changes the addresses, Saurus asks again before connecting. Renaming the host or changing its icon keeps the connection open.

**This Mac** supplies the app’s Lua shortcuts. If you switch to Rex Server, Saurus loads bindings from Rex’s configuration and follows its reloads. For example, ⌘P then E opens Files if rex-stack is configured with that leader on the selected server. Saved hosts can add actions to the palette. To use one with an existing Mac shortcut, select the host’s tab and open **Settings → Shortcuts → Lua Shortcuts**.

**Saurus** and **Saurus Dev** (`swift run`) save the choice separately. Development and test builds show their name below the picker and on the relaunch button. If you want both apps to use Rex Server, select it in each one. An explicit `SAURUS_SOCKET` or `SAURUS_HOME` overrides the app preference.

The standalone CLI still uses Saurus Server by default. To list local Rex sessions, run `saurus -S "$HOME/Library/Application Support/rex/server.sock" ls`.

### From source

Run `./scripts/build.sh` and open **dist/Saurus.app** on this Mac. Use this optimized build for [remote terminal performance comparisons](docs/REMOTE-PERFORMANCE.md#typing-through-a-truecolor-redraw). The local server starts on demand. The CLI lives in the bundle and is linked as **dist/saurus**.

For development, run `swift run` from the checkout. [Terminal color processing stays optimized](docs/REMOTE-PERFORMANCE.md#saurus-dev) in this debug build. Saurus wraps SwiftPM’s executable in a development app in `.build/swift-run` before starting SwiftUI. This gives macOS notifications an app identity and includes the Ghostty resources, Sparkle and server helper. The first launch builds the helper. Subsequent launches reuse the signed app if its inputs are unchanged. Quit Saurus Dev with ⌘Q to return to your shell. Saurus Dev has separate app preferences and uses the same local server by default. It leaves `dist` alone.

```sh
./dist/saurus ls
./dist/saurus new demo
./dist/saurus split -s demo --split right --ratio 35
./dist/saurus block ls -s demo --json
./dist/saurus capture -s demo --trim
./dist/saurus run -s demo --wait --shell=none -- /usr/bin/true
./dist/saurus do -e 'return rex.session.list()'
```

Use `./dist/saurus window move logs -s work --to build --before results --focus` to move a live window. To change order in place, use `window move` or `session move` with `--index 1`, `--before TARGET` or `--after TARGET`. Positions start at 1. `client inspect [CLIENT] --json` resolves client IDs, labels and unique ID suffixes.

Use `send` to type one string exactly as given. Omit the string to read from stdin. A single `-` types a literal dash. Empty input returns an error and leaves the prompt untouched.

Use `send --submit` to paste a prompt and press Enter. It removes one trailing LF or CRLF so a piped line submits once. On older Rex servers without the `input` method, Saurus sends a paste followed by separate Enter press and release events. Other input can arrive between those events.

Use `block call METHOD [JSON|@file|-]` to call a terminal method, for example `./dist/saurus block call process -b BLOCK_ID`. On servers with the `input` method, `block call input '{"parts":[{"paste":"pwd"},{"key":"enter"}]}'` sends the parts together.

Use `send-key` to trigger single-key Lua bindings, including modified keys. Each key gets a press and a release. Pass `--action press`, `--action repeat` or `--action release` to send just that event. Synthetic keys use a US layout. Quote physical key names so your shell leaves the brackets intact.

```sh
./dist/saurus send-key -s demo 'ctrl+[KeyQ]'
./dist/saurus send-key -s demo --action press shift+1
./dist/saurus send-key -s demo --action release shift+1
```

To send keys directly to the program and skip Lua shortcuts, use `./dist/saurus block call input -s demo '{"parts":[{"key":"ctrl+[KeyQ]"}]}'`. Both commands validate every key before sending the first one.

Use `./dist/saurus attach -s demo` to attach from a terminal. Press **Ctrl+]** to detach. Use `./dist/saurus help` and `./dist/saurus api list` for commands and API names. Target a specific pane with `-b BLOCK_ID`.

| Mac shortcut | Action |
| --- | --- |
| ⌘N · ⌘T · ⇧⌘N | New session · tab · window |
| ⌥⇧⌘N · ⌥⌘N | New session on a connected host |
| ⌘D · ⇧⌘D | Split right · down |
| ⌘[ · ⌘] | Previous · next pane |
| ⌥⌘← · ⌥⌘↑ · ⌥⌘→ · ⌥⌘↓ | Focus a pane in that direction |
| ⌥⌘[ · ⌥⌘] | Go Back · Go Forward across panes and hosts |
| ⇧⌘Return · ⌥⌘Return | Zoom · float |
| ⌃Tab · ⌃⇧Tab | Next · previous tab across session groups |
| ⇧⌘] · ⇧⌘[ | Next · previous tab across session groups |
| ⌘1–⌘8 · ⌘9 | Tab by sidebar order · last tab |
| ⌘W · ⌥⌘W · ⇧⌘T | Close pane · close tab · reopen |
| ⌘K · ⌘P | Choose session · pane |
| ⇧⌘P | Search commands, sessions and tabs |
| ⌘F · ⇧⌘C | Find · copy mode |
| ⌃⌘I · ⇧⌘G | Insert path · go to directory |
| ⌘Y | Quick Look for visible files and links |
| ⇧⌘S · ⌘/ | Switch tab style · hide or show the sidebar in side layouts |
| ⌘. · ⇧⌘O | Activity · canvas |
| ⌘= · ⌘− · ⌘0 | Enlarge text · shrink text · reset the focused pane |
| ⌘, · ⇧⌘, | Settings · diagnostics |

Pane shortcuts include floating windows and skip minimized ones. Directional shortcuts wrap at the edge of the layout. You can type immediately after switching panes, even when the shortcut reveals a split that was hidden by zoom.

Press ⇧⌘Return to zoom a tile. You can work in a floating window above it and return to the same zoomed tile. Choosing a different tile restores the split layout.

When you close the last tab in a session, Saurus returns to the most recently used pane still open across connected hosts. Press ⇧⌘T to reopen the tab you closed. If you select every tab with Shift-click and close them together, the first undo brings back the focused tab.

In **Settings → Interface**, set **Closing last tab** to **Keep session** to keep the session name and its place in the sidebar. Click **New Tab** under that name to start another shell there. The setting also applies when the last shell exits on its own.

**Autobalance splits** gives adjacent panes equal widths or heights as you open and close them. Drag a divider or move it with the keyboard to keep a custom size. Drag near the middle to snap to 50%. Run **Balance Splits** in the command palette to reset the tab. To keep exact ratios from commands such as `saurus split --ratio 35`, turn off **Settings → Interface → Splits & Focus → Autobalance splits**.

Double-click the blank area by the red, yellow and green window buttons to fit the window to the screen. Double-click it again to restore the previous size. Drag the same area to move the window.

**Paste a screenshot with ⌘V** or choose **Edit → Paste** in a terminal. In a remote pane Saurus sends the image to the connected server, then inserts the resulting path into that pane without pressing Return. The Mac removes its temporary copy after the transfer. In a local pane Saurus pastes a path under `~/Library/Caches/Saurus/Clipboard`. TIFF screenshots become PNGs. Pasting file references from Finder asks for confirmation before uploading. Ordinary text still uses Ghostty’s paste handling.

You can keep typing or switch tabs during an image upload. The original pane gets the path followed by a space, then anything you typed after pasting, including Return. Other panes stay responsive. If the upload fails, Saurus discards the waiting keystrokes and later pastes in that pane so a partial command won’t run.

The remote pane must belong to a connected host in Saurus. SSH typed into a local shell does not make that shell a remote pane. A Saurus SSH host uses OpenSSH and the selected agent. For stock Rex Server, forward the remote server’s Unix socket over SSH and add the forwarded socket as a `unix://` host. Saurus uses that tunnel for both the terminal and its separate upload stream.

**Drop files and folders at a remote shell prompt.** Confirm the host and folder, then use **Uploads** in the pane header to see progress or cancel individual items. Saurus copies up to 128 items into the shell’s current folder. If `report.pdf` exists, the new copy becomes `report 2.pdf`. Each drop pastes its completed paths together in the original pane. You can switch tabs or type between drops. If any item fails or you cancel it, Saurus discards waiting keystrokes, including Return, and cancels later drops in that pane. Changing the shell’s directory during a transfer can stop it.

Use **Insert File** in the command palette to choose regular files from this Mac. **Insert Photo** uses the macOS Photos picker and exports the chosen images to the Saurus cache. Local terminals receive quoted paths. In a remote pane the server inserts the paths once the batch arrives. These picker uploads, clipboard images and files dropped into a running program use the server’s upload storage. The CLI equivalent for up to 128 regular files is `saurus -S ssh://alias insert -s SESSION -b BLOCK -- FILE ...`.

The integrated path browser lists files on the selected host. Use ↑ and ↓ to select, Return or Tab to enter a directory or insert a quoted file path, ⌘↑ to go up and ⌘Return to accept the current directory. On a slow connection, you can press Return or Tab while the list is loading. Changing the filter or dismissing the picker cancels that pending choice. Go to Directory sends a `cd` command to the active terminal. Choose **Open in New Tab** to start a separate shell there. Turn off **Show recently used paths** in Terminal settings to stop showing and recording path history.

Right-click a tab to rename it, move it one position or send it to another session. Moving a background tab keeps the selected terminal in front. To restore the running program and directory, clear a custom tab or pane title and choose **Restore Default Title**. Clearing a session name recovers its original generated name.

**Link to a running terminal.** Right-click a session, tab or pane header and choose **Copy Session Link**, **Copy Tab Link** or **Copy Pane Link**. Hold Option with the menu open to copy a Rex link instead. A link contains IDs only. The recipient needs access to the same server. Saurus looks on connected hosts, including saved hosts that connect at launch. It leaves paused hosts alone. If the tab has closed, Saurus opens a remaining tab in that session.

macOS opens `saurus://` links in Saurus. Saurus leaves the system handler for `rex://` alone. Inside a Saurus terminal, ⌘-click either kind of session link or right-click to open or copy it. **Settings → Terminal → Links that open apps** controls whether opening it requires confirmation.

Press **⇧⌘P** and choose **Move Tab to Session…** to send the active tab or selected tabs to another session on the same host. The shells keep running. Choose **Move Tab to New Window** to open the active tab in another Mac window. **Move Pane to Tab…** and **Move Pane to New Tab** preserve a floating pane’s size, position and running process.

**Floating panes in the development build**

In a split tab, press ⌥⌘Return to float the focused pane. Drag its title or press ⌥⇧⌘ with an arrow key to move it by 10% of the workspace. Position it over the edge of a tile and press ⌥⌘Return again to dock it there. To start another shell while keeping the last tile in place, choose **Pane → New Floating Pane**.

Press ⌥⌘M to minimize the focused floating window. Press it again to restore that window. Use ⌥⇧⌘Return to hide the group or bring all the floating windows back.

Press ⌘Y for Quick Look. It starts at the file or web link under the pointer and includes other visible links in the pane. Use ← and → to step through them. Space or Escape closes the window. For a single link, ⇧⌘-click it or choose **Quick Look** from its context menu. That menu also offers **Open Link** and **Copy Link**.

Relative paths use the shell’s working directory. For a remote terminal, Saurus asks that server which files exist and downloads the selected file for the duration of the preview. ⌘-click a remote file to save a copy in `~/Downloads/Saurus/<host>` and open it. Existing files keep their names. Unrecognized and potentially executable file types require confirmation. Links that open other apps default to Ask in **Settings → Terminal**.

When you build from source, a new Mac profile opens **Get Started with Saurus** on first launch. Closing the guide keeps it closed. Opening a folder, following a session link or restoring a saved window takes you straight to that destination.

Choose **Open Onboarding Session…** from the command palette to set a light and dark theme, move the tab bar, review permissions and integrations, and see shortcuts from your keymap. Use the arrows, Return, Space or Shift-Space to navigate. If Saurus detects a compatible local configuration and coding agent, **Migrate** offers a prompt to review and copy. It checks file names and executable locations. No configuration content is sent to an agent. The mobile page points to [Rex for iPhone and iPad](https://apps.apple.com/us/app/rex-by-superlogical/id6813649254). Pairing Saurus with that client remains unverified.

**Program icons** follow each terminal’s foreground process, including panes on a connected Rex server. Split tabs show the focused pane first, followed by the most recently focused panes. In **Settings → Interface → Customize tabs**, choose zero to three icons, when to use color, and the shell tint. Renaming the tab leaves its icon alone. If the server identifies a script run by Python, Node, Bun, Ruby or PHP, its file name can appear in the tab. Nested activity reports leave the editor or multiplexer title in place. **Settings → Terminal → Prefer program name over reported title** also applies to search, Activity, pane headers and history. Explicit names take priority.

Saurus uses the original vector glyphs and silhouette layers from Rex.app when it is installed. Saurus draws the tile colors, highlights and stack. Switching to dark mode removes the light rim and retains the same glyph size. Run `scripts/import-rex-icons.sh` from the checkout to keep a local copy of the image catalog in `~/Library/Application Support/Saurus/Program Icons` after removing Rex. Reopen Saurus after importing.

Without Rex, you can install the [156 tiles and glyphs shared by Rex Rune](https://github.com/shuv1337/rex-rune/tree/e2b970be51cc9e67fd16f2bfe064223f6a5c695a/resources/program-icons). Install Git and librsvg, run `scripts/install-program-icons.sh` and reopen Saurus. Superlogical owns the artwork. See the [upstream notice](https://github.com/shuv1337/rex-rune/blob/e2b970be51cc9e67fd16f2bfe064223f6a5c695a/resources/program-icons/NOTICE.md). Saurus ships its own fallback icons. Its packages omit both collections and the app never downloads icons on launch.

New profiles start with tabs above the terminal. **⇧⌘S** switches between the top tab bar and the last sidebar you used. Press **⌘/** in either side layout to hide or show the sidebar.

Click the stack beside the window buttons or press **⌘K** to switch sessions. Type part of a name and press Return to open the highlighted session. When nothing matches, Return creates a session with the name you typed. **New Session** stays at the bottom of the list and uses the current host.

Use **Settings → Interface** to place the toolbar above, below, left or right. **Customize tabs** previews the icon stack and **Customize panes** changes padding, focus and borders. **Settings → Shortcuts** records application shortcuts. Recorded shortcuts override normal Lua bindings. Use the configuration menu in the Shortcuts toolbar to export them as Lua or reset them. Toggle Visibility and Toggle Quick Terminal support global shortcuts while Saurus is running. The Mac app stores these changes separately from `init.lua`. **Settings → General** controls startup, the Dock and menu bar icons, the client label and whether other clients can send actions.

**Remote Control** is off unless you explicitly enable it in **Settings → General → Client Info**. Turn it on to let other clients use `saurus do -C` or open URLs in the app. With it off, other clients can still list actions and your window’s Lua shortcuts still work. The switch applies to client actions. It does not restrict shell access by a server connection.

**Settings → Interface → Advanced customization** controls window transparency, backdrop effects and edge highlights. These use public macOS materials. Under **Customize panes**, choose the corner for minimized floating panes. Drag their buttons to change the corner or click to restore and focus.

Swipe left with two fingers to hide the left sidebar and right to show it. A right-hand sidebar mirrors those directions. Settings supports Option-swipe and disabling gestures. Vertical scrolling still goes to the terminal. The canvas handles its own panning.

Choose **System Settings → Appearance → Show scroll bars → Always** to keep a scroll bar beside each terminal and the sidebar. In overlay mode the terminal scroll bar appears as you scroll or resize the window. Incoming output leaves it hidden. Drag the thumb to move through terminal history or a frozen copy of the screen in Copy Mode.

At the top of the sidebar, click the eye for **Activity**, ⌘ for the **Command Palette** or + for a new tab. As the sidebar narrows, the controls move into the **…** menu. The plus stays visible until the narrowest layout. Click the command button again to dismiss the palette.

Press **⇧⌘P** and type a session name, tab title, program or path to jump to a terminal. Results include connected machines shown by your host filter. Try `ntb` for **New Tab** or `zpb` for a session named `zephyr-build` and its tabs. Type `tab` to choose a toolbar position. Use the arrow keys and Return to open a result. For commands with editable bindings, ⌘Return opens the shortcut recorder.

Choose **Switch Host** to jump to a connected machine, including one hidden by the sidebar filter. Type part of a name to narrow the list. Escape clears your search, then returns to the command palette. **Connect Host** lists offline machines and **Disconnect Host** lists connected remotes. Scripts can pass a saved host ID or a unique label to `client.host.connect` and `client.host.disconnect`. An unknown or unavailable target returns `not_supported`.

The sidebar follows the macOS sidebar icon size until you choose 13, 14 or 15 points under **Settings → Interface → Window** or run **Change Sidebar Text Size** in the command palette. The reset arrow restores the system size. Session headings, tabs, icons and spacing scale together. Horizontal tabs keep their own size.

Click the filter button at the foot of the sidebar. Choose **Online Hosts** to follow connection changes, click a host name to show just that host, or tick several checkboxes. New windows inherit your last choice. **All Hosts** restores the full list. Open **Disconnected** at the bottom to connect a paused host. A failed connection stays under its host with a **Retry** button. Press ⌥⌘F to filter by session, title or path and Escape to return to the terminal.

Press ⌘. to see Activity. Right-click the eye to group by priority or by session. In priority view, **Done** shows the most recent completions first. The time beside each session comes from the program’s latest status report. A split tab can have several reporting panes. Select one to focus that pane. The Dock badge counts a tab once even when two panes have unread updates. With horizontal tabs, Activity and ⌥⌘F open a searchable popup. Use the arrow keys to move, Return to visit a pane and Escape to dismiss it.

When an agent finishes or a terminal exits successfully, Saurus plays a [short chime](Sources/Saurus/Success.wav). A background pane gets a soft blue dot on its program icon. Visit that pane to clear the dot. In a split tab, visiting a different pane leaves the dot in place. A terminal that closes automatically can still sound the chime.

Use **Settings → Notifications → Program activity → Done** to preview the sound, choose another tone or turn off the tab indicator. These choices take effect in open windows. **Play sounds** and **Volume** apply across statuses. Closing a tab yourself does not play the completion sound.

Choose **Mute Tab** in the tab’s context menu to silence its alerts and exclude it from the Dock count. You’ll still see its status on the icon. The mute follows that tab across windows and relaunches. Turn off **Animate blocked tabs** under **Program activity** to keep the indicators still. In priority view, active tasks show the program’s message under its name and session.

When you close a pane, tab or session with work in progress, a blocked or failed task, a Done status or unread activity, Saurus lists the affected programs first. Click a program to visit its pane, press Return to close or Escape to cancel. A selection of tabs gets one confirmation. If an unopened tab in the selected session prints something new, **Close Other Tabs** waits for confirmation before closing the group. Visiting that pane clears the warning. Output already in its history when you connect does not trigger a warning. On Rex Server, Saurus can detect plain output only while it has a stream for that pane.

To see macOS banners from tools that send OSC 9 or OSC 777, enable **Settings → Notifications → Show terminal notifications** and allow notifications in macOS. While Saurus is inactive, messages can come from any unmuted tab, including a background session on Rex Server. Click a banner to focus the reporting pane in its current window. Older Saurus helpers can only report messages from visible terminals.

Enable **Settings → Interface → Show Back and Forward buttons** to put history controls in the sidebar or toolbar. Click to step through visits or press and hold to pick a destination. History remembers the focused pane and zoom, and skips panes that were closed.

Shift-click a tab in the same session to select the range from the focused tab. Use the sidebar or horizontal tab bar. Drag the selection, use its menu to mute or move the tabs, or press ⌥⌘W to close them. Move the selection with ⌃⇧↑ or ⌃⇧↓ to wrap around either end of the session. ⇧⌘T reopens one tab at a time, starting with the tab that had focus. Click a single tab or press Escape to clear the selection.

Drag a session heading to move its tabs as a group. Drag an individual tab up or down to change its position or move it into another session on the same host. Neighboring rows make room before you drop. A short drag back to the original position leaves the order unchanged. Click the heading to collapse or expand it. Clear the tab filter and leave Activity to use the full list for reordering.

The [light](docs/screenshots/workspace-light.png) and [dark](docs/screenshots/workspace-dark.png) screenshots show the sidebar with sample sessions. Tab shortcuts follow the sidebar across sessions and visible connected hosts. Quick Terminal stays separate. When the target tab is already open in a window on a different macOS Space, Saurus asks macOS to bring that window forward.

Press ⇧⌘T to reopen the newest pane, tab or session closed in this window. **Settings → Interface → Undo Close** controls how long the server keeps closed processes alive. The default is 1 minute. Saurus keeps your saved duration. Choose **Off** or a duration up to 5 minutes. You can also run **Change Undo Close Time** in the command palette and enter seconds.

Rex Server versions through API 32 support **Off** and a fixed hold of about a minute. On those versions, any positive duration enables that hold. API 33 and later accept the number of seconds you select. Disconnecting releases the held processes. If the process has expired, Saurus can reopen a single terminal tab with a fresh shell in its last known directory. It keeps up to 64 close records in window memory. That fallback never reruns the previous command or restores output.

You can start typing as soon as you press ⇧⌘T. Saurus holds your keys until the restored terminal is ready, even if it’s on another host. Selecting a different tab before the restore finishes discards those pending keys.

If another client on Rex Server closes and immediately restores a pane, tab or session you’re viewing, Saurus reconnects the display to the original shell. A hidden session keeps its saved terminal size and resumes output when you return.

In **Settings → Interface → Quick Terminal**, record a global shortcut and choose This Mac or a configured host. **Customize quick terminal** selects a display, pin edge, width, height and toolbar behavior. Choose Custom to adjust pane style and transparency independently. Escape hides the panel. The server keeps its **Quick Terminal** session. The screen sharing switch requests that macOS exclude the panel. Some capture apps may still record it.

Enable **Settings → Developer → New quick switcher** to search sessions, panes and reporting processes together with ⌘K or ⌘P. Status rows include the app, report ID, message and progress when available. Choosing one focuses its pane.

⌘N creates a session on the current host. ⌘T opens a tab in the current session. ⇧⌘N opens a new Mac window on the same host, session and tab. You can switch tabs independently in each window. If no window has a current tab, Saurus tries your last session. Quick Terminal stays separate.

Each Mac window remembers its own tab. You can keep typing there while another client switches tabs or opens a new one. If someone closes your tab, Saurus selects a surviving tab. When you move the selected tab to another session, the window follows it.

### Coding agents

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

### Terminal settings

Use **Settings → Terminal → New Sessions** to choose a default folder or enter a path on the host. Tabs, splits and floating panes inherit their source directory when available. A missing directory falls back to the host’s home folder.

**Shell → Startup command** runs on this Mac. Leave it empty for the login shell. Saurus splits the command into an executable and arguments, respecting quotes and escapes. For example, `/usr/bin/env python3 -i "dev tools/start.py"` passes the script path as one argument. Variables, wildcards and pipes stay literal. Remote terminals use their host’s shell.

Under **Titles**, enable **Prefer generated titles** to replace shell titles with the program and folder. Manually assigned names and titles from foreground programs still take precedence.

**Permissions → Clipboard read access** controls program requests for clipboard data, including requests from remote programs. Choose **Ask** to decide each time, **Allow** to share with the focused terminal, or **Deny** to refuse. Background terminals cannot read your clipboard. This setting is local to the Mac. Pasting with ⌘V and confirming an unsafe paste are separate actions.

**Links that open apps** controls custom URL schemes. Mail links open the mail app. Command-clicking a file in a remote terminal uses the remote host’s files. Saurus asks before opening potentially executable files.

In **Settings → Terminal → Typography**, click **Choose…** to search monospaced fonts or all installed families. Changing families in Settings or Lua keeps your preferred style. If a family lacks that style, Saurus uses its default face until you choose a family that offers the style again.

If the selected face has a variable weight axis, type a weight or use the stepper. Right-click the weight control to restore the face’s default. Saurus remembers the weight separately for each face. Fixed faces show their weight as a read-only value.

New profiles use Menlo at 12 pt with a block cursor and smooth terminal resizing. Saurus keeps your saved font, size, cursor style and resizing preference. The font stepper moves by 0.5 pt. You can enter fractional sizes from 8 to 64 pt and adjust line height from −25% to 100%.

Use **⌘=** or **⇧⌘=** to enlarge text in the focused pane and **⌘−** to shrink it. Each press changes the size by 1 pt. Other panes keep their sizes. Switch tabs and back to pick up where you left off. **⌘0** returns the pane to the current Typography setting. To change the default across windows, use Settings or `client.setting.terminal.typography.size`.

Under **Cursor**, click after the prompt to move the preview cursor. **Adjust thickness** moves in 0.25 px steps from 0.5 to 3 px. Choose **Custom** under **Blink speed** to enter an interval from 0 to 2,000 ms. The stepper moves by 50 ms. Zero keeps the cursor steady.

Choose a trail under **Cursor shader**, then click either line in the editor preview. **Off** hides the trail and remembers your selection. For shortcuts and Lua, `client.setting.terminal.cursor.shader` selects an effect and `client.setting.terminal.cursor.shaders` turns it on or off.

Programs can request a steady cursor or change its color. **Force style** locks the shape while letting the program control blinking and color. Set **Blink speed** to **Off** for a steady cursor everywhere. An exited process leaves its final output visible with no cursor.

When you send a key with a shortcut, the pane clears its selection, scrolls back to the live prompt and restarts the blink cycle. This works even when the program doesn't echo input. Typing the first part of a key sequence leaves your selection in place.

Under **Advanced font settings**, set **Character spacing** from −5 to 20 whole pixels or −50% to 100%. Use percentages to make spacing scale with the font. The shortcut and Lua action `client.setting.terminal.advanced_fonts.character_spacing` accepts values such as `"12.5%"`, `"2px"` or `"2"`. A number without a unit always means pixels.

You can also order fallback fonts, toggle ligatures and choose separate faces for bold, italic and bold italic. The `client.setting.terminal.advanced_fonts.fallback_fonts` action accepts a comma-separated list of installed families. Saurus keeps the first occurrence of each family. If any family is missing, the action returns `invalid_value` and keeps your previous list.

To set a specific minimum contrast, right-click **Improve text contrast**. Force Theme Palette for Text maps extended foreground colors to the nearest of the 16 theme colors for new display output. The stored server data retains the colors requested by programs.

New profiles follow macOS with **Merino Light** and **Merino Dark**. Existing profiles keep their saved choices. **Change Theme** searches light and dark themes together. Picking a dark theme while using a light one switches to dark mode and remembers your light theme. Select **System** to follow macOS again.

The `name` argument of `client.theme.change` accepts a display name, an ID or a fragment. For example, `Buttercream Diner`, `buttercream-diner` and `btrcrm` select the same theme. To change one palette without switching modes, use `client.setting.themes.light.palette` or `client.setting.themes.dark.palette` with a full name or ID in `value`. A theme for the wrong mode returns `invalid_value` and keeps the current selection.

**Settings → Themes** has independent light and dark selections. The built-in rows contain 14 light and 27 dark themes. Click a swatch to apply it. Right-click to duplicate a theme or edit a custom one. Each row has its own extended palette switch for colors 16–255. Use **Import** for a Ghostty or iTerm color preset. Imports are assigned to light or dark mode by background luminance. The separate Ghostty menus offer additional schemes. **Settings → Interface → Tint with theme** controls the surrounding interface independently of the terminal. The interface and terminal preferences are separate from the server configuration.

**Settings → Terminal → Selection** previews the foreground, background and corners of a selection. Under **Advanced font settings**, Font smoothing uses Ghostty’s font thickening option. Existing Thicken text preferences carry over.

### App updates

**Settings → Server → Server Version** compares the running server with the helper included in this app. The Server section also shows which API revision they share. **About Saurus** and the menu bar show a shorter summary. Use **Copy Version Info** to include both builds. Older servers may report a version without a build date. In that case Saurus shows **Build unknown**. Checking the version leaves active sessions running.

In **Settings → General**, choose Stable, Preview or Snapshot. Preview also includes Stable. Snapshot includes all three. The info button opens the schedule and download options. Newly built copies check hourly when a feed is present and default to notifying you. Automatic installation waits until the app's windows have been out of sight for three seconds. The server and its terminal processes continue running. Restarting the server to use a different daemon binary ends its current terminals.

This build reads a signed `appcast.xml` beside Saurus.app. If you move the app, Control-click the version card and choose **Choose Update Folder…** to point it at the folder with the feed and matching ZIP files. A short-lived helper serves files on loopback while the updater needs them. There is no public Saurus feed. An empty folder skips scheduled checks.

With the Mac app connected, use `./dist/saurus do client.update.status` or `./dist/saurus do client.update.check`. The local client also supports `client.update.accept`, `client.update.accept_when_idle`, `client.update.install`, `client.update.set_automation` with `level` set to `notify`, `download` or `install`, and `client.update.set_channel` with `channel` set to `stable`, `preview` or `snapshot`.

### Diagnostics

Choose **Window → Saurus Diagnostics**. Use the info button to open the inspector.

- **Saurus Binary** shows the helper location, launch command and SHA-256.
- **Saurus Server** shows the status and recent log output. Clearing the view preserves the file. Stopping the server terminates local jobs in every connected window. Starting again restores the layout with new shells.
- **Saurus API** opens a separate connection to the selected host. Try `server.version` with a blank payload, then expand the call to read the response. A blank field omits the payload. Enter `{}` to send an empty object. Calls execute on the chosen host and can change state. Responses and events may contain terminal data.
- **SaurusSync** lists the active terminal settings, hosts, sessions and watched panes.
- **Network** records timing, method names and byte counts between the app and helper. Recording starts on demand. Record from Launch applies on the next launch. Clear removes the in-memory history.
- **GPU** samples device utilization and reports the memory allocated by the app’s Metal device.

### Finder, Shortcuts and AppleScript

Select a folder in Finder and choose **Services → New Saurus Tab at Folder** or **New Saurus Session at Folder**. Select several folders to open each one. Files open their containing folder. Finder always opens a local terminal, even while you're working on a remote host.

In Apple Shortcuts, search for **Saurus**. Chain **New Saurus Session** into **Run Command in Saurus** by passing the first action’s session to the second. Each command opens a tab and keeps its output visible. To work on another machine, pick a connected host in the first action. Folder pickers refer to this Mac.

**Get Saurus Sessions** can return just the current session. **Open Saurus Session** switches to a session, **Open Folders in Saurus** opens local tabs and **Run Saurus Action** offers built-in and Lua actions that take no arguments.

With the app open, try this in Script Editor. macOS may ask you to allow Script Editor to control Saurus.

```applescript
tell application "Saurus"
    set buildSession to new session named "Build" at "/tmp" running "pwd"
    run command "ls -la" in buildSession
    show buildSession
    return name of current session
end tell
```

Use `get name of every host` or `get name of every action` inside the same `tell` block to explore. For example, `perform "client.sidebar.toggle"` toggles the sidebar. Use a full path on the remote machine when specifying a remote folder.

### Lua

Use **Open Configuration File** or `./dist/saurus config path`. The default is `~/.config/saurus/init.lua`. [examples/init.lua](examples/init.lua) defines two actions, a picker, a prompt, a split layout and a keyboard mode. Saurus only reads its own configuration unless you explicitly set `SAURUS_CONFIG`. Lua can execute commands under your user account. Only load trusted files.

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

To open two shells in the same tab, use `rex.layout.horizontal(0.65, left, right)` for the layout. Create each side with `rex.layout.block` and specify its `flavor`, as in [the split example](examples/init.lua). Saurus checks the entire layout before it starts commands. If a pane is missing its flavor, the error identifies which side of the split to fix.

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

[examples/hosts.lua](examples/hosts.lua) uses `rex.servers()` and `rex.server(label)` to browse sessions and tabs on connected hosts. Add it to your local configuration, reload and press ⌃⌘H. The Mac app routes calls from local configuration through connections it has already opened. A remote server cannot use this route to call a different host or This Mac. When a remote pane is focused, a local action's default session and block refer to that host.

### Shortcuts and key sequences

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

#### Inspecting shortcuts

On the development branch, `saurus keymap` prints the shortcut, action, arguments and source for each binding. Higher-priority entries appear first. To check a plugin conflict, find the key and read the warnings below the table. A warning names the two definitions when a single key also starts a longer sequence.

```sh
saurus keymap
saurus keymap --json | jq '.bindings[] | select(.keys[0] == "cmd+p")'
saurus keymap --request desktop.json
echo '{"server_actions":"configured"}' | saurus keymap --request - --json
```

The default request uses the server configuration alone. Supply a `client.keymap` request with the client’s `defaults`, `overrides` and `actions` to include those layers. Configuration errors return exit status 1 after the report prints.

**Migrating from 0.4.0** · The JSON report now uses ordered arrays for bindings and actions on both servers. Scripts that need the old Saurus dictionaries or `key_steps` can use `saurus keymap --raw-config` with Saurus Server. On 0.4.0, run `saurus api call client.keymap '{}'` to get the ordered report.

#### Find in scrollback

Press **⌘F** to search the focused terminal’s local history, including output from remote hosts. The counter shows the selected match and the total. For example, **1/5** starts at the newest match. Press **Return** or **⌘G** to move back through the output, and **⇧Return** or **⇧⌘G** to go the other way. Navigation wraps at either end.

The arrows are disabled when the counter reads **0/0**. Press **Escape** or click **×** to return to the terminal. Reopening Find starts with an empty field.

#### Copy mode

Press **⇧⌘C** in a terminal to navigate its local scrollback, including on a remote host. Use the arrows or **H J K L** to move. Hold Shift with an arrow to select text. The next plain movement clears that selection. Press **V** for a persistent character selection, **Shift-V** for lines or **Control-V** for a rectangle. Press **Y** to copy and exit or **Q** to exit. The live terminal keeps its scroll position while you navigate the snapshot.

Press **/** to search forward or **?** to search backward from the copy cursor. Preview results with **⌘G** and **⇧⌘G** or the two arrow buttons. As in Rex, **Return** moves to the first match from your starting point in the requested direction, even after previewing other matches. **Escape** restores your original position and selection. Both leave you in copy mode. Press **N** to repeat an accepted search or **Shift-N** to repeat it in reverse.

Resizing the pane or changing the font rewraps the snapshot. The cursor and selection endpoints follow the same characters. A search can match across a soft wrap. Copy mode opens immediately and loads colors and text styles for the visible rows and the pages above and below them. If output changed before the server replied, that page keeps its original plain text.

Search for **Copy Mode** in **Settings → Shortcuts** to assign single keys. An assignment in this group only applies during copy mode. You can also put bindings like these in `init.lua`.

```lua
rex.bind("copy/g>g", "pane.copy_mode.move", { to = "history_top" })
rex.bind("copy/x", "pane.copy_mode.move", { to = "word_forward", select = true })
```

#### Jobs and links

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

Use `rex.exec.start` to stream output or write to a running process. It returns a read-only handle with a `pid`. [examples/jobs.lua](examples/jobs.lua) shows how to send input, close the pipe and collect output. Try it with `./dist/saurus do -s demo examples/jobs.lua`. You can also select a window and a named pane with `-w` and `-b`.

- Set `stdin = true` to use `job:write(text)`. Call `job:close_stdin()` when done. It returns no values. Output sent to a callback is omitted from the result.
- Use `job:wait(0)` to poll. It returns `nil, "timeout"` while work is pending. A background child can keep an output pipe open after `job:running()` becomes false. Use `job:wait()` to collect the remaining output. Subsequent waits return the same result table.
- If a stdout or stderr callback fails, `job:wait()` returns `nil` and an error naming the stream. You can report the error and keep using other jobs. Later waits on the failed handle return the same error.
- In a `saurus do` script, waiting on one job runs that job’s output callbacks. The outer event loop also handles output between events and timers. In a configured action, waiting on one job can run output callbacks from the action’s other jobs.
- To stop a command after a deadline, pass a positive `timeout` in seconds when launching it. Invalid arguments and option values return `nil, error` before launch. Unknown options produce a warning with the source location and are ignored.

Use `saurus open https://example.org` or `saurus open report.pdf` to send links and files to an attached desktop client. To select a client explicitly, add `-C LABEL`. The Mac helper sets `BROWSER=saurus-open` in new terminals when the launcher is available and no browser is configured. `SAURUS_BROWSER=off` disables this behavior. The app must allow remote control. Local file requests and requests from other hosts require confirmation. Remote files use the same temporary Quick Look download as ⌘Y. A remote localhost link with a port can start a loopback forward. Close that forward in Settings → Server.

When a sign-in page from a remote host redirects to a local port, Saurus can send the browser’s reply back to the remote program. Check the site, host and port in the prompt, then choose **Forward and Open**. Saurus waits until that exact port is available before opening your browser. If it’s busy, the request fails and the existing listener stays in place.

This works with `saurus open`, `rex open` and ⌘-click on an HTTPS sign-in link with an explicit HTTP callback to `localhost`, `127.0.0.1` or `[::1]` on port 1024 or higher. The temporary forward closes five seconds after the last reply, after ten minutes at most, or when the host disconnects. You can close it sooner in **Settings → Server → Port forwarding**.

### Loading Lua modules

To share a module between `init.lua` and `saurus do`, check `rex.args` when the module loads. It’s `nil` in the configuration and a table in a script, even when the script has no arguments.

In `init.lua` or a file passed to `saurus do`, `require("plugins.git_title")` looks for `plugins/git_title.lua`, then `plugins/git_title/init.lua` beside the entry file. This works even when the shell is in a different directory. For a symlink, the module directory is the folder containing the link.

Inline scripts (`saurus do -e`) and standard input (`saurus do -`) start with an empty `package.path`. To load a module from disk, set `package.path` explicitly in the script. The shell’s `LUA_PATH` does not change the lookup order.

### Three Lua plugins to try

Copy the [plugins folder](examples/plugins) beside the server’s `init.lua`. Add the `require` and optional `rex.bind` lines for the plugins you want from [examples/plugins.lua](examples/plugins.lua) to that file. Check the configuration and reload it. These actions use the built-in Lua API and work without rexd. Existing app shortcuts take priority.

| Shortcut | Action | What it does |
| --- | --- | --- |
| ⌃⌥G | [git_title](examples/plugins/git_title.lua) | Names the current tab after the focused pane’s Git checkout and branch. A detached checkout shows the short commit ID. Run again after switching branches. |
| ⌃⌥S | [scratch_shell](examples/plugins/scratch_shell.lua) | Opens a floating shell in the current directory. Run again to hide it or return to it. The shell and its history stay alive. Reserve the label `Scratch shell` for this pane. |
| ⌃⌥I | [agent_inbox](examples/plugins/agent_inbox.lua) | Lists terminals reporting a blocked or error state in the current session. Pick an agent to open its tab and focus its split, even if the agent moved while the list was open. |

For a disposable test with no changes to your configuration, run `python3 scripts/check_lua_plugins.py` after building the Mac app with Rex installed. After `swift test`, add `--mac` to exercise the picker across local and remote tabs in hidden windows.

### rexd and rex-stack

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

**Files and Monitor through Lua.** If you prefer to route these two shortcuts in `init.lua`, copy [remote_stack.lua](examples/plugins/remote_stack.lua) into `plugins/` beside your local `init.lua`. Add this line after rexd loads the plugin and reload the local configuration.

```lua
require("plugins.remote_stack")
```

This optional example assigns ⌘P then E and ⌘P then M to the current host’s Files and Monitor actions. Local tabs continue to use the local plugin. Remote tabs pass the selected session and pane IDs to that host, which runs its own installed helper. A missing remote action reports an error. The other rex-stack shortcuts keep their existing bindings.

**Checkpoints on remote hosts.** Select a remote tab where rex-stack is installed, open the command palette and choose **Checkpoints: Browse…** with the remote host’s name. Pick a checkpoint, then choose **Review this turn** or **Compare with now**. Press Q to close the diff. Remote Control can stay off for these pickers.

To give that host a separate shortcut, highlight its action in the palette, press ⌘Return and select **Record sequence**. Press and release ⌘P, press C, then click **Save**. You can assign the same sequence on another server. Switching back to a local tab restores the local binding.

If an older server is still hosting your sessions and only sets `SAURUS_BLOCK`, run `scripts/rexstack-legacy.sh --install` after setup and installation. This wraps only the private rex-stack executable so it uses Saurus’s CLI and pane ID. Run `scripts/rexstack-legacy.sh --remove` after switching to the updated server or before updating the plugin. This preserves running shells but cannot add newer server APIs to an older process.

The wrapper defaults to the current local Saurus socket and skips login service installation. It keeps plugins, logs, daemon state and a private `rex` link under `$SAURUS_HOME/rexd` (by default `~/.local/state/saurus/rexd`). Ordinary shells keep their PATH. With this integration enabled, new panes receive Rex block and session identifiers. On macOS they may use a shorter TMPDIR alias pointing to the same directory so the TUI can open its Unix socket. After moving the app, rerun setup to refresh the link.

The fork declares the plugin ID `tornikegomareli.rex-stack`. Use that ID for `./dist/saurus rexd logs tornikegomareli.rex-stack` or `./dist/saurus rexd remove tornikegomareli.rex-stack`. To disconnect the manager as well, run `./dist/saurus rexd teardown`. This disables managed startup. Stop any separate foreground daemon yourself. Claude Code hook and MCP setup are separate operations that can affect other projects.

To repeat the integration test, run `python3 scripts/check_rexd.py /path/to/rex-stack` with a trusted checkout. It builds the plugin in a temporary profile and leaves the normal installation alone. After building the Mac tests with `swift test`, set `SAURUS_TEST_REXD_DESKTOP=1` to test both shortcut layouts and the command palette. Add `SAURUS_TEST_REXD_LEGACY=1` to test the compatibility wrapper. See the [test coverage and limits](docs/PARITY.md).

With Pi 1.9.1 and Node available, run `python3 scripts/check_live_pi.py` to exercise the interactive agent against both servers using an isolated profile and a loopback model. Add `--live-pi` to the rex-stack integration test to check background recovery and a real Lua checkpoint. With Claude Code installed, add `--claude-mcp` to register rex-tui in a temporary home, read its pane over MCP and activate its button. This runs the local Claude CLI without a model request. Run `python3 scripts/check_rexd_background.py --desktop` after `swift test` to verify server restart, manual daemon ownership and the Mac settings controller.

To test Claude Review, run `python3 scripts/check_claude_review.py /path/to/rex-stack` with a trusted checkout and Claude Code installed. A loopback model proposes two files in a temporary project. The test accepts the first edit, restarts the server and rejects the second. Add `--legacy` to exercise the older launcher. After running `swift test`, add `--desktop` to start the first review with ⌘P then A on a second server. The Mac test checks that the diff opens in a floating pane and that focus returns to Claude after accepting.

To check how rexd itself handles Saurus, run `python3 scripts/check_rexd_upstream.py /path/to/rexd` with a trusted checkout of [rexd 0.4.0](https://github.com/swairshah/rexd/tree/f5a20cd1f5d13d2f58f9948008e8f300c73ce5ad). This runs 19 of its integration tests against `dist/saurus` in temporary profiles. It skips tests that manage macOS login services.

### Built-in service panes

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

### Executable block plugins

The [counter example](examples/counter.go) implements a standalone block with `value`, `add` and `stats` methods. Try it without touching your running server or config by running `python3 scripts/check_plugins.py` after a build. The check creates disposable servers and also runs against the installed Rex helper when available.

Build the example with `(cd server && go build -o ../.build/counter ../examples/counter.go)`. To use it in the Mac app, put the absolute path to the new executable in your Saurus Lua config and reload it.

```lua
rex.plugin {
  name = "counter",
  program = "/absolute/path/to/Saurus/.build/counter"
}
```

Choose **Pane → Open Block…** in an existing session, pick **Counter**, and enter `{"begin":35}`. Choose **add**, enter `{"amount":7}`, and click **Run**. The result should contain 42. The pane shares the usual tab, split, float, rename and close controls. You can also call `saurus block call value -b BLOCK_ID` or `assert(rex.block(id)):add({amount=7})` in Lua.

Only load trusted executables. They run with your account's permissions and inherit the server environment. The server accepts repeated `--block-dir DIR` options to launch regular executables directly inside those directories, and `--block-plugin-reload` to watch for executable changes. Configured plugins also support `args`, `env`, `settings` and `disabled`. Relative paths starting with `./` resolve from the configuration folder. Saurus passes settings as JSON in `REX_BLOCKSERVER_SETTINGS`. Local `saurus api call saurus.plugins` shows names and state. Restart one with `saurus api call server.plugin_restart '{"name":"counter"}'`.

The [protocol notes](docs/PLUGINS.md) cover lifecycle messages, recovery, and compatibility limits.

### Capture and shell completion

Use `-s` for a session, `-w` for a tab and `-b` for a pane. Tab numbers start at 1 in each session. For example, if two tabs in the same session have a pane called `logs`, these commands address the one in the second tab.

```sh
saurus capture -s build -w 2 -b logs --unwrap --trim
saurus block inspect -s build -w 2 logs --json
```

The same selection works for `send` and `send-key`. If the selection is ambiguous, the CLI lists the candidates and exits with status 3 before sending input. Inside a local pane, `saurus capture` uses the calling pane by default.

Use `--unwrap` to join soft-wrapped lines and `--trim` to remove trailing blank rows. Printed spaces are preserved. Plain CLI output ends with a newline. Use `--json` for the original content without an added newline. The choices for `--format` are `text`, `vt` and `html`. Add `--active` for just the live rows. The block method also accepts inclusive zero-based coordinates for a linear or rectangular selection.

```sh
saurus block call format '{"area":{"from":{"tag":"active","x":0,"y":0},"to":{"tag":"active","x":12,"y":2},"rectangle":true},"trim":true}'
```

For Zsh, initialize the completion system and run `source <(saurus completion zsh)`. For Bash use `source <(saurus completion bash)`. Replace `zsh` with `fish`, `powershell` or `nu` to print the other scripts. Saurus must be on PATH. Generating suggestions only reads the built-in command and method names.

### Terminal capabilities

Use **⌘↑** and **⌘↓** to jump between shell prompts in scrollback. You can also search for **Previous Prompt** or **Next Prompt** in the command palette. The Mac app preserves these positions when it reopens a terminal on a Saurus or Rex server that supplies prompt markers.

The packaged Saurus server loads the bundled hooks in its default interactive zsh sessions, including when started through a Homebrew symlink. Other shells need to emit OSC 133 prompt markers for these shortcuts to work. Existing shells keep their startup configuration until you start a new shell.

New shells start with `TERM=xterm-256color` by default. Use `saurus terminfo status` to inspect the choice or `saurus terminfo show` to read the source derived from Ghostty. Set `SAURUS_TERM` in the server environment to force another entry. Use `auto` for automatic selection.

- Preview changes with `saurus terminfo setup --dry-run --json`. The Mac app never runs setup automatically.
- `saurus terminfo setup --entry-only` compiles `xterm-saurus` into `~/.terminfo` with `tic`. Full `setup` also writes a managed SSH fragment in the Saurus configuration directory and adds an Include at the start of `~/.ssh/config`. New local panes then use the richer entry. SSH announces `xterm-256color` to destinations without a matching record. The probe checks the generated fragment separately, so account-specific overrides can affect the actual connection.
- `saurus terminfo host install user@host -- -p 2222` asks the destination to compile the entry under that account and records the host and resolved name. Other accounts on that machine may lack the entry. Use `host ls` and `host forget HOST` to manage records.
- `saurus terminfo remove` restores the user config and keeps the compiled entry available to existing terminals. The optional `--system` mode uses a system SSH include directory and needs root to make changes.

### Terminal canvas

Press ⇧⌘O for an overview of the current host. Drag on the background to select a group, then drag any selected pane to move it. Hold ⌘ while dragging to bypass alignment guides. Scroll or Option-drag to pan. Pinch or ⌘-scroll to zoom around the pointer. Space toggles a close-up of the selection. ⌘0 fits all panes. Tab and ⇧Tab step through panes. Return or a double-click opens a pane. Move to the upper right for controls, or press Escape to close the overview. Positions are stored locally by host. Previews sample the active terminal grid and leave ownership with the existing client.

The canvas follows the interface tint. Each preview uses your terminal theme and recolors its cached grid when you switch themes. Zoom in to see your chosen typeface, bold and italic styles, underlines and strikethroughs. At thumbnail size, colored strokes show the shape of the text.

### Local state and remote access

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

### Reopening a remote workspace

When you relaunch Saurus, it requests the saved tab and the other known session layouts together. To do this, the Mac keeps up to 128 session IDs per Rex host for 16 recent hosts. Each list belongs to the profile, host and endpoint that supplied it. The server provides the current labels, tabs and terminal contents. See the [startup measurements](docs/REMOTE-PERFORMANCE.md#reopening-a-saved-remote-host).

### Reconnecting after a drop

If a connection drops, Saurus retries the saved host. When it reaches the same endpoint in time, the window can resume its client on Saurus Server or Rex Server. A tab closed just before the drop can still be reopened with **⇧⌘T** while its undo timer is running. If another viewer deliberately took control of a terminal, that viewer keeps control.

Saurus Server holds a disconnected client for up to one minute and keeps at most 256 such clients. The app keeps its single-use reconnect token in memory and sends it only to the original endpoint. Use a matching remote helper for recovery over SSH. Choosing **Disconnect**, quitting Saurus or switching to a different endpoint starts a fresh client on the next connection. Running shells survive as long as their sessions and server stay alive.

### Copying files

Use `:` on the server side of a copy. With a native server connection, the command opens a temporary file pane in the first listed session and removes it when the copy ends. Use `-s` to choose a session. The server needs at least one session.

```sh
saurus -S machine.example.ts.net cp -s work report.pdf :report.pdf
saurus -S machine.example.ts.net cp -r :results ./results
```

If only a file download drops, `saurus cp` and Quick Look try once to continue from the last complete chunk. This works when the server still has the file open and agrees on the exact byte count. If recovery fails, retry the copy or reopen the preview. Saurus waits for the server to confirm success before replacing files in a download. It never automatically resends an upload.

### Open or share a service

With a remote session selected, use **Forward Port…** in the command palette. Enter a port, a `host:port` pair, or an HTTP or HTTPS URL. Use `8080:3000` to listen specifically on local port 8080 and connect to remote port 3000. For a running forward, press Return to open it or Option-Return to close it. **Close Port Forward…** lists the app’s forwards across all hosts. Saved ports in **Settings → Remote Hosts** still use the same port on both sides.

Use the following commands in separate terminals. Replace `HOST` with the remote endpoint, `SESSION` with the session label or ID, and `BLOCK` with a terminal label or ID. Keep the command running while using its URL. Press Ctrl-C to release the forward.

```sh
# Open the remote web app in this Mac’s browser.
./dist/saurus -S HOST forward open -s SESSION 'http://localhost:3000/docs?q=one#intro'

# Print a local URL for the service listening in a remote terminal.
./dist/saurus -S HOST forward open --url-only BLOCK

# Give the remote session a URL for a service running on this Mac.
./dist/saurus -S HOST forward share -s SESSION 3000
```

If several ports are listening in the terminal, select one by running `forward open` with a specific port. You can also supply a hostname or a bracketed IPv6 address with a port. Paths, queries and fragments stay in the generated URL. Forwarding leaves HTTPS certificates unchanged, so the certificate must be valid for the hostname used in the browser.

Both commands default to a free loopback port. Use `--port` for a fixed listening port. **Using `--bind '*'` exposes the listener to other machines that can reach it.** Over SSH, `open` and `share` need the remote `saurus` command and OpenSSH Unix socket forwarding. For explicit TCP or Unix socket mappings, use `forward new -L 8080:127.0.0.1:3000` or `-R` for the reverse direction.

### Recovering port forwards

On a native HTTPS or Unix socket connection, the forwarding helper registers the short hostname as its client label. If the control connection drops, the helper tries to resume its original client before reclaiming the session’s forwards by ID. Listeners keep their assigned ports. Reconnect any open connections to those ports. If the helper itself was killed, run the same fixed mapping again on that machine to reclaim the idle forward. Starting a new command with port 0 requests a new port.

If just the data connection drops after your program closes its sending side, Saurus tries to finish reading the reply from the original destination. While your program can still send data, Saurus closes the interrupted connection to avoid repeating any part of a request.

Use `./dist/saurus forward ls -A` to see all sessions. A disconnected helper appears as `away` while its client record exists. Saurus keeps that record for one minute. After expiry, `forward close -s SESSION --orphaned` removes abandoned forwards from that session. To close specific forwards, supply their short or full IDs. Use `forward close -s SESSION --all` to close every forward in that session, including live ones.

For Unix sockets, use an absolute path or `~/` on the server. Quote the mapping so your shell leaves the server path intact. The local side also accepts relative paths such as `./dist/saurus forward new -L './client.sock:~/service.sock'`. Native recovery applies to Rex and Saurus servers. SSH forwards use the system SSH client and follow its connection lifetime.

### Forward an SSH agent to a session

Only enable forwarding on a trusted server. Anyone able to access the socket as the remote account can ask your agent to sign requests while the connection is active. See [OpenSSH's forwarding guidance](https://man.openbsd.org/ssh_config#ForwardAgent) and the [Rex CLI reference](https://www.superlogical.com/rex/docs/reference/cli).

Run this on the machine with the agent. Replace `HOST` with the saved host or endpoint and `SESSION` with a session name or ID.

```sh
./dist/saurus -S HOST forward ssh-agent -s SESSION
```

It uses `SSH_AUTH_SOCK` by default. Add `--agent /absolute/path/to/socket` to choose a different agent. This is separate from the SSH login agent in Settings. Native HTTPS and Unix socket connections work with either Rex or Saurus. For `ssh://`, install the matching Saurus CLI on the remote host and start its server first. The dedicated OpenSSH connection lasts as long as the command runs.

One forward serves existing and new panes in that session. Moving a window switches its panes to the destination session's agent. Shells that override `SSH_AUTH_SOCK` keep their own setting. Panes launched by an older Saurus server need to be reopened under the updated server. Save your work before restarting a server.

Press Control-C to restore the server's usual agent. Starting a second forward replaces the first. A native client automatically retries a network interruption. If it exits unexpectedly, rerun the command to reclaim the idle forward, or use `./dist/saurus -S HOST forward ls -s SESSION` and `./dist/saurus -S HOST forward close -s SESSION ID`. A reclaimed forward can still list its original socket path. Connections use the agent selected by the current command.

### Saved hosts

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

### Home server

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

### Embedded Tailscale

Open **Settings → Server** or use `saurus server tailscale on --hostname my-mac`. Use `saurus server status --json` for sign-in and HTTPS status. Choose **Pair Device with QR Code…** in the menu bar, command palette or Server settings. The sheet follows sign-in, machine approval and HTTPS readiness. If needed, it links to the Tailscale console for [device approval](https://tailscale.com/docs/features/access-control/device-management/device-approval) and [HTTPS setup](https://tailscale.com/docs/how-to/set-up-https-certificates).

The first QR code, like `saurus server tailscale pair`, contains only the address. Devices that already have access can use it. **Create Pairing Code** creates a separate five-minute Saurus link. Keep that link private. On the other computer, use `saurus pair -`, paste the link and finish stdin. Only confirm if both devices show the same code. Opening the sheet alone never grants access.

To connect to a saved peer through this server, enable **Developer mode** and **Connect through this server’s Tailscale** in **Settings → Developer**. The CLI equivalent for owner-only access is `saurus server tailscale on --outbound`. Running `on` reapplies both outbound and member access flags every time. Each defaults to off. **Allow tailnet members grants shell access to other devices admitted by the tailnet.** Review the device list and network policy before changing it.

Saurus looks up known peer names and assigned Tailscale IPs using the embedded node. It can route HTTPS, SSH and file transfers through the local server. The destination still needs a valid certificate or trusted SSH host key. Disabling outbound closes existing routed streams. Use `saurus server tailscale off` to turn off the embedded node. Use `logout` while the node is on to sign out.

For startup use `saurus server start --tailscale --tailscale-hostname my-mac --tailscale-outbound`. For one-time enrollment use `--tailscale-auth-key-file FILE` or `-` for stdin. The `on` command spells this option `--auth-key-file`. Use an absolute path for a systemd service. Use a separate `SAURUS_HOME` for each coordination service to keep device identities and pairing approvals separate.

### Public and desktop status

Use `saurus api call server.status` for the public server response. Use `saurus server status --json` to include desktop configuration details and pending browser permissions on a local Saurus server. Terminal `title` and `pwd` report the program responsible for each update when available. The `pwd` field comes from a shell-supplied OSC 7 report. To query a running process’s working directory separately, use `saurus block call process -b BLOCK_ID`.

### Web clients

**Settings → Developer → Local API** shows the private Unix socket URL. Under **Web Client Origins**, you can add or remove sites allowed to initiate browser WebSocket connections. A website with access can run commands as you. Keep this list empty unless you trust every script served by the site. Changes apply on the next server restart, which ends running jobs. Save your work first.

For a single launch, repeat `--websocket-origin-pattern` with `server run` or `server start`. Use an exact HTTPS origin, an HTTP loopback origin, or a quoted one-level wildcard such as `'https://*.example.org'`. The port must match. Sites still need a reachable, authenticated transport. Adding a pattern does not open a separate listener.

### Audio

Both CLIs can use the network side of a Saurus audio block. The Mac bundle contains an experimental Core Audio plug-in. It stays inside the app until explicitly installed. The release tests load it in an isolated host and do not change system audio, capture the microphone or request permission.

Check the exact bundle and installation plan with `./dist/saurus microphone install --dry-run`. Installation with `sudo ./dist/saurus microphone install` adds both devices in `/Library/Audio/Plug-Ins/HAL/SaurusAudio.driver` and restarts Core Audio, briefly interrupting all audio. Repeating it with identical files leaves the service alone. The helper only accepts a driver matching the digest embedded at build time. The bundle is ad hoc signed and system-wide loading has not been verified. To remove it, remove that specific bundle as an administrator and restart the Mac.

With the driver loaded, choose **Saurus Microphone** in a recording app and use `saurus microphone send --wait -s demo input.wav` on the client. For the other direction, `saurus microphone access` requests macOS audio input permission for the server. Route playback to **Saurus Speaker** and run `saurus speaker record -s demo --duration 10s recorded.wav`. The server checks the virtual device identifiers, direction, format and transport. It never falls back to the physical microphone or automatically changes your system output. Only use these devices on a trusted system. Other programs can read virtual input or send sound to a virtual output.

#### Linux virtual devices

The Linux helper uses [pactl](https://man.archlinux.org/man/pactl.1.en) with the server user's local PulseAudio socket. The sound server must support [module-pipe-source](https://docs.pipewire.org/page_pulse_module_pipe_source.html) and [module-pipe-sink](https://docs.pipewire.org/page_pulse_module_pipe_sink.html). Leave `PULSE_SERVER` unset for the standard socket in `$XDG_RUNTIME_DIR/pulse/native`, or set it to a local `unix:/absolute/path` before starting Saurus. Audio data goes through named pipes in a private directory. No physical capture device is opened.

Run `saurus microphone send --wait -s demo input.wav` from the client. On the Linux host, select **Saurus Microphone** in the recording program. The sender waits for the program to start recording. Removing the source restores the original input if PulseAudio selected the virtual source automatically.

**While a client records the speaker, Saurus Speaker becomes the Linux user's default output.** Audio from other programs using that output can reach the listening client. Only allow trusted clients on that server. When recording ends, Saurus restores the previous default if the virtual speaker is still selected. It respects a different output chosen during recording. Existing playback streams pinned to another output must be switched in the playback program.

Set `SAURUS_PULSE_DEFAULT_SINK=0` before starting the server to select the speaker manually. Set `SAURUS_AUDIO=pipe` to use only the explicit pipes below. A missing sound server, unavailable pipe modules or a denied connection can be diagnosed with the session's `microphone status` or `speaker status`. A forced process kill can leave a sound module loaded.

#### Software pipes

The local software pipe works without installing a driver on either Mac or Linux.

Use two shells on a running session named `demo`. Start the first command on the server, then run the second from the connecting client.

```sh
./dist/saurus microphone listen -s demo received.wav
./dist/saurus microphone send -s demo --wait input.wav
```

The microphone takes mono, 16 kHz, 16-bit PCM. To send audio in the other direction, use a stereo, 48 kHz, 16-bit PCM WAV file.

```sh
./dist/saurus speaker play -s demo stereo.wav
./dist/saurus speaker record -s demo --duration 10s recorded.wav
```

Use `-` for raw little-endian PCM on stdin or stdout. Use a fresh filename for output. A stream ends when either end disconnects. A listener should trust the other clients on its server since another client can take control of an audio block. Check the block with `saurus microphone status -s demo` or `saurus speaker status -s demo`. Add `--json` to inspect the owner and streaming state.

### Linux service

Saurus runs a personal server under your Linux account. If two accounts use the same machine, add each SSH address as a separate host in **Settings → Remote Hosts**. For example, `ssh://alice@buildbox` and `ssh://bob@buildbox` open separate sets of sessions. Each account has its own server, Lua configuration and file permissions. Install the service under each account that needs it.

Rex also offers a [Login Server](https://www.superlogical.com/rex/docs/linux/login-server) that maps a caller to an allowed Linux account through one endpoint. Saurus does not implement that service.

Run `saurus server install --dry-run` to inspect a proposed [systemd socket](https://www.freedesktop.org/software/systemd/man/latest/systemd.socket.html) and user service. With an existing Linux binary in its permanent location, `saurus server install --user` enables socket activation at login. Leave off `--user` to also request [account lingering](https://www.freedesktop.org/software/systemd/man/latest/loginctl.html) for startup at boot. Optional daemon flags follow `--`, for example `-- --config /absolute/path/to/init.lua --max-sessions 12`. The socket uses the default Saurus profile. An existing standalone daemon must be stopped before the service can use that socket.

`saurus server uninstall` stops the managed server, ending its PTYs, and removes its units. It leaves account lingering as configured. The commands refuse to replace modified or unmanaged files. For a remote Linux machine with Saurus on its SSH PATH, append `ssh://user@host` before the optional daemon flags. The remote command asks for confirmation unless `--yes` or `--dry-run` is supplied. This does not distribute binaries or set up a system-wide package.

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

By default, Saurus recognizes authenticated [program resume reports](https://www.superlogical.com/rex/docs/build/program-resume) for Claude, Codex, Copilot, Crush, Gemini, OpenCode, Pi and Vibe. A rule can instead opt into inspecting the foreground command with `detect = true`. The [Lua example](examples/resume.lua) limits automatic detection to an argument-free `htop` under `~/code`, changes how Claude’s model flag is handled and removes Codex’s environment override. Check the example before copying the relevant rules to the server’s configuration.

```sh
./dist/saurus config check examples/resume.lua
./dist/saurus config check --json
./dist/saurus block call program_resume_records -b BLOCK_ID
```

The first command checks the example. The second prints the effective rules for your configured Lua file, including omitted rules and diagnostics. The last inspects a running terminal. Replace `BLOCK_ID` with its ID from `./dist/saurus block ls`.

Use `rex.set("resume.trust.codex", false)` to remove one default or `rex.set("resume.defaults", false)` to turn off all built-ins. Explicit whole rules remain active. Configure only programs, commands and directories you trust. **Kept arguments and environment values are stored in plaintext** in the server’s private `state.json` and visible in the block’s resume record. Avoid secrets. The server rechecks the rule, executable and directory before starting a program. Removing the rule or a required file falls back to a shell. Running as root or with `--restore=false` disables program resume.

## Build and verify

On macOS 15 or later use Xcode with Swift 6.2 or newer, Go with automatic toolchain support (module targets Go 1.27.4), and the usual macOS command line tools. First build downloads dependencies, including a pinned [libghostty Swift package](https://github.com/Lakr233/libghostty-spm) and a checksum-verified [libghostty-vt](https://lib.ghostty.org/vt/installing.html) archive.

```sh
./scripts/build.sh
./scripts/test.sh
./scripts/check_cli.sh
python3 scripts/check_server.py
SAURUS_TEST_DESKTOP_PLUGINS=1 python3 scripts/check_plugins.py
python3 scripts/check_prompts.py
python3 scripts/check_keymap.py
python3 scripts/check_routes.py
python3 scripts/check_diagnostics.py
./scripts/interop.sh
./scripts/coverage.sh
python3 scripts/compare.py
python3 scripts/check_keymap_cli.py
python3 scripts/check_split_cli.py
python3 scripts/check_lua.py
python3 scripts/check_lua_modules.py
python3 scripts/check_do.py
python3 scripts/check_action_queue.py
python3 scripts/check_events.py
python3 scripts/check_shared_grid.py
python3 scripts/check_lua_events.py
python3 scripts/check_resume.py
python3 scripts/check_config_reload.py
python3 scripts/check_resources.py
python3 scripts/check_input.py
python3 scripts/check_send_key.py
python3 scripts/check_agent_forward.py
python3 scripts/check_reconnect.py
python3 scripts/reverse.py
```

With Rex installed, `check_input.py` and `check_send_key.py` compare the bytes delivered to programs on disposable servers. To include the portable server, build it with `(cd server && CGO_ENABLED=0 go build -o ../.build/portable-cli .)` and set `SAURUS_PORTABLE="$PWD/.build/portable-cli"` for both checks.

Run `python3 scripts/check_rex_desktop.py` to check the packaged Saurus app against both servers. Add `--reference` to also launch separate hidden instances of the installed Rex app. The test uses disposable local sockets and checks which terminal receives each key after switches, renames, splits and a close from another client.

After `swift test` and `scripts/build.sh`, run `python3 scripts/check_reopen_input.py --reference` to compare typing immediately after ⇧⌘T in the two Mac apps. The test adds a 120 ms round trip and records the exact input and process IDs in temporary terminals.

After `swift test` and `scripts/build.sh`, run `python3 scripts/check_sidebar_header.py` to test the sidebar buttons with a live terminal on each server. Run `python3 scripts/check_action_context.py` to compare the two Mac clients’ command responses in isolated profiles.

The local build produces `dist/Saurus.app` and `dist/SaurusServer.app`. Both use the ten Mac icon sizes in [AppIcon.appiconset](Resources/AppIcon/AppIcon.appiconset). The [editable SVG and layers](Resources/AppIcon/svg) are included in the source archive. To change the artwork, replace the PNGs in the icon set and rebuild.

With Rex installed, run `python3 scripts/check_theme_palette.py --cross` to compare all 41 built-in themes across both Mac apps and both servers. This launches temporary copies with separate preferences. A program inside each terminal queries all 256 palette entries plus the foreground, background and cursor colors.

Run `python3 scripts/check_toolbar_layout.py --cross` to compare toolbar placement, sidebar toggles and split grids on both servers. The Mac comparison scripts use PyObjC to measure the hidden Rex window and open the disposable Saurus window at the same size.

Run `python3 scripts/check_sidebar_reflow.py --cross` to check both sidebar edges and pane styles against both servers. A foreground program records every terminal resize during each toggle.

Run `python3 scripts/check_tab_geometry.py` to compare the window buttons, horizontal tabs and sidebar rows in hidden copies of both Mac apps. This optional check needs PyObjC, Pillow, existing Screen Recording access and room for a 1098 × 707 point window. It captures only the temporary windows and deletes the images when the test ends.

Run `python3 scripts/check_pane_padding.py` with the same display and capture permissions to compare live terminal grid sizes, ANSI colors along the edges and program backgrounds in the pane header.

Run `python3 scripts/check_inactive_panes.py` to compare inactive split colors, opacity settings, and program background changes in light and dark mode.

Run `python3 scripts/check_terminal_settings.py --cross` for cursor and typography actions and `python3 scripts/check_font_settings.py --cross` for spacing, family, style and fallback changes. Both compare saved values and the cell dimensions each Mac app reports to both servers using temporary profiles.

The CLI tests need `jq`. The interoperability test also uses Python 3. The comparisons from `interop.sh` onward use Rex installed at the usual location, or `REX_CLI` set to its helper binary. The interoperability test directs the unmodified Rex CLI to a temporary Saurus server. Coverage checks method names, top-level input fields, invocation names and HTTP help on two isolated daemons. It reports known differences. The comparison script runs the same CLI checks against disposable instances of both servers. The reverse test uses Saurus as the client of a disposable Rex server and exercises the desktop bridge, Lua, file copy, forwarding and exit codes. By default, local builds use ad hoc signing and are unnotarized.

`uv run --script scripts/check_ssh.py` exercises OpenSSH with disposable credentials, an isolated AsyncSSH endpoint and a temporary SFTP root. The release script includes this test when `uv` is available. With the Rex helper installed, `SAURUS_TEST_DESKTOP_PASTE=1 uv run --script scripts/check_ssh.py` adds image transfers via SSH and a forwarded Rex socket. After building the tests, `python3 scripts/check_reorder.py` drives an isolated AppKit sidebar against both servers. `python3 scripts/check_swift_run.py` checks the development bundle on a temporary profile.

`dist/Saurus-setup.png`, `dist/Saurus-hosts.png` and `dist/Saurus-canvas.png` are offscreen renders of the native views with example data. `scripts/package-source.sh` packages the source, tests and documentation as `dist/Saurus-source.zip`. `scripts/release.sh` runs the build and tests, cross-compiles both Linux servers, and produces `dist/Saurus.zip`, `dist/appcast.xml` and `dist/SHA256SUMS`.

Updates use [Sparkle](https://sparkle-project.org/documentation/) with a signed feed and archive verification before extraction. The build creates a development Ed25519 seed in `.build/updates/ed25519`. Only the public key goes into the app. Keep that private file outside shared archives. Deleting it breaks update continuity for copies you already built. To keep a signing key outside the build tree, set `SAURUS_UPDATE_SEED_FILE` to the absolute path of an owner-only file containing the base64 seed. Use the same key for every build in a release series.

For a distribution build set `SAURUS_UPDATE_FEED` to your HTTPS appcast URL before building, `SAURUS_RELEASE_CHANNEL` to the release channel and `SAURUS_BUILD_NUMBER` to a unique increasing integer. The defaults use the local folder, Stable and Unix time in seconds. To combine channels, retain sibling archives such as `Saurus-stable.zip` and `Saurus-preview.zip`, then run `python3 scripts/appcast.py dist/Saurus-stable.zip dist/Saurus-preview.zip`. See [Sparkle publishing](https://sparkle-project.org/documentation/publishing/) before distributing builds. The scripts do not publish anything.

Run `scripts/linux.sh` on macOS to build both static Linux executables. It verifies pinned downloads of Zig 0.17.0 and the [libghostty-vt source and dependency archives](https://lib.ghostty.org/vt/installing.html). Keep `dist/Ghostty-LICENSE` alongside the binaries. `SAURUS_TEST_LINUX=1 scripts/linux.sh` on Apple Silicon also boots a disposable [Alpine Linux](https://alpinelinux.org/downloads/) guest with no network interface, shared folders or disks. It runs the Go tests, starts both servers and exercises PTY input, capture, keymaps and Lua. A non-root account tests program restart on ARM64. The AMD64 executables run through QEMU user mode. Downloads and build caches stay in `.build` and the Go cache.

The offline guest also tests the audio path with a private PulseAudio daemon and generated PCM. The fixture downloads checksum-pinned Alpine packages into the build cache. The two release binaries use the local `pactl` executable and do not bundle the fixture or its libraries.

For a portable server build use `cd server && CGO_ENABLED=0 go build -o saurus .`. Add `GOOS=linux GOARCH=arm64` or `GOOS=linux GOARCH=amd64` before `go build` to cross-compile.

For the Homebrew packages, set `SAURUS_SIGN_IDENTITY` to a Developer ID Application identity and `SAURUS_UPDATE_SEED_FILE` to a private release key. Run `scripts/build.sh --distribution` from a clean checkout. It builds universal, hardened `Saurus.app` and `SaurusServer.app` bundles in `dist/macos`. The second bundle gives the command-line server a place for its notarization ticket and supporting files. Signatures alone do not complete notarization. Submit each bundle in a ZIP to Apple, wait for acceptance, staple and validate each ticket, then create fresh ZIPs for Homebrew. The formula runs `saurus server run` as a user service only when requested.

The distribution build checks each Mach-O file for both arm64 and x86_64. To repeat the check after packaging, run `scripts/check-universal.sh dist/macos/Saurus.app dist/macos/SaurusServer.app`. Run the version check with `dist/macos/SaurusServer.app/Contents/MacOS/saurus --autostart=false version --json`. On Apple silicon, the native result is `darwin_arm64`. Forcing the Intel build to run under Rosetta can trigger [Apple’s macOS 28 compatibility warning](https://support.apple.com/en-us/102527) even when a native build is present.
