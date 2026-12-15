#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
cd .build
slice=ghostty-vt.xcframework/macos-arm64_x86_64
if [ -f "$slice/libghostty-vt.a" ] && [ -f "$slice/Headers/ghostty/vt.h" ]; then exit 0; fi
url=https://release.files.ghostty.org/libghostty-vt/1.1.0/ghostty-vt-1.1.0.xcframework.zip
curl --fail --location --retry 3 -o vt.zip "$url"
echo 'b5f38b438b152a9814ecb17b97b8303e61a56533613034f4486af4395def236a  vt.zip' | shasum -a 256 -c -
unzip -oq vt.zip "$slice/*"
