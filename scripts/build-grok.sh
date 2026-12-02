#!/usr/bin/env bash
#
# build-grok.sh — bundle Grok's `grk_decompress` and `grk_compress` (JPEG2000,
# AGPL-3.0) and their full dylib closure into
# Sources/AlphaSubToolBinaries/Resources/grok/, self-contained via
# @loader_path, for real-time DCP playback and DCP authoring without a
# Homebrew install.
#
#   bash scripts/build-grok.sh
#   GROK_WORK_DIR=/some/dir …     # build tree (default .build/grok-v<version>)
#   GROK_JOBS=4 …                 # ninja and cargo parallelism (default 4)
#
# Notes:
#  • Grok is AGPL-3.0. AlphaSub uses it STRICTLY as a bundled SUBPROCESS binary
#    (never linked into the app), so the AGPL stays contained — the same
#    aggregation boundary used for the bundled ffmpeg. The corresponding source
#    offer ships as Resources/grok/LICENSE-grok.txt.
#  • Source: Grok's own tag ($GROK_VERSION below), compiled here — NOT the
#    Homebrew bottle. Grok's DCI encoder "Mercury" (default since 20.4.17) is
#    Rust, and is compiled only when `cargo` runs at configure time. Homebrew's
#    formula has no Rust dependency, so its bottle silently falls back to the
#    classic encoder. Measured 2026-11-12 on an M4 Pro with the export's argv
#    on real frames of a short film: Mercury writes the same codestream
#    as the classic encoder (240/240 at 2K, 48/48 at 4K; against 20.4.15 only
#    the version text in the COM marker differs), 20-25% faster, and a 4K
#    frame peaks at ~150 MB per process instead of ~250. Mercury DECODING is
#    switched off by GrokDecoder (GRK_MERCURY=0): no faster there, and it
#    rounds ±1 differently. The libraries Grok links
#    (libtiff, libpng, jpeg-turbo, lcms2, fmt, zstd, xz) still come from
#    Homebrew.
#  • arm64 only; on Intel Macs the app gracefully falls back to the ffmpeg
#    proxy. A universal build would need those libraries for x86_64 too.
#  • Needs: git, cmake, ninja, cargo (rustup), and
#    `brew install libtiff libpng jpeg-turbo little-cms2 fmt zstd xz dylibbundler`.
#  • The bundle is ad-hoc signed here; the release re-signs it with Developer ID
#    inside package-manual.sh (nested-signing loop), then notarizes.
#  • Never bundle Grok 20.3.x. Its lossy encoder damaged every picture — ripples
#    up to 515 codes around edges and a 36 dB ceiling at any rate, in cinema
#    mode too — and a green suite hid it (2026-09-10). 20.4.2 fixed it upstream
#    ("returning to floating point forward wavelet transform").
#    J2KEncoderTests.testLossyEncodeKeepsHardEdgesIntact fails on a bad build;
#    run it after every re-bundle.
#  • The source is pinned: GROK_VERSION and GROK_COMMIT below are constants,
#    and the script refuses a checkout whose commit differs. The submodules are
#    the commits that tag records (checked too), and Mercury's Rust dependencies
#    are the ones in its Cargo.lock (the build must leave it unchanged).
#  • No local path may end up in the binaries (they are published): the C/C++
#    source and build trees are remapped with -ffile-prefix-map (which implies
#    -fdebug-prefix-map and -fmacro-prefix-map; all three are passed), so
#    __FILE__ in Highway's and Taskflow's messages reads `grok-<version>/…`,
#    and the Rust part gets the same through RUSTFLAGS --remap-path-prefix for
#    the trees, $CARGO_HOME (registry and git checkouts) and the toolchain.
#    The linker's debug map (N_OSO entries for the Rust standard library
#    objects inside libmercury.a, which carry debug info) is made relative with
#    -oso_prefix. The check before installing refuses any file whose bytes
#    still name the work directory, a home folder, a temporary folder or this
#    machine.
#  • The deployment target is pinned (26.0, what the bundled Grok has always
#    required): left to the compiler, it follows the SDK, and a newer Xcode
#    would silently make the tools refuse to start on older macOS.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Sources/AlphaSubToolBinaries/Resources/grok"
# Both directions ship: grk_decompress plays a DCP back, grk_compress authors
# one. They share the whole dylib closure, so bundling the pair costs one
# binary more, not one closure more.
TOOLS=(grk_decompress grk_compress)

