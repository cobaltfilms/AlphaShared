#!/usr/bin/env bash
#
# build-asdcp-tools.sh — build asdcplib's `asdcp-unwrap` + `asdcp-info` CLI tools
# and bundle them (self-contained) into Sources/AlphaSubToolBinaries/Resources/asdcp/,
# so ClairMeta can do DEEP subtitle-content inspection during DCP QC without a
# Homebrew asdcplib install. (DCPValidator prepends this dir to ClairMeta's PATH.)
#
#   bash scripts/build-asdcp-tools.sh
#   ASDCP_WORK_DIR=/some/dir …     # keep the clone and build tree there
#   ASDCP_JOBS=4 …                 # make parallelism (default 4)
#
# Notes:
#  • asdcplib is BSD-3 (CineCert); libcrypto (OpenSSL) is Apache-2.0 — both
#    permissive; their licence texts are in Resources/asdcp/licenses/. Built WITHOUT_XML (unwrap only extracts essence — the
#    tools verified working WITHOUT Xerces).
#  • libcrypto is embedded via @loader_path so the tools run with no dylib
#    install. arm64 for now (matches the arm64 Grok bundle); Intel Macs get the
#    "deep inspection skipped" QC note.
#  • Ad-hoc signed here; the release re-signs with Developer ID (package-manual.sh).
#  • The source is pinned: ASDCPLIB_COMMIT below, fetched from CineCert's
#    repository and verified after checkout (THIRD-PARTY.md records it). To move
#    to a newer commit, change it here and in THIRD-PARTY.md together.
#  • No local path may end up in the binaries (they are published): the
#    source and build trees are remapped with -ffile-prefix-map (which implies
#    -fdebug-prefix-map and -fmacro-prefix-map; all three are passed), so
#    __FILE__ in asdcplib's log and assert messages reads `asdcplib/src/…`. The
#    check before installing refuses any binary whose bytes still name the
#    work directory, a home folder, a temporary folder or this machine.
#  • The deployment target is pinned (26.0, what the bundled tools have always
#    required): left to the compiler, it follows the SDK, and a newer Xcode
#    would silently make the tools refuse to start on older macOS.
set -euo pipefail

ASDCPLIB_URL="https://github.com/cinecert/asdcplib.git"
ASDCPLIB_COMMIT="905d6047f67c8211c2d22f29fb0e2e44c142b59b"
DEPLOYMENT_TARGET="${ASDCP_DEPLOYMENT_TARGET:-26.0}"
JOBS="${ASDCP_JOBS:-4}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Sources/AlphaSubToolBinaries/Resources/asdcp"
WORK="${ASDCP_WORK_DIR:-$(mktemp -d)}"
KEEP_WORK="${ASDCP_WORK_DIR:+1}"
[ -z "${KEEP_WORK}" ] && trap 'rm -rf "$WORK"' EXIT
OPENSSL_PREFIX="${OPENSSL_PREFIX:-/opt/homebrew/opt/openssl@3}"
LIBC="$OPENSSL_PREFIX/lib/libcrypto.3.dylib"

command -v cmake >/dev/null || { echo "✗ cmake required — brew install cmake" >&2; exit 1; }
[ -f "$LIBC" ] || { echo "✗ $LIBC not found — brew install openssl@3" >&2; exit 1; }

mkdir -p "$WORK"
# Physical path (no symlinks), so the prefix maps below match the paths the
# compiler actually sees.
WORK="$(cd "$WORK" && pwd -P)"
case "$WORK" in
    *[[:space:]]*) echo "✗ the work directory must not contain spaces: $WORK" >&2; exit 1 ;;
esac
SRC="$WORK/asdcplib"
BUILD="$WORK/build"

echo "==> asdcplib $ASDCPLIB_COMMIT"
if [ ! -d "$SRC/.git" ]; then
    git init -q "$SRC"
    git -C "$SRC" remote add origin "$ASDCPLIB_URL"
fi
if [ "$(git -C "$SRC" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null || true)" != "$ASDCPLIB_COMMIT" ]; then
    git -C "$SRC" fetch -q --depth 1 "$ASDCPLIB_URL" "$ASDCPLIB_COMMIT"
    git -C "$SRC" -c advice.detachedHead=false checkout -q --detach FETCH_HEAD
fi
ACTUAL_COMMIT="$(git -C "$SRC" rev-parse 'HEAD^{commit}')"
[ "$ACTUAL_COMMIT" = "$ASDCPLIB_COMMIT" ] \
    || { echo "✗ checked-out commit $ACTUAL_COMMIT is not $ASDCPLIB_COMMIT — refusing to build" >&2; exit 1; }
