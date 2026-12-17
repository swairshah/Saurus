#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
stage="$(mktemp -d "$PWD/.build/package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
# Package the supplied 1x and 2x artwork for Finder, the Dock and Settings.
mkdir "$stage/Saurus.iconset"
for size in 16 32 128 256 512; do
    cp "Resources/AppIcon/AppIcon.appiconset/icon_${size}x${size}"{,@2x}.png "$stage/Saurus.iconset/"
done
iconutil -c icns "$stage/Saurus.iconset"

start_dev() {
    rm -rf "$stage"
    trap - EXIT
    if [[ "${SAURUS_TEST_SWIFT_RUN:-}" == 1 ]]; then
        export HOME="$SAURUS_HOME" CFFIXED_USER_HOME="$SAURUS_HOME"
    fi
    echo "Starting Saurus Dev. Quit with ⌘Q to return to this shell."
    exec "$executable" "$@"
}
products="$PWD/.build/release"
destination="$PWD/dist"
running=0
distribution=0
sign=(--sign -)
if [[ "${1:-}" == --distribution ]]; then
    distribution=1
    destination="$destination/macos"
    sign=(--sign "${SAURUS_SIGN_IDENTITY:?Set a Developer ID Application identity}" --timestamp --options runtime)
    : "${SAURUS_UPDATE_SEED_FILE:?Specify the release update signing key}"
fi
if [[ "${1:-}" == --swift-run ]]; then
    running=1
    products="$(dirname "$2")"
    shift 2
    destination="$PWD/.build/swift-run/$(basename "$products")"
    if [[ "${SAURUS_TEST_SWIFT_RUN:-}" == 1 ]]; then
        # A persistent test app can be reopened by macOS without its private
        # socket and look like a second Saurus connected to a different server.
        destination="$(mktemp -d "${SAURUS_HOME:?Expected a disposable test home}/launch-check.XXXXXX")"
    fi
    executable="$destination/Saurus.app/Contents/MacOS/Saurus"
    if [[ -x "$executable" && ! "$products/Saurus" -nt "$executable" ]] &&
       cmp -s "$stage/Saurus.icns" "$destination/Saurus.app/Contents/Resources/Saurus.icns" &&
       diff -qr "$products/Saurus_Saurus.bundle/Contents/Resources" \
         "$destination/Saurus.app/Contents/Resources/Saurus_Saurus.bundle/Contents/Resources" >/dev/null &&
       [[ -z "$(find server audio scripts -type f ! -name '*.pyc' ! -name '*.py' -newer "$executable" -print -quit)" ]] &&
       codesign --verify --strict --deep "$destination/Saurus.app" 2>/dev/null; then
        start_dev "$@"
    fi
    echo 'Preparing Saurus development app and server helper…'
fi
mkdir -p "$destination"
app="$stage/Saurus.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
if [[ "$distribution" == 1 ]]; then
    swift build -c release --arch arm64 --arch x86_64
    for cpu in arm64 x86_64; do lipo -archs "$products/Saurus" | grep -qw "$cpu"; done
elif [[ "$running" == 0 ]]; then
    swift build -c release
fi
./scripts/ghostty-vt.sh
audio="$app/Contents/Resources/SaurusAudio.driver"
# The helper pins the exact driver bytes, including its timestamped signature.
if [[ "$distribution" == 1 ]]; then
    scripts/audio-driver.sh "$audio" --distribution
else
    scripts/audio-driver.sh "$audio"
fi
digest="$(cd "$audio" && shasum -a 256 Contents/Info.plist Contents/MacOS/SaurusAudio Contents/_CodeSignature/CodeResources | awk '{print $1}' | shasum -a 256 | cut -d' ' -f1)"
stamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
helper="$app/Contents/Helpers/saurus"
ldflags="-X main.driverDigest=$digest -X main.buildTimestamp=$stamp"
if [[ "$distribution" == 1 ]]; then
    for arch in arm64 amd64; do
        (cd server && MACOSX_DEPLOYMENT_TARGET=15.0 CGO_ENABLED=1 GOARCH="$arch" \
            CGO_CFLAGS="-O2 -mmacosx-version-min=15.0" CGO_LDFLAGS="-mmacosx-version-min=15.0" \
            go build -tags ghostty -trimpath -ldflags "-s -w $ldflags" -o "$stage/$arch" .)
    done
    lipo -create "$stage/arm64" "$stage/amd64" -output "$helper"
