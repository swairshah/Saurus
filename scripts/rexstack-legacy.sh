#!/bin/sh
# Provide the private CLI to rex-stack jobs started by a pre-rexd Saurus server.
set -eu
if [ "${0##*/}" = rexstack ]; then
    bin=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
    root=${bin%/data/rexd/plugins/tornikegomareli.rex-stack/bin}
    [ "$bin" != "$root" ] && [ -x "$root/bin/rex" ] || exit 1
    export SAURUS_HOME="${root%/rexd}"
    export SAURUS_SOCKET="${SAURUS_SOCKET:-$SAURUS_HOME/server.sock}"
    export REX_BIN_DIR="$root/bin" REXD_REX="$root/bin/rex" PATH="$root/bin:$PATH"
    export REX_CONFIG="${SAURUS_CONFIG:-$HOME/.config/saurus/init.lua}"
    export XDG_DATA_HOME="$root/data" XDG_STATE_HOME="$root/state"
    unset REX_SERVER REX_CLIENT SAURUS_SERVER SAURUS_CLIENT
    if [ -n "${SAURUS_BLOCK:-}" ]; then export REX_BLOCK="$SAURUS_BLOCK"; fi
    exec "$bin/rexstack.saurus-original" "$@"
fi

root="${SAURUS_HOME:-$HOME/.local/state/saurus}/rexd"
tool="$root/data/rexd/plugins/tornikegomareli.rex-stack/bin/rexstack"
orig="$tool.saurus-original"
[ -f "$tool" ] && [ ! -L "$tool" ] && [ -x "$tool" ] || { echo 'Missing rex-stack installation' >&2; exit 1; }
case "${1:-}" in
    --remove)
        cmp -s "$0" "$tool" && [ -f "$orig" ] && [ ! -L "$orig" ] || exit 1
        mv -f "$orig" "$tool"
        ;;
    --install)
        [ -L "$root/bin/rex" ] && [ -x "$root/bin/rex" ] || exit 1
        if cmp -s "$0" "$tool"; then test -x "$orig"; exit; fi
        tmp=$(mktemp "$tool.XXXXXX")
        trap 'rm -f "$tmp"' EXIT
        cat "$0" > "$tmp"
        chmod 700 "$tmp"
        ln "$tool" "$orig"
        mv -f "$tmp" "$tool"
        ;;
    *) echo "Usage: $0 --install | --remove" >&2; exit 2 ;;
esac
