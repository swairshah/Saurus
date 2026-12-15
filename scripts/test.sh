#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/ghostty-vt.sh
./scripts/audio-driver.sh .build/SaurusAudio.driver --test
swift_log=$(mktemp .build/swift-test.XXXXXX)
trap 'rm -f "$swift_log"' EXIT
swift test 2>&1 | tee "$swift_log"
grep -Eq 'Test run with [0-9]+ tests .*passed' "$swift_log" || {
  echo "Swift Testing exited without a passing summary" >&2
  exit 1
}
rm -f "$swift_log"
trap - EXIT
cd server
go test -count=1 -race -tags ghostty ./...
go vet -tags ghostty ./...
go test -count=1 ./...
