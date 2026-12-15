#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build.sh
codesign --verify --strict --deep dist/Saurus.app
scripts/test.sh
scripts/check_cli.sh
if [[ -x "${REX_CLI:-/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex}" ]]; then
  scripts/interop.sh
  scripts/coverage.sh
  python3 scripts/compare.py
fi
(
  cd server
  for arch in arm64 amd64; do
    CGO_ENABLED=0 GOOS=linux GOARCH="$arch" go build -ldflags="-s -w" -trimpath -o "../dist/saurus-linux-$arch" .
  done
)
scripts/package-source.sh
cd dist
ditto -c -k --keepParent Saurus.app Saurus.zip
unzip -tq Saurus.zip
shasum -a 256 Saurus.zip Saurus-source.zip saurus-linux-arm64 saurus-linux-amd64 > SHA256SUMS
shasum -a 256 -c SHA256SUMS
