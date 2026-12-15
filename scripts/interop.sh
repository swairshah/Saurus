#!/bin/bash
# Exercise the unmodified Rex CLI against a private Saurus daemon.
set -euo pipefail
cd "$(dirname "$0")/.."
s="${SAURUS_CLI:-$PWD/dist/saurus}"
r="${REX_CLI:-/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex}"
test -x "$s" && test -x "$r" || { echo "Build Saurus and supply REX_CLI" >&2; exit 1; }
unset SAURUS_BLOCK REX_SESSION REX_BLOCK REX_CLIENT REX_SERVER
lab=$(mktemp -d /tmp/saurus-check.XXXXXX)
export SAURUS_HOME="$lab" SAURUS_CONFIG="$lab/init.lua" SAURUS_SOCKET="$lab/server.sock"
"$s" server run >"$lab/server.log" 2>&1 &
pid=$!
finish() {
    kill -TERM "$pid" 2>/dev/null || true
    wait "$pid" || true
    cat "$lab/server.log"
    rm -rf "$lab"
}
trap finish EXIT
for i in {1..100}; do test -S "$SAURUS_SOCKET" && break; sleep .05; done
test -S "$SAURUS_SOCKET"
rex_test() { "$r" -S "unix://$SAURUS_SOCKET" --autostart=false --timeout=4s "$@"; }
rex_test new interop --shell=none --json -- /bin/cat >"$lab/result"
sid=$("$s" ls --json | jq -er '.sessions[] | select(.label=="interop")|.session_id')
rex_test ls --json | grep -q "$sid"
rex_test session inspect "$sid" --json >"$lab/result"
rex_test window ls -s "$sid" --json >"$lab/result"
first=$("$s" block ls -s "$sid" --json | jq -er '.blocks[0].block_id')
rex_test split -b "$first" --split below --ratio 30 --shell=none --json -- /bin/cat >"$lab/result"
second=$("$s" block ls -s "$sid" --json | jq -er '.blocks[1].block_id')
rex_test send -b "$second" 'saurus-rex-界'
rex_test send-key -b "$second" Enter
for i in {1..40}; do
    rex_test capture -b "$second" --trim >"$lab/result"
    grep -q 'saurus-rex-界' "$lab/result" && break
    sleep .05
done
grep -q 'saurus-rex-界' "$lab/result"
! rex_test capture -b "$first" --trim | grep -q 'saurus-rex-界'
rex_test capture -b "$second" --format=html >"$lab/html"
grep -q 'saurus-rex-' "$lab/html"
rex_test api call session.list >"$lab/result"
grep -q "$sid" "$lab/result"
mkdir -p "$lab/original/child"
printf 'A test of file transfers.\n' > "$lab/original/child/sample.txt"
ln -s child/sample.txt "$lab/original/sample"
rex_test cp -r "$lab/original" ":$lab/received"
cmp "$lab/original/child/sample.txt" "$lab/received/child/sample.txt"
rex_test cp -r ":$lab/received" "$lab/download"
cmp "$lab/original/child/sample.txt" "$lab/download/child/sample.txt"
test "$(readlink "$lab/download/sample")" = child/sample.txt
"$s" cp -r "$lab/original" ":$lab/native"
"$s" cp -r ":$lab/native" "$lab/roundtrip"
cmp "$lab/original/child/sample.txt" "$lab/roundtrip/child/sample.txt"
code=0
rex_test run -s interop --wait --shell=none --json -- /bin/sh -c 'exit 9' >"$lab/wait" 2>"$lab/wait-errors" || code=$?
test "$code" = 9 || { cat "$lab/wait-errors"; echo "expected child status 9, got $code"; exit 1; }
python3 scripts/check_forwards.py "$s" "$r"
echo "Rex CLI interop passed for session creation, listing, inspection, window listing, splitting, input, Enter, text and HTML capture, API calls, and recursive file transfers."
