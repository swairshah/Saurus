# Contributing to Saurus

This page explains how to set up a checkout, build, run the tests and add a check. Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) first for a map of the code. [docs/BUILDING.md](docs/BUILDING.md) has the full list of build, comparison and release commands.

## What you need

For the app and the unit tests:

- **macOS 15 or later.** `Package.swift` sets this as the minimum platform.
- **Xcode with Swift 6.2 or newer.** `Package.swift` declares `swift-tools-version: 6.2`. The build scripts also call `xcrun clang`, `codesign`, `plutil` and `ditto`.
- **Go.** `server/go.mod` says `go 1.27.4` and has no separate `toolchain` line. An older Go that supports automatic toolchain selection downloads 1.27.4 on first use.
- **Network access for the first build.** SwiftPM fetches Sparkle and libghostty-spm, Go fetches its modules, and `scripts/ghostty-vt.sh` downloads the checksum-pinned libghostty-vt archive with `curl`.

For the end-to-end checks in `scripts/`:

- **Python 3.** Most checks use only the standard library.
- **`jq`** for `scripts/check_cli.sh`.
- **`uv`** for the checks that declare their own dependencies in a script header: `check_ssh.py` (asyncssh), `check_service_data.py` and `check_terminal_stream.py` (websocket-client). Run them with `uv run --script scripts/<name>.py`.
- **PyObjC** (the `AppKit` and `Quartz` modules) for the checks that measure Mac windows, and **Pillow** for `check_tab_geometry.py`.
- **Rex** for the comparison checks. The scripts look for the Rex CLI at `/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex`. Set `REX_CLI` to use a different path.

## Build and run

```sh
./scripts/build.sh      # optimized app in dist/Saurus.app, CLI linked as dist/saurus
swift run               # development app, "Saurus Dev", with separate preferences
```

`scripts/build.sh` builds the Swift app in release mode, builds the Go helper with `-tags ghostty`, assembles and signs `dist/Saurus.app` and `dist/SaurusServer.app`, and links `dist/saurus`. Most checks run against `dist/saurus`, so rebuild before running them.

To build only the server:

```sh
cd server
go build -tags ghostty -o saurus .       # needs .build/ghostty-vt.xcframework, see scripts/ghostty-vt.sh
CGO_ENABLED=0 go build -o saurus .       # portable build, no C library
```

## Unit tests

```sh
./scripts/test.sh
```

This script:

1. Fetches libghostty-vt if it is missing and builds and tests the audio driver.
2. Runs `swift test` and fails unless the output contains a passing Swift Testing summary.
3. Runs `go test -count=1 -race -tags ghostty ./...` and `go vet -tags ghostty ./...` in `server/`.
4. Runs `go test -count=1 ./...` again without the tag, so the portable build is tested too.

While working on one side you can run `swift test` from the root or `go test ./...` in `server/` directly. Swift tests are in `Tests/`. Go tests sit beside the code as `*_test.go`.

## End-to-end checks

`scripts/` holds the end-to-end checks, mostly named `check_<topic>.py`. Each one is a plain script that you run on its own, for example `python3 scripts/check_do.py`. It starts disposable servers in temporary directories and does not touch your own sessions.

`scripts/checks.toml` is the manifest of these checks. It has a `[[check]]` entry for each script, with the tier it belongs to, a timeout, how to invoke it and what it requires. The tiers say what a check needs beyond a built `dist/saurus`:

| Tier | Needs | Examples |
| --- | --- | --- |
| `fast` | Nothing else. These must pass on a machine without Rex. | `check_cli.sh`, `check_server.py`, `check_keymap.py` |
| `rex` | The Rex CLI. | `interop.sh`, `compare.py`, `check_do.py` |
| `desktop` | A logged-in GUI session. These launch disposable copies of the app or run filtered Swift tests, so `scripts/build.sh` and `scripts/test.sh` must have run first. Most also need Rex. | `check_rex_desktop.py`, `check_reorder.py` |
| `capture` | The same as `desktop`, plus Screen Recording permission for the terminal you run it from. | `check_tab_geometry.py`, `check_pane_padding.py` |
| `linux-vm` | Boots a Linux guest with Virtualization.framework. | `SAURUS_TEST_LINUX=1 scripts/linux.sh` |

`scripts/verify.py` runs the checks in the manifest:

```sh
python3 scripts/verify.py --list                 # print the selected checks and exit
python3 scripts/verify.py --tier fast            # run one tier
python3 scripts/verify.py --tier rex --keep-going
python3 scripts/verify.py --only check_keymap    # run one check by name
python3 scripts/verify.py --release              # only the checks scripts/release.sh runs
```

`--tier` takes `fast`, `rex`, `desktop`, `capture`, `linux-vm` or `all`, and can be repeated or given a comma-separated list. Each check runs in its own process group with its timeout. Exit status 0 is a pass, 77 is a skip and anything else is a failure. The run fails if any check fails. With `--strict` it also fails if any check is skipped. `--include-manual` also selects the checks marked `manual`, and `--verbose` shows each check's output as it runs. The runner refuses to start when the manifest and the `scripts/check_*` files disagree.

