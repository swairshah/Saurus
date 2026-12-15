#!/bin/bash
# Opt-in, per-account artwork for the desktop. Never fetch art on launch or during a build.
set -euo pipefail
umask 077
commit=e2b970be51cc9e67fd16f2bfe064223f6a5c695a
repo=https://github.com/shuv1337/rex-rune.git
root="$HOME/Library/Application Support/Saurus/Program Icons"
pack="$root/rex-rune"
if [[ -f "$pack/REVISION" && "$(cat "$pack/REVISION")" == "$commit" && -f "$pack/NOTICE.md" ]] &&
   [[ "$(find "$pack/tiles" "$pack/glyphs" -name '*.png' -type f | wc -l)" -eq 312 ]]; then
    echo "The 156 program icons are already available at $pack."
    exit 0
fi
if [[ -e "$pack" ]]; then
    echo "A different or incomplete icon pack already exists at $pack. Move it aside before installing." >&2
    exit 1
fi
if ! command -v rsvg-convert >/dev/null; then
    echo 'Install librsvg to provide rsvg-convert (brew install librsvg).' >&2
    exit 1
fi
mkdir -p "$root"
stage=$(mktemp -d "$root/.saurus.XXXXXX")
trap 'rm -rf "$stage"' EXIT
git init -q "$stage/src"
git -C "$stage/src" remote add origin "$repo"
git -C "$stage/src" fetch -q --no-tags --depth=1 --filter=blob:none origin "$commit"
git -C "$stage/src" sparse-checkout init --cone
git -C "$stage/src" sparse-checkout set resources/program-icons
git -C "$stage/src" checkout -q --detach FETCH_HEAD
src="$stage/src/resources/program-icons"
out="$stage/pack"
mkdir -p "$out/tiles" "$out/glyphs"
cp "$src/NOTICE.md" "$out/"
printf '%s\n' "$commit" >"$out/REVISION"
printf '%s\n' "https://github.com/shuv1337/rex-rune/tree/$commit/resources/program-icons" >"$out/SOURCE"
count=0
for asset in "$src"/tiles/*.svg; do
    name=$(basename "$asset" .svg)
    [[ "$name" =~ ^[a-z0-9-]+$ ]]
    for layer in tiles glyphs; do
        path="$src/$layer/$name.svg"
        [[ -f "$path" && ! -L "$path" ]]
        rsvg-convert --width=108 --height=108 --output="$out/$layer/$name.png" "$path"
    done
    count=$((count + 1))
done
[[ "$count" -eq 156 ]]
mv "$out" "$pack"
echo "Installed $count program icons and glyphs in $pack."
echo "Artwork by Superlogical. See $pack/NOTICE.md for attribution and reuse information."
