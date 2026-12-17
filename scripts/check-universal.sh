#!/bin/bash
# Inspect both slices without launching the Intel build through Rosetta.
set -euo pipefail
for bundle in "${@:?Pass a Mac app bundle}"; do
    executable=$(plutil -extract CFBundleExecutable raw "$bundle/Contents/Info.plist")
    test -x "$bundle/Contents/MacOS/$executable"
    # Include libraries and plug-ins without an executable bit.
    find "$bundle" -type f -print0 | while IFS= read -r -d '' item; do
        kind=$(file -b "$item")
        [[ "$kind" == Mach-O* ]] || continue
        archs=$(lipo -archs "$item")
        if [[ " $archs " != *" arm64 "* || " $archs " != *" x86_64 "* ]]; then
            echo "Expected arm64 and x86_64 in $item, found $archs" >&2
            exit 1
        fi
    done
done