GROK_URL="https://github.com/GrokImageCompression/grok.git"
GROK_VERSION="20.4.25"
GROK_COMMIT="46ab34dee9590dcd97026e40e9ecd9383706bcad"
DEPLOYMENT_TARGET="${GROK_DEPLOYMENT_TARGET:-26.0}"
JOBS="${GROK_JOBS:-4}"
BREW="$(brew --prefix 2>/dev/null || echo /opt/homebrew)"
for cmd in git cmake ninja cargo rustc dylibbundler; do
    command -v "$cmd" >/dev/null || { echo "✗ $cmd required (see the notes at the top)" >&2; exit 1; }
done
cargo --version >/dev/null 2>&1 || { echo "✗ cargo is on PATH but does not run — Mercury would be dropped" >&2; exit 1; }

# A clean tree per run, inside .build by default (never indexed, never committed).
if [ -z "${GROK_WORK_DIR:-}" ]; then
    mkdir -p "$ROOT/.build"; touch "$ROOT/.build/.metadata_never_index"
fi
WORK="${GROK_WORK_DIR:-$ROOT/.build/grok-v$GROK_VERSION}"
mkdir -p "$WORK"
# Physical path (no symlinks), so the prefix maps below match the paths the
# compilers actually see.
WORK="$(cd "$WORK" && pwd -P)"
case "$WORK" in
    *[[:space:]]*) echo "✗ the work directory must not contain spaces: $WORK" >&2; exit 1 ;;
esac
SRC="$WORK/src"
BUILD="$WORK/build"
STAGE="$WORK/stage"
rm -rf "$SRC" "$BUILD" "$STAGE"

echo "==> cloning Grok v$GROK_VERSION"
git clone -q -c advice.detachedHead=false --depth 1 --branch "v$GROK_VERSION" "$GROK_URL" "$SRC"
ACTUAL_COMMIT="$(git -C "$SRC" rev-parse 'HEAD^{commit}')"
[ "$ACTUAL_COMMIT" = "$GROK_COMMIT" ] \
    || { echo "✗ tag v$GROK_VERSION is commit $ACTUAL_COMMIT, not $GROK_COMMIT — refusing to build" >&2; exit 1; }
# Public submodules only. extern/grok-gpu-plugin is private and stays out.
for m in src/include/CLI11 src/lib/core/highway src/include/spdlog src/include/taskflow; do
    git -C "$SRC" submodule update -q --init --depth 1 "$m"
    want="$(git -C "$SRC" rev-parse "HEAD:$m")"
    got="$(git -C "$SRC/$m" rev-parse 'HEAD^{commit}')"
    [ "$want" = "$got" ] || { echo "✗ submodule $m is at $got, the tag records $want" >&2; exit 1; }
done
echo "  ✓ commit $ACTUAL_COMMIT, submodules at the commits it records"

# Prefix maps: the trees and Cargo's own folders become neutral names.
CARGO_HOME_DIR="$(cd "${CARGO_HOME:-$HOME/.cargo}" && pwd -P)"
RUST_SYSROOT="$(cd "$(cd "$SRC/mercury" && rustc --print sysroot)" && pwd -P)"
PREFIX_MAPS=""
RUST_REMAPS=""
for map in "$SRC=grok-$GROK_VERSION" "$BUILD=build"; do
    PREFIX_MAPS+=" -ffile-prefix-map=$map -fdebug-prefix-map=$map -fmacro-prefix-map=$map"
