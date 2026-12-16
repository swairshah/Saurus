#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
products="$PWD/.build/release"
destination="$PWD/dist"
running=0
if [[ "${1:-}" == --swift-run ]]; then
    running=1
    products="$(dirname "$2")"
    shift 2
    destination="$PWD/.build/swift-run/$(basename "$products")"
    if [[ "${SAURUS_TEST_SWIFT_RUN:-}" == 1 ]]; then destination="$destination/Test"; fi
    executable="$destination/Saurus.app/Contents/MacOS/Saurus"
    if [[ -x "$executable" && ! "$products/Saurus" -nt "$executable" ]] &&
       cmp -s "$products/Saurus_Saurus.bundle/Contents/Resources/ColorSchemes.json" \
         "$destination/Saurus.app/Contents/Resources/Saurus_Saurus.bundle/Contents/Resources/ColorSchemes.json" &&
       [[ -z "$(find server audio scripts -type f ! -name '*.pyc' ! -name '*.py' -newer "$executable" -print -quit)" ]] &&
       codesign --verify --strict --deep "$destination/Saurus.app" 2>/dev/null; then
        echo "Starting Saurus Dev. Quit with ⌘Q to return to this shell."
        exec "$executable" "$@"
    fi
    echo 'Preparing Saurus development app and server helper…'
fi
mkdir -p "$destination"
stage="$(mktemp -d "$PWD/.build/package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/Saurus.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
if [[ "$running" == 0 ]]; then
    swift build -c release
fi
./scripts/ghostty-vt.sh
audio="$app/Contents/Resources/SaurusAudio.driver"
scripts/audio-driver.sh "$audio"
digest="$(cd "$audio" && shasum -a 256 Contents/Info.plist Contents/MacOS/SaurusAudio Contents/_CodeSignature/CodeResources | awk '{print $1}' | shasum -a 256 | cut -d' ' -f1)"
stamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
(cd server && go build -tags ghostty -trimpath -ldflags "-X main.driverDigest=$digest -X main.buildTimestamp=$stamp" -o "$app/Contents/Helpers/saurus" .)
cp "$products/Saurus" "$app/Contents/MacOS/Saurus"
ditto "$products/GhosttyKit_GhosttyTerminal.bundle" "$app/Contents/Resources/GhosttyKit_GhosttyTerminal.bundle"
ditto "$products/Saurus_Saurus.bundle" "$app/Contents/Resources/Saurus_Saurus.bundle"
info="$app/Contents/Info.plist"
cp scripts/Info.plist "$info"
if [[ "$running" == 1 ]]; then
    plutil -replace CFBundleIdentifier -string local.saurus.development "$info"
    plutil -insert CFBundleDisplayName -string "Saurus Dev" "$info"
    if [[ "${SAURUS_TEST_SWIFT_RUN:-}" == 1 ]]; then
        plutil -replace CFBundleIdentifier -string local.saurus.development.test "$info"
        plutil -replace CFBundleDisplayName -string "Saurus Launch Check" "$info"
    fi
fi
framework=$(echo .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-*/Sparkle.framework)
test -d "$framework"
mkdir -p "$app/Contents/Frameworks"
ditto "$framework" "$app/Contents/Frameworks/Sparkle.framework"
cp .build/artifacts/sparkle/Sparkle/LICENSE "$app/Contents/Resources/Sparkle-LICENSE"
if [[ -n "${SAURUS_UPDATE_SEED_FILE:-}" ]]; then
    update_key=$(swift scripts/update-key.swift "$SAURUS_UPDATE_SEED_FILE")
else
    update_key=$(swift scripts/update-key.swift .build/updates/ed25519 --generate)
fi
build="${SAURUS_BUILD_NUMBER:-$(date +%s)}"
track="${SAURUS_RELEASE_CHANNEL:-stable}"
[[ "$build" =~ ^[1-9][0-9]*$ ]] || { echo 'Expected a positive numeric build number' >&2; exit 1; }
case "$track" in stable|preview|snapshot) ;; *) echo 'Unknown release channel' >&2;exit 1;; esac
plutil -replace CFBundleVersion -string "$build" "$info"
plutil -insert SUPublicEDKey -string "$update_key" "$info"
plutil -insert SaurusReleaseChannel -string "$track" "$info"
if [[ "$running" == 0 && -n "${SAURUS_UPDATE_FEED:-}" ]]; then
    [[ "$SAURUS_UPDATE_FEED" == https://* ]] || { echo 'Use an HTTPS appcast URL' >&2;exit 1; }
    plutil -insert SUFeedURL -string "$SAURUS_UPDATE_FEED" "$info"
fi
if [ ! -e .build/Saurus.icns ] || [ scripts/icon.swift -nt .build/Saurus.icns ]; then
    swift scripts/icon.swift
    iconutil -c icns .build/Saurus.iconset
fi
cp .build/Saurus.icns "$app/Contents/Resources/"
install -m 0644 docs/Ghostty-LICENSE docs/QR-LICENSE "$app/Contents/Resources/"
cp -f .build/checkouts/libghostty-spm/LICENSE "$app/Contents/Resources/GhosttyKit-LICENSE"
cp -f .build/checkouts/libghostty-spm/Sources/GhosttyTheme/LICENSE "$app/Contents/Resources/Themes-LICENSE"
codesign --force --sign - "$app/Contents/Helpers/saurus"
manifest="$app/Contents/Resources/ServerVersion.json"
# Capture through a pipe. On the first launch the helper can exit successfully
# with zero bytes when its stdout points inside its own app bundle.
server_version=$("$app/Contents/Helpers/saurus" --autostart=false version --json)
printf '%s\n' "$server_version" >"$manifest"
# Never ship a missing or stale build record, even if the helper exited zero.
test "$(plutil -extract built_at raw -o - "$manifest")" = "$stamp"
plutil -extract api_revision raw -expect integer -o - "$manifest" >/dev/null
ln -s saurus "$app/Contents/Helpers/saurus-open"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
target="$destination/Saurus.app"
if [ -e "$target" ]; then mv "$target" "$stage/previous.app"; fi
if ! mv "$app" "$target"; then
    if [ -e "$stage/previous.app" ]; then mv "$stage/previous.app" "$target"; fi
    exit 1
fi
if [[ "$running" == 1 ]]; then
    rm -rf "$stage"
    trap - EXIT
    echo "Starting Saurus Dev. Quit with ⌘Q to return to this shell."
    exec "$executable" "$@"
fi
ln -sfn Saurus.app/Contents/Helpers/saurus dist/saurus
ln -sfn Saurus.app/Contents/Helpers/saurus-open dist/saurus-open
echo "$target"