git -C "$SRC" diff --quiet HEAD \
    || { echo "✗ $SRC has local changes — refusing to build" >&2; exit 1; }
echo "  ✓ checked out $ACTUAL_COMMIT (unmodified)"

PREFIX_MAPS=""
for map in "$SRC=asdcplib" "$BUILD=build"; do
    PREFIX_MAPS+=" -ffile-prefix-map=$map -fdebug-prefix-map=$map -fmacro-prefix-map=$map"
done

echo "==> building asdcp-unwrap + asdcp-info (make -j$JOBS)…"
rm -rf "$BUILD"; mkdir -p "$BUILD"
cmake -S "$SRC" -B "$BUILD" -DWITHOUT_XML=ON -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
  -DOPENSSL_ROOT_DIR="$OPENSSL_PREFIX" \
  -DCMAKE_OSX_ARCHITECTURES="${ASDCP_ARCHS:-$(uname -m)}" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
  -DCMAKE_C_FLAGS="$PREFIX_MAPS" -DCMAKE_CXX_FLAGS="$PREFIX_MAPS" \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 >"$WORK/configure.log"
make -C "$BUILD" -j"$JOBS" asdcp-unwrap asdcp-info >"$WORK/build.log" 2>&1 \
    || { tail -30 "$WORK/build.log" >&2; echo "✗ asdcplib build failed — full log: $WORK/build.log" >&2; exit 1; }

echo "==> bundling (libcrypto via @loader_path)…"
STAGE="$WORK/stage"
rm -rf "$STAGE"; mkdir -p "$STAGE"
cp "$BUILD/src/asdcp-unwrap" "$BUILD/src/asdcp-info" "$STAGE/"
cp "$LIBC" "$STAGE/"; chmod u+w "$STAGE/libcrypto.3.dylib"
for t in asdcp-unwrap asdcp-info; do
    install_name_tool -change "$LIBC" "@loader_path/libcrypto.3.dylib" "$STAGE/$t"
done
install_name_tool -id "@loader_path/libcrypto.3.dylib" "$STAGE/libcrypto.3.dylib"
( cd "$STAGE" && codesign --remove-signature libcrypto.3.dylib asdcp-unwrap asdcp-info 2>/dev/null || true
  codesign -s - -f libcrypto.3.dylib && codesign -s - -f asdcp-unwrap asdcp-info )

# Sanity, before anything reaches Resources/: no local path, user name or
# machine name in the binaries (the check of build-ffmpeg-lgpl.sh, plus raw bytes).
check_no_local_paths() {  # $@ = binaries
    local leaks=() bin pattern text name
    local patterns=("$WORK" "$HOME" "/Users/" "/private/tmp" "/private/var" "/var/folders")
    # Machine names (skipping very short ones, which would match ordinary words).
    for name in "$(hostname -s 2>/dev/null || true)" "$(scutil --get LocalHostName 2>/dev/null || true)"; do
        [ "${#name}" -ge 6 ] && patterns+=("$name")
    done
    for bin in "$@"; do
        text="$(strings -a "$bin")"
        for pattern in "${patterns[@]}"; do
            # The raw bytes too: Apple's strings skips the symbol table, where
            # the linker's debug map (N_OSO) names object files by full path.
            if grep -qiF -- "$pattern" <<< "$text" || LC_ALL=C grep -qaiF -- "$pattern" "$bin"; then
                leaks+=("$(basename "$bin"): $pattern")
            fi
        done
    done
    if [ ${#leaks[@]} -gt 0 ]; then
        printf '✗ local path or machine name in the binaries: %s\n' "${leaks[@]}" >&2
        echo "  (not installed; the binaries are left in $STAGE)" >&2
        return 1
    fi
    echo "  ✓ no local path, user name or machine name in the binaries"
}
echo "==> checking the binaries for local paths…"
check_no_local_paths "$STAGE/asdcp-unwrap" "$STAGE/asdcp-info" "$STAGE/libcrypto.3.dylib"

echo "==> installing into ${DEST}…"
mkdir -p "$DEST"
cp "$STAGE/asdcp-unwrap" "$STAGE/asdcp-info" "$STAGE/libcrypto.3.dylib" "$DEST/"

echo "==> done:"; ls -1 "$DEST" | sed 's/^/    /'
otool -L "$DEST/asdcp-unwrap" | tail -n +2 | grep -vE "/usr/lib/|/System/|@loader_path" \
    && { echo "✗ external deps remain" >&2; exit 1; } || echo "    OK (self-contained)"
"$DEST/asdcp-info" -V >/dev/null || { echo "✗ bundled asdcp-info does not run" >&2; exit 1; }
