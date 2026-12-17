#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh
mkdir -p .build
cd .build
slice=ghostty-vt.xcframework/macos-arm64_x86_64
if [ -f "$slice/libghostty-vt.a" ] && [ -f "$slice/Headers/ghostty/vt.h" ]; then exit 0; fi
# A leftover vt.zip may be another version, so always fetch a fresh archive.
rm -f vt.zip
fetch_verified "$GHOSTTY_VT_URL/ghostty-vt-$GHOSTTY_VT_VERSION.xcframework.zip" vt.zip "$GHOSTTY_VT_XCFRAMEWORK_SHA256"
unzip -oq vt.zip "$slice/*"
