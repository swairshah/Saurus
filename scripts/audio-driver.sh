#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
driver="${1:-.build/SaurusAudio.driver}"
flags=(-std=c11 -Wall -Wextra -Werror -Wno-unused-parameter -fvisibility=hidden -O2
       -mmacosx-version-min=15.0 -framework CoreAudio -framework CoreFoundation)
mkdir -p "$driver/Contents/MacOS"
install -m 0644 audio/Info.plist "$driver/Contents/"
xcrun clang "${flags[@]}" -bundle audio/Driver.c -o "$driver/Contents/MacOS/SaurusAudio"
codesign --force --sign - "$driver"
codesign --verify --strict "$driver"
if [[ "${2:-}" == --test ]]; then
    xcrun clang "${flags[@]}" audio/DriverTest.c -o .build/driver-test
    .build/driver-test "$driver"
fi
