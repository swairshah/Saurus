#!/bin/bash
# Static Linux servers with the same libghostty-vt version as the macOS helper.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/vt-linux dist
root="$PWD/.build/vt-linux"
export ZIG_GLOBAL_CACHE_DIR="$root/cache"
export GOMAXPROCS="${GOMAXPROCS:-4}"
case "$(uname -sm)" in
    "Darwin arm64") host=aarch64; hash=b607e9b9234790a008116ae5bdb71c6243b84b9fb42a53a9e70fde41c06c536a ;;
    "Darwin x86_64") host=x86_64; hash=4f9a1c5269aa17ebda5e6d3c2b89d6cbf36f7d2b22a0306e9ab98f25f95529c6 ;;
    *) echo "Run the release cross-build on macOS" >&2; exit 1 ;;
esac

download() {
    local url=$1 file=$2 digest=$3
    if [[ ! -f "$file" ]]; then
        curl --fail --location --silent --show-error --retry 3 "$url" -o "$file.part"
        echo "$digest  $file.part" | shasum -a 256 -c -
        mv "$file.part" "$file"
    else
        echo "$digest  $file" | shasum -a 256 -c -
    fi
}
tool="zig-$host-macos-0.17.0"
zig="$root/$tool/zig"
src=libghostty-vt-1.1.0
(
    cd "$root"
    download "https://ziglang.org/download/0.17.0/$tool.tar.xz" "$tool.tar.xz" "$hash"
    base=https://release.files.ghostty.org/libghostty-vt/1.1.0
    download "$base/$src.tar.gz" "$src.tar.gz" e6bc7f1299b57c74c61fbf8d8a05cc102974d0a848731dae568bb7a362eee570
    download "$base/$src-deps.tar.gz" "$src-deps.tar.gz" a4165a3ad16193a0740eb77d1b1379d43cfd90f42d42a89bf74ce21794eb5ac8
    if [[ ! -e "$tool/.extracted" ]]; then
        tar xf "$tool.tar.xz"
        touch "$tool/.extracted"
    fi
    for name in "$src" "$src-deps"; do
        if [[ ! -e "$name/.extracted" ]]; then
            tar xf "$name.tar.gz"
            touch "$name/.extracted"
        fi
    done
)
cmp "$root/$src/LICENSE" docs/Ghostty-LICENSE
for arch in arm64 amd64; do
    target=aarch64-linux-musl
    if [[ "$arch" = amd64 ]]; then target=x86_64-linux-musl; fi
    out="$root/$arch"
    (
        cd "$root/$src"
        "$zig" build --system "../$src-deps" -j4 -Dtarget="$target" -Doptimize=ReleaseFast -Dstrip=true --prefix "$out"
    )
    (
        cd server
        export GOOS=linux GOARCH="$arch" CGO_ENABLED=1 CC="\"$zig\" cc -target $target"
        # Include the external archive digest in the link cache key.
        digest=$(shasum -a 256 "$out/lib/libghostty-vt.a" | cut -d' ' -f1)
        stamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        flags=(-tags ghostty,saurus_static,netgo,osusergo -trimpath
            -ldflags="-s -w -linkmode=external -extldflags=-static -X main.vtArchiveDigest=$digest -X main.buildTimestamp=$stamp")
        go build "${flags[@]}" -o "$out/saurus" .
        if [[ "${SAURUS_TEST_LINUX:-0}" == 1 ]]; then
            if [[ "$arch" == arm64 ]]; then flags[1]="${flags[1]},saurus_tail_lab,saurus_resume_lab"; fi
            go test -c "${flags[@]}" -o "$out/server.test" .
        fi
        file "$out/saurus" | grep 'statically linked'
    )
done
if [[ "${SAURUS_TEST_LINUX:-0}" == 1 ]]; then scripts/check_linux.sh; fi
for arch in arm64 amd64; do
    cp "$root/$arch/saurus" "dist/saurus-linux-$arch.part"
    mv "dist/saurus-linux-$arch.part" "dist/saurus-linux-$arch"
done
install -m 0644 docs/Ghostty-LICENSE docs/QR-LICENSE dist/
