# Windows, tabs and panes

Part of the [Saurus manual](../../README.md#manual).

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

When an agent finishes or a terminal exits successfully, Saurus plays a [short chime](../../Sources/Saurus/Success.wav). A background pane gets a soft blue dot on its program icon. Visit that pane to clear the dot. In a split tab, visiting a different pane leaves the dot in place. A terminal that closes automatically can still sound the chime.

Use **Settings → Notifications → Program activity → Done** to preview the sound, choose another tone or turn off the tab indicator. These choices take effect in open windows. **Play sounds** and **Volume** apply across statuses. Closing a tab yourself does not play the completion sound.

Choose **Mute Tab** in the tab’s context menu to silence its alerts and exclude it from the Dock count. You’ll still see its status on the icon. The mute follows that tab across windows and relaunches. Turn off **Animate blocked tabs** under **Program activity** to keep the indicators still. In priority view, active tasks show the program’s message under its name and session.

When you close a pane, tab or session with work in progress, a blocked or failed task, a Done status or unread activity, Saurus lists the affected programs first. Click a program to visit its pane, press Return to close or Escape to cancel. A selection of tabs gets one confirmation. If an unopened tab in the selected session prints something new, **Close Other Tabs** waits for confirmation before closing the group. Visiting that pane clears the warning. Output already in its history when you connect does not trigger a warning. On Rex Server, Saurus can detect plain output only while it has a stream for that pane.

To see macOS banners from tools that send OSC 9 or OSC 777, enable **Settings → Notifications → Show terminal notifications** and allow notifications in macOS. While Saurus is inactive, messages can come from any unmuted tab, including a background session on Rex Server. Click a banner to focus the reporting pane in its current window. Older Saurus helpers can only report messages from visible terminals.

Enable **Settings → Interface → Show Back and Forward buttons** to put history controls in the sidebar or toolbar. Click to step through visits or press and hold to pick a destination. History remembers the focused pane and zoom, and skips panes that were closed.

Shift-click a tab in the same session to select the range from the focused tab. Use the sidebar or horizontal tab bar. Drag the selection, use its menu to mute or move the tabs, or press ⌥⌘W to close them. Move the selection with ⌃⇧↑ or ⌃⇧↓ to wrap around either end of the session. ⇧⌘T reopens one tab at a time, starting with the tab that had focus. Click a single tab or press Escape to clear the selection.

Drag a session heading to move its tabs as a group. Drag an individual tab up or down to change its position or move it into another session on the same host. Neighboring rows make room before you drop. A short drag back to the original position leaves the order unchanged. Click the heading to collapse or expand it. Clear the tab filter and leave Activity to use the full list for reordering.

The [light](../screenshots/workspace-light.png) and [dark](../screenshots/workspace-dark.png) screenshots show the sidebar with sample sessions. Tab shortcuts follow the sidebar across sessions and visible connected hosts. Quick Terminal stays separate. When the target tab is already open in a window on a different macOS Space, Saurus asks macOS to bring that window forward.

Press ⇧⌘T to reopen the newest pane, tab or session closed in this window. **Settings → Interface → Undo Close** controls how long the server keeps closed processes alive. The default is 1 minute. Saurus keeps your saved duration. Choose **Off** or a duration up to 5 minutes. You can also run **Change Undo Close Time** in the command palette and enter seconds.

Rex Server versions through API 32 support **Off** and a fixed hold of about a minute. On those versions, any positive duration enables that hold. API 33 and later accept the number of seconds you select. Disconnecting releases the held processes. If the process has expired, Saurus can reopen a single terminal tab with a fresh shell in its last known directory. It keeps up to 64 close records in window memory. That fallback never reruns the previous command or restores output.

You can start typing as soon as you press ⇧⌘T. Saurus holds your keys until the restored terminal is ready, even if it’s on another host. Selecting a different tab before the restore finishes discards those pending keys.

If another client on Rex Server closes and immediately restores a pane, tab or session you’re viewing, Saurus reconnects the display to the original shell. A hidden session keeps its saved terminal size and resumes output when you return.

In **Settings → Interface → Quick Terminal**, record a global shortcut and choose This Mac or a configured host. **Customize quick terminal** selects a display, pin edge, width, height and toolbar behavior. Choose Custom to adjust pane style and transparency independently. Escape hides the panel. The server keeps its **Quick Terminal** session. The screen sharing switch requests that macOS exclude the panel. Some capture apps may still record it.

Enable **Settings → Developer → New quick switcher** to search sessions, panes and reporting processes together with ⌘K or ⌘P. Status rows include the app, report ID, message and progress when available. Choosing one focuses its pane.

⌘N creates a session on the current host. ⌘T opens a tab in the current session. ⇧⌘N opens a new Mac window on the same host, session and tab. You can switch tabs independently in each window. If no window has a current tab, Saurus tries your last session. Quick Terminal stays separate.

Each Mac window remembers its own tab. You can keep typing there while another client switches tabs or opens a new one. If someone closes your tab, Saurus selects a surviving tab. When you move the selected tab to another session, the window follows it.