done
for map in "$SRC=grok-$GROK_VERSION" "$BUILD=build" "$CARGO_HOME_DIR=cargo" "$RUST_SYSROOT=rust"; do
    RUST_REMAPS+=" --remap-path-prefix=$map"
done

LINKER_FLAGS="-L$BREW/opt/little-cms2/lib -Wl,-oso_prefix,$WORK/"

# Homebrew's own `highway` headers in $BREW/include are older than Grok's
# vendored copy and shadow it (hwy then fails to compile), so the Homebrew
# prefix itself is ignored and each library is found through its opt/ prefix.
DEPS=(libtiff libpng jpeg-turbo little-cms2 fmt zstd xz)
PREFIXES="$(printf "$BREW/opt/%s;" "${DEPS[@]}")"
echo "==> configuring ($(cargo --version) for Mercury)"
cmake -S "$SRC" -B "$BUILD" -G Ninja -Wno-dev \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF \
    -DGRK_BUILD_DOC=OFF -DGRK_BUILD_CORE_EXAMPLES=OFF -DGRK_BUILD_CORE_SWIG_BINDINGS=OFF \
    -DGRK_BUILD_JPEG=OFF -DGRK_BUILD_LCMS2=OFF -DGRK_BUILD_LIBPNG=OFF -DGRK_BUILD_LIBTIFF=OFF \
    -DSPDLOG_FMT_EXTERNAL=ON \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
    -DCMAKE_C_FLAGS="$PREFIX_MAPS" -DCMAKE_CXX_FLAGS="$PREFIX_MAPS" \
    -DCMAKE_IGNORE_PREFIX_PATH="$BREW" -DCMAKE_PREFIX_PATH="$PREFIXES" \
    -DCMAKE_SHARED_LINKER_FLAGS="$LINKER_FLAGS" \
    -DCMAKE_EXE_LINKER_FLAGS="$LINKER_FLAGS" >"$WORK/configure.log"
echo "==> building (ninja -j$JOBS)"
RUSTFLAGS="${RUST_REMAPS# }" CARGO_BUILD_JOBS="$JOBS" \
    cmake --build "$BUILD" -j "$JOBS" >"$WORK/build.log" 2>&1 \
    || { tail -30 "$WORK/build.log" >&2; echo "✗ Grok build failed — full log: $WORK/build.log" >&2; exit 1; }
git -C "$SRC" diff --quiet HEAD \
    || { echo "✗ the build changed the Grok sources (Cargo.lock?) — refusing to bundle" >&2; exit 1; }
BIN="$BUILD/bin"
# "mercury compressed" is the encoder's own log line; without cargo the build
# succeeds anyway and the string is absent.
strings "$BIN/libgrokj2k.$GROK_VERSION.dylib" | grep -q "mercury compressed" \
    || { echo "✗ the build has no Mercury encoder (was cargo found at configure time?)" >&2; exit 1; }

# Everything is assembled in $STAGE and checked before it replaces anything.
mkdir -p "$STAGE"
for tool in "${TOOLS[@]}"; do
    echo "==> bundling $tool"
    cp "$BIN/$tool" "$STAGE/$tool"; chmod u+w "$STAGE/$tool"
done

