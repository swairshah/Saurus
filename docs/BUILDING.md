# Building Saurus

## From source

Run `./scripts/build.sh` and open **dist/Saurus.app** on this Mac. Use this optimized build for [remote terminal performance comparisons](REMOTE-PERFORMANCE.md#typing-through-a-truecolor-redraw). The local server starts on demand. The CLI lives in the bundle and is linked as **dist/saurus**.

For development, run `swift run` from the checkout. [Terminal color processing stays optimized](REMOTE-PERFORMANCE.md#saurus-dev) in this debug build. Saurus wraps SwiftPM’s executable in a development app in `.build/swift-run` before starting SwiftUI. This gives macOS notifications an app identity and includes the Ghostty resources, Sparkle and server helper. The first launch builds the helper. Subsequent launches reuse the signed app if its inputs are unchanged. Quit Saurus Dev with ⌘Q to return to your shell. Saurus Dev has separate app preferences and uses the same local server by default. It leaves `dist` alone.

## Build and verify

After a build, `python3 scripts/verify.py --tier fast` runs the end-to-end checks that need only `dist/saurus`. The other tiers are `rex` (needs the Rex CLI), `desktop` (needs a logged-in Mac session), `capture` (needs Screen Recording access) and `linux-vm`. `scripts/checks.toml` lists every check with its tier, and `python3 scripts/verify.py --list` prints them. A check that cannot run on this machine reports a skip, not a pass.

`scripts/release.sh` runs the release subset through the same runner and fails if any check is skipped, so it needs Rex and `uv`. Pass `--allow-partial` to let it skip what the machine cannot run. It builds and packages the ad-hoc signed app, not the `--distribution` build described below.

The commands below run individual checks by hand.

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

The local build produces `dist/Saurus.app` and `dist/SaurusServer.app`. Both use the ten Mac icon sizes in [AppIcon.appiconset](../Resources/AppIcon/AppIcon.appiconset). The [editable SVG and layers](../Resources/AppIcon/svg) are included in the source archive. To change the artwork, replace the PNGs in the icon set and rebuild.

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
