# Terminal capabilities and canvas

Part of the [Saurus manual](../../README.md#manual).

## Terminal capabilities

Use **⌘↑** and **⌘↓** to jump between shell prompts in scrollback. You can also search for **Previous Prompt** or **Next Prompt** in the command palette. The Mac app preserves these positions when it reopens a terminal on a Saurus or Rex server that supplies prompt markers.

The packaged Saurus server loads the bundled hooks in its default interactive zsh sessions, including when started through a Homebrew symlink. Other shells need to emit OSC 133 prompt markers for these shortcuts to work. Existing shells keep their startup configuration until you start a new shell.

New shells start with `TERM=xterm-256color` by default. Use `saurus terminfo status` to inspect the choice or `saurus terminfo show` to read the source derived from Ghostty. Set `SAURUS_TERM` in the server environment to force another entry. Use `auto` for automatic selection.

- Preview changes with `saurus terminfo setup --dry-run --json`. The Mac app never runs setup automatically.
- `saurus terminfo setup --entry-only` compiles `xterm-saurus` into `~/.terminfo` with `tic`. Full `setup` also writes a managed SSH fragment in the Saurus configuration directory and adds an Include at the start of `~/.ssh/config`. New local panes then use the richer entry. SSH announces `xterm-256color` to destinations without a matching record. The probe checks the generated fragment separately, so account-specific overrides can affect the actual connection.
- `saurus terminfo host install user@host -- -p 2222` asks the destination to compile the entry under that account and records the host and resolved name. Other accounts on that machine may lack the entry. Use `host ls` and `host forget HOST` to manage records.
- `saurus terminfo remove` restores the user config and keeps the compiled entry available to existing terminals. The optional `--system` mode uses a system SSH include directory and needs root to make changes.

## Terminal canvas

Press ⇧⌘O for an overview of the current host. Drag on the background to select a group, then drag any selected pane to move it. Hold ⌘ while dragging to bypass alignment guides. Scroll or Option-drag to pan. Pinch or ⌘-scroll to zoom around the pointer. Space toggles a close-up of the selection. ⌘0 fits all panes. Tab and ⇧Tab step through panes. Return or a double-click opens a pane. Move to the upper right for controls, or press Escape to close the overview. Positions are stored locally by host. Previews sample the active terminal grid and leave ownership with the existing client.

The canvas follows the interface tint. Each preview uses your terminal theme and recolors its cached grid when you switch themes. Zoom in to see your chosen typeface, bold and italic styles, underlines and strikethroughs. At thumbnail size, colored strokes show the shape of the text.
