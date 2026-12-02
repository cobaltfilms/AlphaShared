#!/bin/sh
# Build Vendor/ASDCPLib.xcframework from the static libraries that
# scripts/build-asdcp.sh produces in Vendor/asdcplib/lib.
#
# WHY THIS EXISTS
#
# ASDCPBridge used to link asdcplib with
#     .unsafeFlags(["-LVendor/asdcplib/lib", "-lasdcp", "-lkumu", "-lcrypto"])
# because SwiftPM has no safe spelling of a library search path. That single
# line made the shared code impossible to extract into its own package: SwiftPM
# refuses to consume a package containing unsafeFlags as a REMOTE dependency,
# whether pinned by version, branch or revision. A local path dependency is
# exempt, so the problem stays invisible until the step where it matters.
#
# A binaryTarget is the supported way to ship a prebuilt static library, and it
# takes no unsafe flags. The three archives are merged into one because an
# XCFramework wraps a single library.
#
# Run scripts/build-asdcp.sh first; this consumes its output.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/Vendor/asdcplib/lib"
INC="$ROOT/Vendor/asdcplib/include"
OUT="$ROOT/Vendor/ASDCPLib.xcframework"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

for f in libasdcp.a libkumu.a libas02.a libcrypto.a; do
    [ -f "$LIB/$f" ] || {
        echo "✗ $LIB/$f not found — run scripts/build-asdcp.sh first." >&2
        exit 1
    }
done
[ -d "$INC" ] || { echo "✗ $INC not found — run scripts/build-asdcp.sh first." >&2; exit 1; }

# Every archive must already be universal, or the XCFramework would silently
# cover fewer architectures than the apps ship for.
for f in libasdcp.a libkumu.a libas02.a libcrypto.a; do
    archs="$(lipo -archs "$LIB/$f" 2>/dev/null || true)"
    case "$archs" in
        *arm64*x86_64*|*x86_64*arm64*) ;;
        *) echo "✗ $f is '$archs', expected both arm64 and x86_64." >&2; exit 1 ;;
    esac
done

echo "==> Merging libasdcp + libkumu + libas02 + libcrypto..."
libtool -static -o "$WORK/libasdcp-combined.a" \
    "$LIB/libasdcp.a" "$LIB/libkumu.a" "$LIB/libas02.a" "$LIB/libcrypto.a" 2>&1 \
    | grep -v "has no symbols" || true

echo "==> Staging headers and licences..."
# BOTH header trees go in. asdcplib's own headers are the obvious ones, but
# ASDCPSigning.mm also includes <openssl/x509.h>, and Vendor/openssl/include is
# just as gitignored as everything else here — so shipping only asdcplib's
# headers moves the failure from 'AS_DCP.h not found' to 'openssl/x509.h not
# found' and a fresh clone still cannot build. Found exactly that way.
#
# Attribution travels with the binary too: asdcplib is BSD-3 and OpenSSL is
# Apache-2.0, and both require the notice to accompany a redistribution.
cp -R "$INC" "$WORK/Headers"
if [ -d "$ROOT/Vendor/openssl/include/openssl" ]; then
    cp -R "$ROOT/Vendor/openssl/include/openssl" "$WORK/Headers/openssl"
else
    echo "✗ Vendor/openssl/include/openssl not found — run scripts/build-asdcp.sh first." >&2
    exit 1
fi
for l in "$LIB/../LICENSE-asdcplib.txt" "$LIB/../LICENSE-openssl.txt" \
         "$INC/../LICENSE-asdcplib.txt" "$INC/../LICENSE-openssl.txt"; do
    [ -f "$l" ] && cp "$l" "$WORK/Headers/" || true
done

echo "==> Creating XCFramework..."
rm -rf "$OUT"
xcodebuild -create-xcframework \
    -library "$WORK/libasdcp-combined.a" \
    -headers "$WORK/Headers" \
    -output "$OUT" >/dev/null

echo "==> Done: $OUT"
du -sh "$OUT"
# Printed so it can be pasted straight into a binaryTarget(url:checksum:) if
# the artifact is ever hosted rather than kept in the working tree.
( cd "$ROOT" && rm -f /tmp/ASDCPLib.xcframework.zip \
    && ditto -c -k --keepParent "$OUT" /tmp/ASDCPLib.xcframework.zip \
    && echo "    zip checksum: $(swift package compute-checksum /tmp/ASDCPLib.xcframework.zip)" )
