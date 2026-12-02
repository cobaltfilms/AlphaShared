#!/usr/bin/env bash
#
# build-asdcp.sh — build asdcplib (BSD-3, CineCert) as static libraries and
# install headers + libs into Vendor/asdcplib/ for the ASDCPBridge target.
# The artifacts are NOT committed (like the DeckLink SDK): run this once per
# machine / after cleaning.
#
#   bash scripts/build-asdcp.sh
#
# Notes:
#  • Built WITHOUT_XML: AlphaSub constructs TimedText descriptors itself,
#    so neither Xerces nor Expat is needed.
#  • libcrypto.a comes from Homebrew openssl@3 (Apache-2.0). For UNIVERSAL
#    release builds, provide a universal libcrypto.a and add
#    -DCMAKE_OSX_ARCHITECTURES="arm64;x86_64" (the Homebrew lib is
#    single-arch; build openssl from source or lipo two brew prefixes).
#  • Licenses: asdcplib BSD-3 (COPYING is copied alongside), OpenSSL
#    Apache-2.0 — both permissive and compatible with GPL-3.0.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Vendor/asdcplib"
WORK="${ASDCP_WORK_DIR:-$(mktemp -d)}"
OPENSSL_PREFIX="${OPENSSL_PREFIX:-/opt/homebrew/opt/openssl@3}"

[ -f "$OPENSSL_PREFIX/lib/libcrypto.a" ] || {
    echo "✗ libcrypto.a not found — brew install openssl@3" >&2; exit 1; }
command -v cmake >/dev/null || { echo "✗ cmake required — brew install cmake" >&2; exit 1; }

echo "==> cloning asdcplib…"
# Known gap: this clones asdcplib's default branch at its current HEAD, not a
# pinned tag or commit, so the exact source revision of what was built is not
# recorded. Note the commit (git -C "$WORK/asdcplib" rev-parse HEAD) when
# rebuilding, or pin one here.
[ -d "$WORK/asdcplib" ] || git clone --depth 1 https://github.com/cinecert/asdcplib.git "$WORK/asdcplib"

echo "==> building (static, no XML)…"
mkdir -p "$WORK/asdcplib/build"
cd "$WORK/asdcplib/build"
cmake .. \
    -DWITHOUT_XML=ON \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF \
    -DOPENSSL_ROOT_DIR="$OPENSSL_PREFIX" \
    -DCMAKE_OSX_ARCHITECTURES="${ASDCP_ARCHS:-$(uname -m)}" \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 > cmake.log
# The LIBRARY targets only. asdcplib also builds a dozen command-line tools,
# and those have to LINK against libcrypto — where the Homebrew one is arm64
# only, so a universal build fails on the x86_64 half of a tool nobody here
# uses. The archives themselves have no such problem: they are collections of
# objects and link nothing. (scripts/build-asdcp-tools.sh is where the CLI
# tools come from, and it has its own arrangements.)
make -j"$(sysctl -n hw.ncpu)" libasdcp libkumu libas02 > make.log 2>&1

echo "==> installing into Vendor/asdcplib…"
mkdir -p "$DEST/include" "$DEST/lib"
cp "$WORK/asdcplib/src/"*.h "$DEST/include/"
# libas02 as well. asdcplib keeps its AS-02 code — including AS_02::IAB, which
# is how an IAB track file is read — in a separate archive, and leaving it
# behind produces a library whose HEADERS promise more than it can link. That
# was found the hard way: the call compiles and the linker reports undefined
# symbols with no hint that a whole archive is missing.
cp src/libasdcp.a src/libkumu.a src/libas02.a "$DEST/lib/"
cp "$OPENSSL_PREFIX/lib/libcrypto.a" "$DEST/lib/"
cp "$WORK/asdcplib/COPYING" "$DEST/LICENSE-asdcplib.txt" 2>/dev/null || true

for lib in libasdcp libkumu libas02; do
    lipo -info "$DEST/lib/$lib.a" | sed 's/^/    /'
done
echo "==> done. ASDCPBridge links these via Package.swift."
