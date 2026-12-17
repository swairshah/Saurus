#!/bin/bash
# Build a stapleable, headless Mac bundle. Keep Resources beside MacOS for
# the server's shell integration and the hash-pinned audio driver.
set -euo pipefail
source_app="${1:?Missing signed Saurus.app}"
bundle="${2:?Missing server bundle path}"
contents="$bundle/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp "$source_app/Contents/Helpers/saurus" "$contents/MacOS/"
ln -s saurus "$contents/MacOS/saurus-open"
for item in Saurus.icns SaurusAudio.driver GhosttyKit_GhosttyTerminal.bundle Ghostty-LICENSE GhosttyKit-LICENSE Themes-LICENSE QR-LICENSE ServerVersion.json; do
    ditto "$source_app/Contents/Resources/$item" "$contents/Resources/$item"
done
info="$contents/Info.plist"
plutil -create xml1 "$info"
for key in CFBundleIconFile CFBundleShortVersionString CFBundleVersion LSMinimumSystemVersion NSMicrophoneUsageDescription; do
    plutil -insert "$key" -string "$(plutil -extract "$key" raw "$source_app/Contents/Info.plist")" "$info"
done
plutil -insert CFBundleName -string 'Saurus Server' "$info"
plutil -insert CFBundleIdentifier -string 'local.saurus.server' "$info"
plutil -insert CFBundleExecutable -string saurus "$info"
plutil -insert CFBundlePackageType -string APPL "$info"
plutil -insert LSBackgroundOnly -bool true "$info"
if [[ "${3:-}" == --development ]]; then
    codesign --force --sign - "$bundle"
else
    codesign --force --sign "${SAURUS_SIGN_IDENTITY:?Set a Developer ID Application identity}" \
        --timestamp --options runtime "$bundle"
fi
codesign --verify --strict --deep "$bundle"
"$contents/MacOS/saurus" microphone install --dry-run
