#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/ghostty-vt.sh
./scripts/audio-driver.sh .build/SaurusAudio.driver --test
swift test
cd server
go test -count=1 -race -tags ghostty ./...
go vet -tags ghostty ./...
go test -count=1 ./...