# Collect the whole non-system dylib closure FLAT alongside the binary, with all
# references rewritten to @loader_path/<sibling> (flat layout so both the binary
# and the dylibs resolve their siblings correctly).
# `-x` is repeatable: one pass over both binaries so the shared closure is
# collected once and both ends of it get the same rewritten install names.
# `-s` resolves Grok's own @rpath libraries from the build tree.
( cd "$STAGE" && dylibbundler -of -cd -b -x ./grk_decompress -x ./grk_compress -s "$BIN" -d . -p @loader_path/ >/dev/null )
# Rpaths: the build tree's would leak a local path into the shipped files, and
# dylibbundler adds `@loader_path/` to libgrokj2kcodec a second time — dyld
# then refuses the library outright ("duplicate LC_RPATH"). Every file keeps
# at most one `@loader_path/` and nothing else.
for f in "$STAGE"/grk_* "$STAGE"/*.dylib; do
    rpaths="$(otool -l "$f" | awk '/cmd LC_RPATH/{r=1} r&&/ path /{print $2; r=0}')"
    [ -n "$rpaths" ] || continue
    while read -r rp; do
        install_name_tool -delete_rpath "$rp" "$f" 2>/dev/null || true
    done <<<"$rpaths"
    if grep -qx '@loader_path/' <<<"$rpaths"; then
        install_name_tool -add_rpath @loader_path/ "$f" 2>/dev/null
    fi
done

echo "==> ad-hoc signing (release re-signs with Developer ID)…"
( cd "$STAGE" && codesign -s - -f grk_decompress grk_compress ./*.dylib >/dev/null 2>&1 )

# Sanity, before anything reaches Resources/: no local path, user name or
# machine name in the files (the check of build-ffmpeg-lgpl.sh, plus raw bytes).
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
        echo "  (not installed; the files are left in $STAGE)" >&2
        return 1
    fi
    echo "  ✓ no local path, user name or machine name in the binaries"
}
echo "==> checking the binaries for local paths…"
check_no_local_paths "$STAGE"/grk_* "$STAGE"/*.dylib

# Replace what this script builds, but keep licenses/: the full licence texts of
# everything bundled here (THIRD-PARTY.md), which the build does not produce.
echo "==> installing into ${DEST}…"
mkdir -p "$DEST"
find "$DEST" -mindepth 1 -maxdepth 1 ! -name licenses -exec rm -rf {} +
cp -p "$STAGE"/grk_* "$STAGE"/*.dylib "$DEST/"

# AGPL source offer, naming the version actually bundled — read from the
# binary, so a re-bundle cannot leave the notice pointing at the old tag.
VERSION="$("$DEST/grk_compress" -V 2>/dev/null | head -1 | tr -d '[:space:]')"
[ -n "$VERSION" ] || { echo "✗ could not read the bundled Grok version" >&2; exit 1; }
[ "$VERSION" = "$GROK_VERSION" ] || { echo "✗ the bundled Grok reports $VERSION, not $GROK_VERSION" >&2; exit 1; }
cat > "$DEST/LICENSE-grok.txt" <<EOF
Grok (grk_decompress, grk_compress) — JPEG2000 codec — is licensed under the
GNU Affero General Public License v3.0 (AGPL-3.0). Copyright (c) Grok Image
Compression.

AlphaSub bundles grk_decompress and grk_compress, built from the unmodified
source of the tag below, and uses them ONLY as separate subprocesses (they
are not linked into AlphaSub).
The complete corresponding source code for this version of Grok is available
at:

    https://github.com/GrokImageCompression/grok  (tag: v${VERSION}, commit ${GROK_COMMIT})

A copy of the AGPL-3.0 is available at https://www.gnu.org/licenses/agpl-3.0.txt
EOF

echo "==> done: Grok $VERSION. Files:"
( cd "$DEST" && ls -1 | sed 's/^/    /' )
echo "==> verify self-contained:"
for tool in "${TOOLS[@]}"; do
    otool -L "$DEST/$tool" | tail -n +2 | grep -vE "/usr/lib/|/System/|@loader_path" \
        && { echo "✗ $tool: external deps remain" >&2; exit 1; } || echo "    OK $tool (self-contained)"
    otool -l "$DEST/$tool" | grep -A2 LC_RPATH | grep -q "$ROOT" \
        && { echo "✗ $tool: a build-tree rpath remains" >&2; exit 1; } || true
done
GRK_DEBUG=3 "$DEST/grk_compress" -V >/dev/null 2>&1 || { echo "✗ bundled grk_compress does not run" >&2; exit 1; }
