"""Build a minimal, offline PulseAudio test tree for the Alpine arm64 guest.

The 25 packages below are selected from Alpine 3.25's signed indexes. The
Mac never runs these binaries. The guest gets no hardware audio devices.
"""

from concurrent.futures import ThreadPoolExecutor
import hashlib
from pathlib import Path
import subprocess
import sys
import tarfile

BASE = "https://dl-cdn.alpinelinux.org/alpine/v3.25"
PACKAGES = """main/dbus-libs-1.16.6-r0.apk 5bbf09fc955a2f0af7daa29ea1c84b10d936cf55a948c40ee6091e1d4c2bba62 libdbus-1.so.3=usr/lib/libdbus-1.so.3
main/lame-libs-3.100-r5.apk c882a4420fbfc7f90d6153517182542645b81b0dace20f21651b76a77b07943c libmp3lame.so.0=usr/lib/libmp3lame.so.0
community/libasyncns-0.8-r5.apk 813280a5a0dff84e8dcc80c2a82109129571cd305d5242f3d20dc4f9eed2f5ea libasyncns.so.0=usr/lib/libasyncns.so.0
main/libbsd-0.12.2-r0.apk d1f7b7eaad2154739096fc0d2978090aacc6cf1ef393c4672a9e9e824d4a7e35 libbsd.so.0=usr/lib/libbsd.so.0
main/libflac-1.5.0-r0.apk af60e8bff121b654fa3fcf3c8b35919cb41ac76ce01c1c03acfabbd18e4e839a libFLAC.so.14=usr/lib/libFLAC.so.14
main/libgomp-15.2.0-r9.apk 2813390af58663d351ac0b29b977ccc1f972259d68b5be77ee0a6a7eaaffba55 libgomp.so.1=usr/lib/libgomp.so.1
main/libintl-1.0-r0.apk 2494e90c936d5902c33e938841f7211c6fcf2f1557e81e5aab633ae4cea7ebb9 libintl.so.8=usr/lib/libintl.so.8
main/libltdl-2.6.2-r1.apk b7e17728125f499edd49449fa49be93068ee05546c5c2430db69eb10ba3709b3 libltdl.so.7=usr/lib/libltdl.so.7
main/libmd-1.3.0-r0.apk 1dd50d0c03dd54c413ee3f21e70355859f5b6651bab0d0b7868fdeaf6d6a62f1 libmd.so.0=usr/lib/libmd.so.0
main/libogg-1.3.6-r0.apk 90363a991411be48df6a6c890258c80f20372501c1040f8c677b0a35ef5bc886 libogg.so.0=usr/lib/libogg.so.0
community/libpulse-17.0-r10.apk c22f4e965b8c77043d26a6437ba9a57ccb5ddd4e7b92287a1d7e46508efe4a2e libpulse.so.0=usr/lib/libpulse.so.0 libpulsecommon-17.0.so=usr/lib/pulseaudio/libpulsecommon-17.0.so libpulsecore-17.0.so=usr/lib/pulseaudio/libpulsecore-17.0.so
main/libsndfile-1.2.2-r3.apk c7d9a816f1cd1362101dff6b0ed2a78b82541a292957722a4c9cf44d21da99b9 libsndfile.so.1=usr/lib/libsndfile.so.1
main/libvorbis-1.3.7-r2.apk 9c3fc937c78e2d6680f7d9c5f62baa4f17d0d631132f91e0bb499992f2847fc5 libvorbis.so.0=usr/lib/libvorbis.so.0 libvorbisenc.so.2=usr/lib/libvorbisenc.so.2
main/libx11-1.8.14-r0.apk fefd1958f98d6d1e0a9568f677b79f47ef23e06f36c1c43aed951b611f8e6614 libX11-xcb.so.1=usr/lib/libX11-xcb.so.1 libX11.so.6=usr/lib/libX11.so.6
main/libxau-1.0.12-r0.apk b28df2ffdc4ab2cb52532400e5038d85e412fc0ff0b143bdd86b1b1c8486705d libXau.so.6=usr/lib/libXau.so.6
main/libxcb-1.17.0-r2.apk 7aa0f539890f3545581c7742042f799d98ef1dbf12da7f090f498ef4810fb80f libxcb.so.1=usr/lib/libxcb.so.1
main/libxdmcp-1.1.5-r1.apk a86685da5f93bb4884191184746007a29fce1fc1b9c10c85536de9cb9ee6cc9a libXdmcp.so.6=usr/lib/libXdmcp.so.6
main/mpg123-libs-1.33.7-r0.apk 453ec0b32d0f2874d25c5e9a6a0d6c8741a89a1f2f8f1e94663b751af3959885 libmpg123.so.0=usr/lib/libmpg123.so.0
main/opus-1.6.1-r0.apk 3dba0a57ec656d53bf74c9836254859c3685b20f0d4d4bf17571b8608aaaa8c6 libopus.so.0=usr/lib/libopus.so.0
main/orc-0.4.42-r1.apk 7ac855ab7cb065504c416290e2a7d9d037de8d1b456acf497e76707615469c81 liborc-0.4.so.0=usr/lib/liborc-0.4.so.0
community/pulseaudio-17.0-r10.apk 86c01c2314efac9eac76268b191add543abd3b465f7fff7f8e058321da02afd6 libprotocol-native.so=usr/lib/pulseaudio/modules/libprotocol-native.so module-native-protocol-unix.so=usr/lib/pulseaudio/modules/module-native-protocol-unix.so module-null-sink.so=usr/lib/pulseaudio/modules/module-null-sink.so module-pipe-sink.so=usr/lib/pulseaudio/modules/module-pipe-sink.so module-pipe-source.so=usr/lib/pulseaudio/modules/module-pipe-source.so pulseaudio=usr/bin/pulseaudio
community/pulseaudio-utils-17.0-r10.apk c494d246c729f1acb52bc64f71c69761fc81efd94881234b649080925f0c6e7b pacat=usr/bin/pacat pactl=usr/bin/pactl
community/soxr-0.1.3-r7.apk 7a2cee8c1f66fcd8802474e718627d09e3d1cdbeb1ea07d415ab280514d3ae2b libsoxr.so.0=usr/lib/libsoxr.so.0
main/speexdsp-1.2.1-r2.apk 0d3db765ab6e85bcfe48c927621d66180602a4ca132a6e65e00327501bfa48ba libspeexdsp.so.1=usr/lib/libspeexdsp.so.1
main/tdb-libs-1.4.15-r1.apk 18f226451398e941212cc64e1fb8a1940c6503f4aa5bfa9c68b155c56fe79fbc libtdb.so.1=usr/lib/libtdb.so.1"""


