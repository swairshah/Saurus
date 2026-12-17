# Terminal settings, updates and diagnostics

Part of the [Saurus manual](../../README.md#manual).

## Terminal settings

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

## App updates

**Settings → Server → Server Version** compares the running server with the helper included in this app. The Server section also shows which API revision they share. **About Saurus** and the menu bar show a shorter summary. Use **Copy Version Info** to include both builds. Older servers may report a version without a build date. In that case Saurus shows **Build unknown**. Checking the version leaves active sessions running.

In **Settings → General**, choose Stable, Preview or Snapshot. Preview also includes Stable. Snapshot includes all three. The info button opens the schedule and download options. Newly built copies check hourly when a feed is present and default to notifying you. Automatic installation waits until the app's windows have been out of sight for three seconds. The server and its terminal processes continue running. Restarting the server to use a different daemon binary ends its current terminals.

This build reads a signed `appcast.xml` beside Saurus.app. If you move the app, Control-click the version card and choose **Choose Update Folder…** to point it at the folder with the feed and matching ZIP files. A short-lived helper serves files on loopback while the updater needs them. There is no public Saurus feed. An empty folder skips scheduled checks.

With the Mac app connected, use `./dist/saurus do client.update.status` or `./dist/saurus do client.update.check`. The local client also supports `client.update.accept`, `client.update.accept_when_idle`, `client.update.install`, `client.update.set_automation` with `level` set to `notify`, `download` or `install`, and `client.update.set_channel` with `channel` set to `stable`, `preview` or `snapshot`.

## Diagnostics

Choose **Window → Saurus Diagnostics**. Use the info button to open the inspector.

- **Saurus Binary** shows the helper location, launch command and SHA-256.
- **Saurus Server** shows the status and recent log output. Clearing the view preserves the file. Stopping the server terminates local jobs in every connected window. Starting again restores the layout with new shells.
- **Saurus API** opens a separate connection to the selected host. Try `server.version` with a blank payload, then expand the call to read the response. A blank field omits the payload. Enter `{}` to send an empty object. Calls execute on the chosen host and can change state. Responses and events may contain terminal data.
- **SaurusSync** lists the active terminal settings, hosts, sessions and watched panes.
- **Network** records timing, method names and byte counts between the app and helper. Recording starts on demand. Record from Launch applies on the next launch. Clear removes the in-memory history.
- **GPU** samples device utilization and reports the memory allocated by the app’s Metal device.
