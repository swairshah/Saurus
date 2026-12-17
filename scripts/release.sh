#!/bin/bash
# =============================================================================
# SCOPE: this script verifies and packages the AD-HOC SIGNED build.
#
# It runs `scripts/build.sh` with no arguments, so everything it tests, zips and
# hashes is dist/Saurus.app signed with `--sign -`. It does NOT build, test,
# notarize or package the Developer ID build that `scripts/build.sh
# --distribution` writes to dist/macos/. The Saurus.zip, appcast.xml and
# SHA256SUMS written here describe the ad-hoc build only. A pass here says
# nothing about the notarized artifacts; see docs/BUILDING.md for those steps.
# =============================================================================
#
# usage: scripts/release.sh [--allow-partial]
#
# The checks are the entries marked `release = true` in scripts/checks.toml,
# run in that file's order by scripts/verify.py. A release needs the Rex CLI
# and uv, and treats any skipped check as a failure. With --allow-partial it
# skips what the machine cannot run and reports those checks as skipped.
set -euo pipefail
cd "$(dirname "$0")/.."
allow_partial=0
for arg in "$@"; do
  case "$arg" in
    --allow-partial) allow_partial=1 ;;
    *) echo "usage: scripts/release.sh [--allow-partial]" >&2; exit 2 ;;
  esac
done
rex="${REX_CLI:-/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex}"
if [[ "$allow_partial" == 0 ]]; then
  [[ -x "$rex" ]] || {
    echo "release.sh: the Rex CLI is not executable at $rex. Install Rex, set REX_CLI, or pass --allow-partial." >&2
    exit 1
  }
  command -v uv >/dev/null 2>&1 || {
    echo "release.sh: uv is not installed (check_ssh.py needs it). Install uv or pass --allow-partial." >&2
    exit 1
  }
fi
scripts/build.sh
codesign --verify --strict --deep dist/Saurus.app
SAURUS_ACTIONS_REPORT="$PWD/dist/Saurus-actions.json" \
  SAURUS_CANVAS_RENDER="$PWD/dist/Saurus-canvas.png" \
  SAURUS_SIDEBAR_RENDER="$PWD/dist/Saurus-sidebar.png" \
  SAURUS_SETUP_RENDER="$PWD/dist/Saurus-setup.png" \
  SAURUS_HOST_RENDER="$PWD/dist/Saurus-hosts.png" scripts/test.sh
verify=(python3 scripts/verify.py --release --verbose)
if [[ "$allow_partial" == 0 ]]; then verify+=(--strict); fi
"${verify[@]}"
if [[ -x "$rex" ]]; then
  dist/saurus microphone install --dry-run
fi
scripts/linux.sh
scripts/package-source.sh
cd dist
ditto -c -k --keepParent Saurus.app Saurus.zip
unzip -tq Saurus.zip
python3 ../scripts/appcast.py Saurus.zip
shasum -a 256 appcast.xml Saurus.zip Saurus-source.zip saurus-linux-arm64 saurus-linux-amd64 Ghostty-LICENSE QR-LICENSE Saurus-actions.json Saurus-canvas.png Saurus-hosts.png Saurus-setup.png Saurus-sidebar.png > SHA256SUMS
shasum -a 256 -c SHA256SUMS
