# Choose the local server

Part of the [Saurus manual](../../README.md#manual).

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
