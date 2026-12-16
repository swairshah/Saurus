#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
driver="${1:-.build/SaurusAudio.driver}"
flags=(-std=c11 -Wall -Wextra -Werror -Wno-unused-parameter -fvisibility=hidden -O2
       -mmacosx-version-min=15.0 -framework CoreAudio -framework CoreFoundation)
sign=(--sign -)
if [[ "${2:-}" == --distribution ]]; then
    flags+=(-arch arm64 -arch x86_64)
    sign=(--sign "${SAURUS_SIGN_IDENTITY:?Set a Developer ID Application identity}" --timestamp --options runtime)
fi
mkdir -p "$driver/Contents/MacOS"
install -m 0644 audio/Info.plist "$driver/Contents/"
xcrun clang "${flags[@]}" -bundle audio/Driver.c -o "$driver/Contents/MacOS/SaurusAudio"
codesign --force "${sign[@]}" "$driver"
codesign --verify --strict "$driver"
if [[ "${2:-}" == --test ]]; then
    xcrun clang "${flags[@]}" audio/DriverTest.c -o .build/driver-test
    .build/driver-test "$driver"
fi