The comment at the top of `scripts/checks.toml` documents every key, including `requires` (programs without which a check is skipped), `modules` (Python modules it imports), `release` (whether `scripts/release.sh` runs it) and `manual` (a check that is only run on request).

`scripts/release.sh` runs the build, `scripts/test.sh` and a long list of these checks in order. It runs the Rex comparisons only when the Rex CLI is present and the SSH check only when `uv` is installed. Read it to see which checks are part of a release.

[docs/BUILDING.md](docs/BUILDING.md) and the end of [docs/PARITY.md](docs/PARITY.md) describe what individual checks cover and which options they take.

### Shared helpers

`scripts/lab/` is a small package of helpers for the checks. Because a check is run as `python3 scripts/check_x.py`, `scripts/` is on the import path and `from lab.server import endpoint` works without installing anything.

| Module | Provides |
| --- | --- |
| `lab.server` | The binary paths `SAURUS` and `REX`, `endpoint()` to run a server in a temporary home, and `skip()` and `require_rex()`. |
| `lab.bridge` | A JSON-lines client for `saurus bridge`, the same connection the Mac app uses. |
| `lab.net` | A Unix-socket proxy that delays, gates and meters traffic. |
| `lab.desktop` | Disposable, hidden copies of the Mac apps and their windows. |
| `lab.wait` | `wait_for()`, a polling helper. |

Older checks import the same names from `compare`, `reverse` and a few other scripts, which re-export them.

### Adding a check

1. Create `scripts/check_<topic>.py` with a one-line docstring that says what it checks.
2. Start servers with `lab.server.endpoint(SAURUS)`. It runs `server run` in a temporary home with a scrubbed environment and `--restore=false`, and yields a `request(...)` function that runs the CLI against that server. Do not connect to the default socket.
3. To compare with Rex, run the same steps against `endpoint(REX)` and compare the results. Call `require_rex()` first, or guard the Rex half, so the check does not crash on a machine without Rex.
4. Use `assert` or raise an exception on failure so the script exits with a non-zero status. Print one short line on success that says what passed.
5. If a prerequisite is missing, call `lab.server.skip("reason")`. It prints `SKIP: reason` and exits with status 77, which means skipped and not passed.
6. Use `lab.wait.wait_for()` in place of fixed sleeps.
7. If the check declares third-party Python packages, put them in a `# /// script` header so that `uv run --script` can install them.
8. Add a `[[check]]` entry for the script to `scripts/checks.toml`. Choose the least demanding tier that is true for it, set a timeout, and list what it needs under `requires` and `modules`. `scripts/verify.py` refuses to run while a `scripts/check_*` file is missing from the manifest.
9. If the check should gate a release, also add it to `scripts/release.sh` in the block that matches its requirements, and set `release = true` in the manifest.
10. If the check proves a compatibility claim, cite it in [docs/PARITY.md](docs/PARITY.md).

## Commit messages

The history uses Conventional Commits in one line:

```
type(scope): what changed, written from the user's point of view
```

- **Types in use:** `fix`, `feat`, `test`, `docs`, `perf`, and occasionally `refactor`, `build` and `chore`.
- **Scopes in use:** the area of the product, such as `mac`, `server`, `cli`, `lua`, `bridge`, `copy`, `agents`, `terminal`, `shortcuts`, `palette`, `themes`, `parity` and `remote`.
- **Subject:** lower case after the colon, imperative mood, no full stop. Subjects are descriptive and say what the user or developer gets. The median length is about 76 characters and the longest is 104.

Examples from the log:

```
fix(cli): preserve sandbox errors when an agent cannot reach the server socket
test(agents): exercise Lua splits through Codex, Pi and OpenCode in isolated profiles
docs(agents): explain Lua targeting, hook permissions and shared skills
```

## Version numbers

The app and the server carry the same version string in two places:

- `CFBundleShortVersionString` in `scripts/Info.plist`
- `const version` in `server/wire.go`

Change both in the same commit. `TestServerVersionMatchesApp` in `server/protocol_test.go` fails when they differ. The app reports the first as its own version, and the server reports the second in `welcome` and in `saurus version`.

`apiRevision` in `server/protocol.go` is a different number. It is the public API revision that the server advertises, and it changes only when the wire protocol changes.

## Documentation

- User-facing behaviour goes in the matching page under [docs/manual](docs/manual). The README stays short and links to those pages.
- Compatibility claims and how they were checked go in [docs/PARITY.md](docs/PARITY.md).
- A new bundled dependency or asset needs a row in [docs/THIRD_PARTY.md](docs/THIRD_PARTY.md).
- Write one sentence per line in new prose paragraphs where that is practical, so that diffs stay small.
