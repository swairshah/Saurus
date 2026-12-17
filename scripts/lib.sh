# Shared by the host-side build scripts. Source it; do not run it.
#
#   . scripts/lib.sh                                # after cd to the repository root
#   . "$(dirname "${BASH_SOURCE[0]}")/lib.sh"       # from a script that keeps the caller's cwd
#
# It only defines variables and functions, so sourcing it has no effect on the
# working directory or on files. Nothing here runs inside the Linux test guest.

# libghostty-vt: the one place for its version and archive digests.
# scripts/ghostty-vt.sh fetches the macOS xcframework; scripts/linux.sh builds
# the same version from source for the static Linux servers.
GHOSTTY_VT_VERSION=1.1.0
GHOSTTY_VT_URL=https://release.files.ghostty.org/libghostty-vt/$GHOSTTY_VT_VERSION
GHOSTTY_VT_XCFRAMEWORK_SHA256=b5f38b438b152a9814ecb17b97b8303e61a56533613034f4486af4395def236a
GHOSTTY_VT_SOURCE_SHA256=e6bc7f1299b57c74c61fbf8d8a05cc102974d0a848731dae568bb7a362eee570
GHOSTTY_VT_DEPS_SHA256=a4165a3ad16193a0740eb77d1b1379d43cfd90f42d42a89bf74ce21794eb5ac8

# fetch_verified URL FILE SHA256
# Download FILE once and check its digest on every call. A partial download
# never takes FILE's name. Returns non-zero on any failure, also where the
# caller's `set -e` does not apply.
fetch_verified() {
    local url=$1 file=$2 digest=$3
    if [[ ! -f "$file" ]]; then
        curl --fail --location --silent --show-error --retry 3 "$url" -o "$file.part" || return 1
        echo "$digest  $file.part" | shasum -a 256 -c - || return 1
        mv "$file.part" "$file"
    else
        echo "$digest  $file" | shasum -a 256 -c - || return 1
    fi
}

# signing_flags development|distribution
# Set the array `sign` to codesign's identity arguments: ad-hoc for
# development, or Developer ID with the hardened runtime and a timestamp.
# Distribution exits the script when SAURUS_SIGN_IDENTITY is unset.
signing_flags() {
    if [[ "${1:-}" == distribution ]]; then
        sign=(--sign "${SAURUS_SIGN_IDENTITY:?Set a Developer ID Application identity}" --timestamp --options runtime)
    else
        sign=(--sign -)
    fi
}
