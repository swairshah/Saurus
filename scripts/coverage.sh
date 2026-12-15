#!/bin/bash
# Compare discovery names only. A match here says nothing about the method's
# semantics. The integration tests exercise a smaller set of real operations.
set -euo pipefail
cd "$(dirname "$0")/.."
export LC_ALL=C
s="${SAURUS_CLI:-$PWD/dist/saurus}"
r="${REX_CLI:-/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex}"
test -x "$s" && test -x "$r" || { echo "Build Saurus and supply REX_CLI" >&2; exit 1; }
lab=$(mktemp -d /tmp/saurus-compare.XXXXXX)
export SAURUS_HOME="$lab" SAURUS_CONFIG="$lab/init.lua" SAURUS_SOCKET="$lab/server.sock"
"$s" server run >"$lab/server.log" 2>&1 &
pid=$!
trap 'kill -TERM "$pid" 2>/dev/null || true; wait "$pid" || true; rm -rf "$lab"' EXIT
for i in {1..100}; do [[ -S "$SAURUS_SOCKET" ]] && break; sleep .05; done
test -S "$SAURUS_SOCKET"
"$r" api list -q | sort -u >"$lab/reference"
"$s" api list -q | sort -u >"$lab/saurus"
printf 'Reference names    %s\n' "$(wc -l <"$lab/reference")"
printf 'Shared names       %s\n' "$(comm -12 "$lab/reference" "$lab/saurus"|wc -l)"
echo 'Missing from Saurus'
comm -23 "$lab/reference" "$lab/saurus"
