#!/bin/bash
# Invoked by SAURUS_TEST_LINUX=1 scripts/linux.sh on Apple Silicon.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -sm)" != "Darwin arm64" ]]; then
    echo "The offline VM test requires an Apple Silicon Mac" >&2; exit 1
fi
mkdir -p .build/linux-test
cd .build/linux-test
fetch() {
    local url=$1 dest=$2 hash=$3
    if [[ ! -f "$dest" ]]; then
        curl --fail --location --silent --show-error --retry 3 "$url" -o "$dest.part"
        echo "$hash  $dest.part" | shasum -a 256 -c -
        mv "$dest.part" "$dest"
    else
        echo "$hash  $dest" | shasum -a 256 -c -
    fi
}
base=https://dl-cdn.alpinelinux.org/alpine/v3.25
iso=alpine-virt-3.25.1-aarch64.iso
fetch "$base/releases/aarch64/$iso" "$iso" cf1d3e11b10a910f56c09f5c72209f895ad568cc1bf05518958c3d1675bd4ebd
fetch "$base/community/aarch64/qemu-x86_64-11.1.4-r0.apk" qemu.apk 9f815f79d1e74194c7a63d5636bd3396a3c01a56363f1b6441a5a37ec4854747
fetch "$base/main/aarch64/zsh-5.9.2-r0.apk" zsh.apk a6875f9419e45ca2baa69ddfe12c5af579c7cbd5ca66a6c6b3efa3faa464f713
swiftc ../../scripts/linux-vm.swift -o launch
echo '<plist version="1.0"><dict><key>com.apple.security.virtualization</key><true/></dict></plist>' > vm.plist
codesign -s - -f --entitlements vm.plist launch

work=$(mktemp -d "$PWD/guest.XXXXXX")
trap 'rm -rf "$work"' EXIT
tar -xOf "$iso" boot/vmlinuz-virt >kernel
python3 - <<'PY'
import struct, zlib
from pathlib import Path
data = Path("kernel").read_bytes()
assert data[4:8] == b"zimg" and data[24:28] == b"gzip"
offset, size = struct.unpack_from("<II", data, 8)
Path("Image").write_bytes(zlib.decompress(data[offset:offset+size], 31))
PY
mkdir -p "$work"/{dev,etc,tmp,sys,proc,root,usr/bin,usr/lib,run}
tar -xOf "$iso" boot/initramfs-virt | tar -xf - -C "$work" usr/bin/busybox usr/lib/ld-musl-aarch64.so.1 usr/lib/libc.musl-aarch64.so.1
ln -s usr/lib "$work/lib"
ln -s usr/bin "$work/bin"
ln -s busybox "$work/usr/bin/sh"
for pkg in libncursesw-6.6_p20261114-r0 libcap2-2.78-r1; do
    tar -xOf "$iso" "apks/aarch64/$pkg.apk" | gzip -dc | tar --ignore-zeros -xf - -C "$work" usr
done
tar -xOf "$iso" apks/aarch64/ncurses-terminfo-base-6.6_p20261114-r0.apk | gzip -dc | tar --ignore-zeros -xf - -C "$work" etc
gzip -dc zsh.apk | tar --ignore-zeros -xOf - bin/zsh > "$work/usr/bin/zsh"
gzip -dc zsh.apk | tar --ignore-zeros -xf - -C "$work" usr/lib
gzip -dc qemu.apk | tar --ignore-zeros -xOf - usr/bin/qemu-x86_64 > "$work/qemu"
cp ../../examples/init.lua "$work/"
cp ../../scripts/linux-init.sh "$work/init"
(cd ../../server && CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o "$work/usr/bin/writer" ../scripts/fixtures/resume.go)
cp "$work/usr/bin/writer" "$work/usr/bin/viewer"
python3 ../../scripts/pulse-fixture.py "$work"
cp ../../scripts/linux-audio.sh "$work/check-audio.sh"
# The initramfs root must be traversable by the unprivileged resume test user.
chmod 0755 "$work"
chmod +x "$work/init" "$work/qemu" "$work/usr/bin/zsh"
for arch in arm64 amd64; do
    (cd ../../server && CGO_ENABLED=0 GOOS=linux GOARCH="$arch" go build -trimpath -ldflags="-s -w" -o "$work/counter-$arch" ../examples/counter.go)
    cp "../vt-linux/$arch/saurus" "$work/saurus-$arch"
    cp "../vt-linux/$arch/server.test" "$work/$arch.test"
done
(cd "$work"; find . | cpio -o -H newc > "$work.cpio")
mv "$work.cpio" "$work/ramdisk"
./launch Image "$work/ramdisk" | tr -d '\r' | tee run.log
grep -qx 'ALL-PASS' run.log
grep -qx 'PULSE-PASS' run.log
grep -q '^--- PASS: TestOfflineProgramResume ' run.log
test "$(grep -c '^--- PASS: TestHostPortAttachment ' run.log)" = 2
test "$(grep -c '^--- PASS: TestFirstInputOverTLS ' run.log)" = 4
if grep -qE '^--- (SKIP|FAIL)' run.log; then exit 1; fi
