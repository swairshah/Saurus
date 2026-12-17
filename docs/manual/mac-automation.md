# Finder, Shortcuts and AppleScript

Part of the [Saurus manual](../../README.md#manual).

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
