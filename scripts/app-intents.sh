#!/bin/bash
# SwiftPM emits the compiler data for App Intents but does not package
# the catalog for a manually assembled .app. Extract it before signing.
set -euo pipefail
products="$(cd "$1" && pwd -P)"
resources="$2"
catalog=Metadata.appintents
if [[ -s "$products/$catalog/extract.actionsdata" ]]; then
    ditto "$products/$catalog" "$resources/$catalog"
    exit 0
fi
intermediates="$(dirname "$(dirname "$products")")/Intermediates.noindex/Saurus.build"
objects="$intermediates/$(basename "$products")/Saurus-p.build/Objects-normal"
# A universal binary only needs one copy of the architecture-independent metadata.
for arch in arm64 x86_64; do
    target="$objects/$arch"
    if [[ -f "$target/Saurus.SwiftFileList" ]] && compgen -G "$target/*.swiftconstvalues" >/dev/null; then
        break
    fi
done
if [[ ! -f "$target/Saurus.SwiftFileList" ]] || ! compgen -G "$target/*.swiftconstvalues" >/dev/null ||
    ! xcrun --find appintentsmetadataprocessor >/dev/null 2>&1; then
    echo "App Shortcuts require a SwiftPM build with the Xcode build system and full Xcode." >&2
    if [[ "${3:-}" == --required ]]; then exit 1; fi
    exit 0
fi
files="$(mktemp)"
trap 'rm -f "$files"' EXIT
printf '%s\n' "$target"/*.swiftconstvalues > "$files"
xcrun appintentsmetadataprocessor --output "$resources" \
    --toolchain-dir "$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain" \
    --module-name Saurus --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
    --xcode-version "$(xcodebuild -version | awk '/Build version/{print $3}')" \
    --platform-family macOS --deployment-target 15.0 --target-triple "$arch-apple-macos15.0" \
    --source-file-list "$target/Saurus.SwiftFileList" --swift-const-vals-list "$files"
test -s "$resources/$catalog/extract.actionsdata"
