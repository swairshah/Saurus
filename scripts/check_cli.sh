#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
s="${SAURUS_CLI:-$PWD/dist/saurus}"
lab=$(mktemp -d /tmp/saurus-cli.XXXXXX)
unset SAURUS_BLOCK REX_CLIENT REX_SESSION REX_BLOCK REX_SERVER
export HOME="$lab" ZDOTDIR="$lab" XDG_CONFIG_HOME="$lab/config" SHELL=/bin/zsh
export SAURUS_HOME="$lab" SAURUS_CONFIG="$PWD/examples/init.lua" SAURUS_SOCKET="$lab/server.sock"
"$s" server run --state-dir "$lab/state" --listen "unix://$SAURUS_SOCKET" --config "$SAURUS_CONFIG" --max-sessions 1 --max-windows 4 --max-panes 2 --no-fs --restore=false --exit-empty >"$lab/log" 2>&1 &
pid=$!
cleanup(){
 kill -TERM "$pid" 2>/dev/null || true
 wait "$pid" || true
 cat "$lab/log"
 rm -rf "$lab"
}
trap cleanup EXIT
for i in {1..100}; do [[ -S "$SAURUS_SOCKET" ]] && break; sleep .05; done
test -S "$SAURUS_SOCKET"
"$s" new work --shell=none --json -- /bin/cat >"$lab/new"
first=$(jq -er .block_id "$lab/new")
# rexd discovers the API and config even when it passes an explicit socket.
"$s" --autostart=false version --json |jq -e '.rex_version != "" and .api_revision >= 24' >/dev/null
test "$("$s" --autostart=false ls -q --short=false)" = "$(jq -er .session_id "$lab/new")"
"$s" -S "unix://$SAURUS_SOCKET" keymap --json |jq -e --arg path "$SAURUS_CONFIG" '.config.path==$path' >/dev/null
"$s" -S "unix://$lab/missing.sock" --autostart=false config check "$SAURUS_CONFIG" >/dev/null
code=0
"$s" -S "unix://$lab/missing.sock" --autostart=false ls -q >"$lab/result" 2>&1 || code=$?
test "$code" = 4
second=$("$s" split -b "$first" --shell=none --label target --json -- /bin/cat |jq -er '.block_id')
if "$s" new other --shell=none -- /bin/cat >"$lab/result" 2>&1; then exit 1; fi
grep -q "maximum number of sessions" "$lab/result"
if "$s" split -b "$first" --shell=none -- /bin/cat >"$lab/result" 2>&1; then exit 1; fi
grep -q "maximum number of panes" "$lab/result"
"$s" move "$first" below target --ratio 40 >"$lab/result"
"$s" resize "$first" --direction vertical --ratio 45 >"$lab/result"
"$s" swap target "$first" >"$lab/result"
"$s" session inspect work --json |jq -e --arg id "$first" '.windows[0].layers[0].layout.split | .ratio==0.45 and .before.block_id==$id' >/dev/null
"$s" do -e 'return rex.exec({"/bin/echo","ready"}).stdout' |grep -q ready
"$s" do -s work examples/jobs.lua |jq -e '.echo == "Saurus\n" and (.folder | length > 0)' >/dev/null
"$s" do -s work -w 1 -b target -e 'return rex.block_id' |jq -e --arg b "$second" '.==$b' >/dev/null
if "$s" do -s absent -e 'return 1' >"$lab/result" 2>&1; then exit 1; fi
"$s" keymap --json |jq -e '.actions[] | select(.name=="work_pair" and .title=="New Editor and Shell Tab")' >/dev/null
"$s" keymap --raw-config |jq -e '.actions.work_pair.title=="New Editor and Shell Tab"' >/dev/null
code=0
"$s" run --shell=none --wait --json -- /bin/sh -c 'exit 9' >"$lab/created" || code=$?
test "$code" = 9
jq -e '.block_id|startswith("block:")' "$lab/created" >/dev/null
keep=$("$s" run --shell=none --keep-open --json -- /bin/sh -c 'exit 7'|jq -er '.block_id')
code=0
"$s" wait "$keep" --for 2s --json >"$lab/exit" || code=$?
test "$code" = 7
jq -e '.exit_code==7' "$lab/exit" >/dev/null
"$s" wait work --for 3s >"$lab/ended" &
waiter=$!
sleep .15
"$s" kill work >/dev/null
wait "$waiter"
sleep 1
test -S "$SAURUS_SOCKET"
"$s" api call server.version >/dev/null
sleep 9.3
test -S "$SAURUS_SOCKET"
for i in {1..60}; do [[ ! -S "$SAURUS_SOCKET" ]] && break; sleep .05; done
[[ ! -S "$SAURUS_SOCKET" && ! -e "$lab/state/state.json" && -f "$lab/state/lock" ]]
echo "Native CLI layout, sample Lua configuration, server flags and exit-status tests passed."
