#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build dist
stage="$(mktemp -d "$PWD/.build/package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/Saurus.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
swift build -c release
./scripts/ghostty-vt.sh
(cd server && go build -tags ghostty -trimpath -o "$app/Contents/Helpers/saurus" .)
cp .build/release/Saurus "$app/Contents/MacOS/Saurus"
ditto .build/release/GhosttyKit_GhosttyTerminal.bundle "$app/Contents/Resources/GhosttyKit_GhosttyTerminal.bundle"
cp scripts/Info.plist "$app/Contents/Info.plist"
if [ ! -e .build/Saurus.icns ] || [ scripts/icon.swift -nt .build/Saurus.icns ]; then
    swift scripts/icon.swift
    iconutil -c icns .build/Saurus.iconset
fi
cp .build/Saurus.icns "$app/Contents/Resources/"
cp -f .build/checkouts/libghostty-spm/LICENSE "$app/Contents/Resources/GhosttyKit-LICENSE"
cp -f .build/checkouts/libghostty-spm/Sources/GhosttyTheme/LICENSE "$app/Contents/Resources/Themes-LICENSE"
codesign --force --sign - "$app/Contents/Helpers/saurus"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [ -e dist/Saurus.app ]; then mv dist/Saurus.app "$stage/previous.app"; fi
if ! mv "$app" dist/Saurus.app; then
    if [ -e "$stage/previous.app" ]; then mv "$stage/previous.app" dist/Saurus.app; fi
    exit 1
fi
ln -sfn Saurus.app/Contents/Helpers/saurus dist/saurus
echo "$PWD/dist/Saurus.app"
