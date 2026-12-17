# Command line

Part of the [Saurus manual](../../README.md#manual).

The examples on this page that start with `./dist/saurus` use the CLI link that a [source build](../BUILDING.md) creates. With the Homebrew CLI installed, run `saurus` instead.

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

## Capture and shell completion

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
