#!/bin/bash
# Copy only the user's local Rex image resources. Never run during packaging.
set -euo pipefail
umask 077
app="${1:-/Applications/Rex.app}"
source="$app/Contents/Resources/SuperBlockIcons_SuperBlockIcons.bundle/Contents"
root="$HOME/Library/Application Support/Saurus/Program Icons"
revision=$(plutil -extract CFBundleVersion raw "$source/Info.plist")
[[ "$revision" =~ ^[0-9]+$ && -s "$source/Resources/Assets.car" ]] || exit 1
mkdir -p "$root"
destination="$root/Rex-$revision.bundle"
if [[ ! -e "$destination" ]]; then
    stage=$(mktemp -d "$root/.import.XXXXXX")
    trap 'rm -rf "$stage"' EXIT
    mkdir -p "$stage/Contents/Resources"
    cp "$source/Info.plist" "$stage/Contents/"
    cp "$source/Resources/Assets.car" "$stage/Contents/Resources/"
    mv "$stage" "$destination"
fi
cmp "$source/Resources/Assets.car" "$destination/Contents/Resources/Assets.car"
echo "Rex program icons are available at $destination."