def extract(line):
    pkg, sha, *files = line.split()
    repo, filename = pkg.split("/")
    archive = Path("pulse") / filename
    if not archive.exists() or hashlib.sha256(archive.read_bytes()).hexdigest() != sha:
        part = archive.with_suffix(".part")
        subprocess.run(
            [
                "curl",
                "-fsSL",
                "--retry",
                "3",
                "--max-time",
                "90",
                f"{BASE}/{repo}/aarch64/{filename}",
                "-o",
                str(part),
            ],
            check=True,
        )
        if hashlib.sha256(part.read_bytes()).hexdigest() != sha:
            raise RuntimeError(f"SHA-256 mismatch: {filename}")
        part.replace(archive)
    with tarfile.open(archive, "r:gz", ignore_zeros=True) as tar:
        for pair in files:
            target, original = pair.split("=")
            binary = tar.extractfile(original).read()
            if not binary.startswith(b"\x7fELF"):
                raise ValueError(original)
            path = folder / target
            path.write_bytes(binary)
            path.chmod(0o755)


if __name__ == "__main__":
    folder = Path(sys.argv[1]) / "pulse"
    folder.mkdir()
    Path("pulse").mkdir(exist_ok=True)
    with ThreadPoolExecutor(5) as pool:
        list(pool.map(extract, PACKAGES.splitlines()))