else
    (cd server && go build -tags ghostty -trimpath -ldflags "$ldflags" -o "$helper" .)
fi
cp "$products/Saurus" "$app/Contents/MacOS/Saurus"
ditto "$products/GhosttyKit_GhosttyTerminal.bundle" "$app/Contents/Resources/GhosttyKit_GhosttyTerminal.bundle"
ditto "$products/Saurus_Saurus.bundle" "$app/Contents/Resources/Saurus_Saurus.bundle"
info="$app/Contents/Info.plist"
cp scripts/Info.plist "$info"
if [[ "$running" == 1 ]]; then
    plutil -replace CFBundleIdentifier -string local.saurus.development "$info"
    plutil -insert CFBundleDisplayName -string "Saurus Dev" "$info"
    if [[ "${SAURUS_TEST_SWIFT_RUN:-}" == 1 ]]; then
        plutil -replace CFBundleIdentifier -string "local.saurus.development.test.${destination##*.}" "$info"
        for key in CFBundleURLTypes CFBundleDocumentTypes NSServices; do
            plutil -remove "$key" "$info"
        done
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
mv "$stage/Saurus.icns" "$app/Contents/Resources/"
install -m 0644 docs/Ghostty-LICENSE docs/QR-LICENSE scripts/Saurus.sdef "$app/Contents/Resources/"
if [[ "$distribution" == 1 ]]; then
    scripts/app-intents.sh "$products" "$app/Contents/Resources" --required
else
    scripts/app-intents.sh "$products" "$app/Contents/Resources"
fi
cp -f .build/checkouts/libghostty-spm/LICENSE "$app/Contents/Resources/GhosttyKit-LICENSE"
cp -f .build/checkouts/libghostty-spm/Sources/GhosttyTheme/LICENSE "$app/Contents/Resources/Themes-LICENSE"
if [[ "$distribution" == 1 ]]; then
    sparkle="$app/Contents/Frameworks/Sparkle.framework"
    for item in "$sparkle"/Versions/B/{XPCServices/*.xpc,Autoupdate,Updater.app} "$sparkle"; do
        codesign --force "${sign[@]}" "$item"
    done
fi
codesign --force "${sign[@]}" "$helper"
manifest="$app/Contents/Resources/ServerVersion.json"
# Capture through a pipe. On the first launch the helper can exit successfully
# with zero bytes when its stdout points inside its own app bundle.
server_version=$("$app/Contents/Helpers/saurus" --autostart=false version --json)
printf '%s\n' "$server_version" >"$manifest"
# Never ship a missing or stale build record, even if the helper exited zero.
test "$(plutil -extract built_at raw -o - "$manifest")" = "$stamp"
plutil -extract api_revision raw -expect integer -o - "$manifest" >/dev/null
ln -s saurus "$app/Contents/Helpers/saurus-open"
codesign --force "${sign[@]}" "$app"
codesign --verify --deep --strict "$app"
if [[ "$running" == 0 ]]; then
    if [[ "$distribution" == 1 ]]; then
        scripts/server-bundle.sh "$app" "$stage/SaurusServer.app"
        scripts/check-universal.sh "$app" "$stage/SaurusServer.app"
    else
        scripts/server-bundle.sh "$app" "$stage/SaurusServer.app" --development
    fi
    if [[ -e "$destination/SaurusServer.app" ]]; then
        mv "$destination/SaurusServer.app" "$stage/previous-server.app"
    fi
    mv "$stage/SaurusServer.app" "$destination/"
fi
target="$destination/Saurus.app"
if [ -e "$target" ]; then mv "$target" "$stage/previous.app"; fi
if ! mv "$app" "$target"; then
    if [ -e "$stage/previous.app" ]; then mv "$stage/previous.app" "$target"; fi
    exit 1
fi
if [[ "$running" == 1 ]]; then
    start_dev "$@"
fi
ln -sfn Saurus.app/Contents/Helpers/saurus "$destination/saurus"
ln -sfn Saurus.app/Contents/Helpers/saurus-open "$destination/saurus-open"
echo "$target"
