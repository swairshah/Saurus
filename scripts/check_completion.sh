#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "$PWD/.build/completion.XXXXXX")
trap 'rm -rf "$work"' EXIT
export HOME="$work" SAURUS_HOME="$work/state" SAURUS_SOCKET="$work/test.sock"
ln -s "${SAURUS_CLI:-$PWD/dist/saurus}" "$work/saurus"
export PATH="$work:/usr/bin:/bin"
for name in bash zsh fish powershell nu; do
  saurus completion "$name" >"$work/$name"
  test -s "$work/$name"
done
/bin/bash --noprofile --norc <<'BASH'
source "$HOME/bash"
COMP_WORDS=(saurus se)
COMP_CWORD=1
_saurus
[[ " ${COMPREPLY[*]} " == *" server "* ]] || exit 1
COMP_WORDS=(saurus -S test.invalid server ta)
COMP_CWORD=4
_saurus
[[ "${COMPREPLY[*]}" == tailscale ]] || exit 1
COMP_WORDS=(saurus keymap --re)
COMP_CWORD=2
_saurus
[[ "${COMPREPLY[*]}" == --request ]] || exit 1
COMP_WORDS=(saurus capture --format v)
COMP_CWORD=3
_saurus
[[ "${COMPREPLY[*]}" == vt ]] || exit 1
BASH
/bin/zsh -f <<'ZSH'
autoload -Uz compinit
compinit -D
source "$HOME/zsh"
[[ $_comps[saurus] == _saurus_words ]] || exit 1
compadd(){ print -l -- "$@" }
words=(saurus "")
CURRENT=2
_saurus_words | grep -qx window || exit 1
words=(saurus window "")
CURRENT=3
_saurus_words | grep -qx focus || exit 1
words=(saurus -S test.invalid api describe "")
CURRENT=6
_saurus_words | grep -qx session.attach || exit 1
words=(saurus run -- echo "")
CURRENT=5
[[ -z "$(saurus __complete run -- echo)" ]] || exit 1
ZSH
test ! -e "$SAURUS_HOME" && test ! -e "$SAURUS_SOCKET"
echo 'Bash and Zsh completed commands, flags and method names without starting a server.'
