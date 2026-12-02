#!/usr/bin/env bash
#
# build-ffmpeg-lgpl.sh — build a minimal, fully-LGPL ffmpeg + ffprobe from
# source and install them into Sources/AlphaSubToolBinaries/Resources/ffmpeg/ for
# bundling. Unlike third-party static builds (typically GPL), this produces
# binaries AlphaSub can legally redistribute inside the DMG:
#
#   --disable-gpl --disable-nonfree     no x264/x265/fdk-aac ever linked
#   VideoToolbox enabled                hardware H.264/HEVC if ever needed
#   dnxhd encoder                       LGPL, in-tree (DNxHD/DNxHR export)
#   matroska/mov/mp4 muxers, aac, pcm   LGPL, in-tree
#
# AlphaSub only *needs* ffmpeg for: DNxHD/DNxHR encode, MKV muxing, mov_text,
# MKV import, and audio extraction — everything else is native AVFoundation.
# The component list below covers those plus common demux/decode so MKV
# import keeps working with the bundled binary.
#
# Usage:
#   bash scripts/build-ffmpeg-lgpl.sh              # build for the host arch
#   UNIVERSAL=1 bash scripts/build-ffmpeg-lgpl.sh  # arm64 + x86_64 + lipo
#   FFMPEG_WORK_DIR=/some/dir …                    # keep the build tree there
#   FFMPEG_JOBS=4 …                                # make parallelism (default 4)
#
# Requirements: Xcode CLT, yasm/nasm for x86_64 (brew install nasm), curl.
# Output: Resources/ffmpeg/{ffmpeg,ffprobe} + LICENSE.LGPL + BUILD-INFO.txt
#
# The source is pinned: FFMPEG_VERSION and FFMPEG_SHA256 below are constants,
# and the script refuses to build a tarball whose SHA-256 differs. These
# binaries decode untrusted media, so stay on the newest point release of the
# 7.1 branch. To move to a newer one:
#   1. download https://ffmpeg.org/releases/ffmpeg-<v>.tar.xz and its .asc;
#   2. check the signature with the FFmpeg release signing key
#      <ffmpeg-devel@ffmpeg.org>, fingerprint
#      FCF9 86EA 15E6 E293 A564  4F10 B432 2F04 D676 58D8 (published on
#      https://ffmpeg.org/download.html; key at https://ffmpeg.org/ffmpeg-devel.asc),
#      e.g. `gpg --dearmor < ffmpeg-devel.asc > ffmpeg.gpg &&
#      gpgv --keyring ./ffmpeg.gpg ffmpeg-<v>.tar.xz.asc ffmpeg-<v>.tar.xz`;
#   3. put the version and `shasum -a 256` of that verified tarball below.
set -euo pipefail

FFMPEG_VERSION="7.1.6"
FFMPEG_SHA256="d1406dea139dba8b99409d78222272fe25fe30cc5dad7e11c70874f45e4ed17f"
FFMPEG_URL="https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz"
JOBS="${FFMPEG_JOBS:-4}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Sources/AlphaSubToolBinaries/Resources/ffmpeg"
WORK="${FFMPEG_WORK_DIR:-$(mktemp -d)}"
KEEP_WORK="${FFMPEG_WORK_DIR:+1}"
[ -z "${KEEP_WORK}" ] && trap 'rm -rf "$WORK"' EXIT

echo "==> ffmpeg $FFMPEG_VERSION (LGPL) → $DEST"
mkdir -p "$DEST" "$WORK"
# Physical path (no symlinks), so the prefix maps below match the paths the
# compiler actually sees (configure resolves its source dir with `pwd`).
WORK="$(cd "$WORK" && pwd -P)"
case "$WORK" in
    *[[:space:]]*) echo "✗ the work directory must not contain spaces: $WORK" >&2; exit 1 ;;
esac

TARBALL="$WORK/ffmpeg-$FFMPEG_VERSION.tar.xz"
if [ ! -f "$TARBALL" ]; then
    echo "==> downloading ${FFMPEG_URL}…"
    curl -fsSL --proto '=https' --tlsv1.2 "$FFMPEG_URL" -o "$TARBALL.part"
    mv "$TARBALL.part" "$TARBALL"
fi
# Checked on every run, also for a tarball left in FFMPEG_WORK_DIR earlier.
ACTUAL_SHA256="$(shasum -a 256 "$TARBALL" | awk '{print $1}')"
if [ "$ACTUAL_SHA256" != "$FFMPEG_SHA256" ]; then
    echo "✗ SHA-256 mismatch for $(basename "$TARBALL") — refusing to build" >&2
    echo "  expected $FFMPEG_SHA256" >&2
    echo "  got      $ACTUAL_SHA256" >&2
    exit 1
fi
echo "  ✓ SHA-256 $FFMPEG_SHA256"
SRC="$WORK/ffmpeg-$FFMPEG_VERSION"
# Always unpack afresh from the verified tarball.
rm -rf "$SRC"
(cd "$WORK" && tar xf "$TARBALL")

# Minimal component set. --disable-everything, then whitelist.
CONFIG_COMMON=(
    --disable-gpl --disable-nonfree --disable-doc --disable-debug
    --disable-programs --enable-ffmpeg --enable-ffprobe
    --enable-static --disable-shared
    --disable-everything
    # --disable-everything does NOT stop external-library autodetection:
    # the native-arch pass found Homebrew's libX11 and dylib-linked it,
    # which dyld then refuses inside the signed app (Team ID mismatch —
    # broke DCP audio extraction on 1.5.0). Kill every desktop/display
    # dependency explicitly; devices are never used by AlphaSub.
    --disable-xlib --disable-libxcb --disable-sdl2
    --disable-indevs --disable-outdevs
    --enable-videotoolbox --enable-audiotoolbox

    # Encoders AlphaSub uses through ffmpeg.
    # prores_ks = the LGPL ProRes 4444 XQ encoder (AVFoundation rejects ap4x).
    # png + image2 = the still frames "Improve by Context" feeds to the
    # vision model (MediaClipExtractor writes frame_%04d.png).
    --enable-encoder=dnxhd,prores_ks,aac,pcm_s24le,pcm_s16le,mjpeg,png
    --enable-muxer=image2,image2pipe
    --enable-demuxer=image2,image2pipe
    --enable-decoder=png
    --enable-encoder=h264_videotoolbox,hevc_videotoolbox
    --enable-encoder=srt,ass,movtext,subrip,webvtt

    # Muxers (export) + demuxers (import/remux/extraction).
    # NB: the raw-PCM muxers are called `pcm_s16le`/`pcm_s24le` at configure
    # time even though ffmpeg lists (and `-f` takes) them as `s16le`/`s24le`.
    # Spelling them the short way here got them silently dropped, and audio
    # extraction died with "Requested output format 's16le' is not known".
    # configure ignores unknown component names without a word of warning —
    # the post-build check at the bottom of this script is the only guard.
    --enable-muxer=matroska,mov,mp4,mxf,wav,ipod,null,pcm_s16le,pcm_s24le,hls
    # rawvideo demuxer = the export engine's stdin pipe input (-f rawvideo).
    --enable-demuxer=rawvideo,matroska,mov,mpegts,wav,aac,mp3,flac,ogg,ass,srt,webvtt,mxf,avi

    # Decoders for MKV import remux/transcode + audio extraction + soft subs.
    --enable-decoder=h264,hevc,mpeg2video,mpeg4,vp8,vp9,av1,prores,dnxhd,mjpeg,rawvideo,jpeg2000
    --enable-decoder=aac,ac3,eac3,mp3,flac,vorbis,opus,pcm_s16le,pcm_s24le,pcm_s32le,pcm_f32le
    --enable-decoder=srt,ass,subrip,movtext,webvtt

    # Parsers/BSFs/protocols/filters the above need.
    --enable-parser=h264,hevc,mpegvideo,mpeg4video,aac,ac3,vp8,vp9,av1,mjpeg
    --enable-bsf=h264_mp4toannexb,hevc_mp4toannexb,extract_extradata,aac_adtstoasc
    --enable-protocol=file,pipe
    # Filters. Missing ones are fatal at runtime ("No such filter: 'x'"),
    # not silently skipped: 7.1 shipped without `highpass` and every
    # transcription died in audio extraction. Keep this in sync with the
    # filter names used in Swift (grep for '"-af"' / '"-vf"').
    --enable-filter=scale,format,aresample,anull,null,pan,aformat,volume,concat
    --enable-filter=highpass,lowpass,fps,atrim,trim,amix,aselect,select,setpts,asetpts
    --enable-swscale --enable-swresample
)

# No local path may end up in the binaries (they are published):
#  - no --prefix: configure stores its whole command line in the binary
#    (`ffmpeg -buildconf`) and derives the preset directory from the prefix,
#    so a work-dir prefix leaked it twice. The default (/usr/local) is neutral,
#    and the programs are copied straight from the build tree (`make` already
#    strips them) instead of `make install`.
#  - the source and build trees are remapped with -ffile-prefix-map (which
#    implies -fdebug-prefix-map and -fmacro-prefix-map), so __FILE__ in
#    av_assert* and friends reads `ffmpeg-<version>/…`. The flags go through
#    make's ECFLAGS (appended to CFLAGS, also used for Objective-C), not
#    --extra-cflags, which configure would record in the binary.
# The check after the build refuses any binary that still names the work
# directory, a home folder, a temporary folder or this machine.
build_arch() {  # $1 = arm64|x86_64
    local arch="$1"
    echo "==> configuring for ${arch}…"
    local build_dir="$WORK/build-$arch"
    rm -rf "$build_dir"; mkdir -p "$build_dir"
    local cross=""
    [ "$arch" != "$(uname -m)" ] && cross="--enable-cross-compile"
    local prefix_maps="-ffile-prefix-map=$SRC=ffmpeg-$FFMPEG_VERSION"
    prefix_maps+=" -fdebug-prefix-map=$SRC=ffmpeg-$FFMPEG_VERSION"
    prefix_maps+=" -ffile-prefix-map=$build_dir=build-$arch"
    prefix_maps+=" -fdebug-prefix-map=$build_dir=build-$arch"
    (
        cd "$build_dir"
        # shellcheck disable=SC2086  # $cross is deliberately word-split (one flag or empty)
        "$SRC/configure" \
            --arch="$arch" \
            --cc="clang -arch $arch" \
            $cross \
            --target-os=darwin \
            "${CONFIG_COMMON[@]}" > configure.log
        echo "==> building ${arch} with make -j$JOBS (this takes a few minutes)…"
        make -j"$JOBS" ECFLAGS="$prefix_maps" > build.log 2>&1
    )
}

STAGE="$WORK/stage"
rm -rf "$STAGE"; mkdir -p "$STAGE"
if [ "${UNIVERSAL:-0}" = "1" ]; then
    build_arch arm64
    build_arch x86_64
    for tool in ffmpeg ffprobe; do
        lipo -create "$WORK/build-arm64/$tool" "$WORK/build-x86_64/$tool" \
             -output "$STAGE/$tool"
    done
else
    build_arch "$(uname -m)"
    for tool in ffmpeg ffprobe; do
        cp "$WORK/build-$(uname -m)/$tool" "$STAGE/$tool"
    done
fi
chmod 755 "$STAGE/ffmpeg" "$STAGE/ffprobe"

# Sanity, before anything reaches Resources/: no local path, user name or
# machine name in the binaries.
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
            # The raw bytes too: Apple's strings skips the symbol table, where a
            # debug-map path can hide (as build-grok.sh found).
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
check_no_local_paths "$STAGE/ffmpeg" "$STAGE/ffprobe"
cp "$STAGE/ffmpeg" "$STAGE/ffprobe" "$DEST/"

# LGPL compliance: license text + build info (config line documents the
# LGPL configuration; source offer = the ffmpeg.org tarball URL + version).
cp "$SRC/COPYING.LGPLv2.1" "$DEST/LICENSE.LGPL"
cat > "$DEST/BUILD-INFO.txt" <<EOF
ffmpeg $FFMPEG_VERSION — LGPL v2.1+ build for AlphaShared (AlphaSUB, AlphaDCP)
Source: $FFMPEG_URL (unmodified)
SHA-256: $FFMPEG_SHA256
Verified: the tarball's signature (.asc) checked with the FFmpeg release
signing key <ffmpeg-devel@ffmpeg.org>, fingerprint
FCF9 86EA 15E6 E293 A564  4F10 B432 2F04 D676 58D8; scripts/build-ffmpeg-lgpl.sh
pins this SHA-256 and refuses any other tarball.
Configured with: --disable-gpl --disable-nonfree (no GPL or nonfree
components are compiled in; see LICENSE.LGPL for terms). Full
configuration: \`ffmpeg -buildconf\`.
Architectures: $(lipo -archs "$DEST/ffmpeg")
Built: $(date -u +%Y-%m-%dT%H:%M:%SZ) on macOS $(sw_vers -productVersion), $(clang --version 2>/dev/null | sed -n 1p)
EOF

# Sanity: every component AlphaSub actually invokes must be in the binary.
# A missing one is not a graceful degradation — ffmpeg aborts the whole
# command ("No such filter: 'highpass'", "Requested output format 's16le'
# is not known"), which is how 1.5.5 shipped with transcription dead. These
# are ffmpeg's *runtime* names (what `-f`/`-af` take), which differ from the
# configure names above for the raw-PCM muxers.
check_components() {  # $1 = listing flag (filters|encoders|muxers|…), $@ = names
    local kind="$1"; shift
    local listing missing=()
    listing="$("$DEST/ffmpeg" -hide_banner "-$kind" 2>/dev/null)"
    for name in "$@"; do
        # Entries look like " TSC highpass  A->A  …" / " E s16le  PCM …",
        # and some (de)muxers share one line under comma-joined aliases
        # (" D  matroska,webm  Matroska / WebM"), so commas delimit too.
        grep -qE "(^|[[:space:],])$name([[:space:],]|$)" <<< "$listing" || missing+=("$name")
    done
    if [ ${#missing[@]} -gt 0 ]; then
        echo "✗ built ffmpeg is missing $kind: ${missing[*]}" >&2
        echo "  (check the --enable-$(sed 's/s$//' <<< "$kind")= names — configure" >&2
        echo "   ignores unknown component names silently)" >&2
        return 1
    fi
    echo "  ✓ $kind: $*"
}
echo "==> verifying components AlphaSub depends on…"
FAILED=0
check_components filters highpass pan fps scale format aresample concat || FAILED=1
check_components encoders dnxhd prores_ks aac pcm_s16le pcm_s24le png mjpeg \
    h264_videotoolbox hevc_videotoolbox || FAILED=1
check_components muxers matroska mov mp4 mxf wav s16le s24le image2 null || FAILED=1
check_components demuxers matroska mov mxf wav rawvideo image2 avi || FAILED=1
check_components decoders h264 hevc prores dnxhd jpeg2000 aac ac3 eac3 mp3 png || FAILED=1
if [ "$FAILED" -ne 0 ]; then
    echo "✗ the ffmpeg just installed into Resources/ cannot run AlphaSub's" >&2
    echo "  commands — fix the whitelist above and re-run before packaging." >&2
    exit 1
fi

# Sanity: the banner must NOT report --enable-gpl.
if "$DEST/ffmpeg" -version | head -3 | grep -q -- "--enable-gpl"; then
    echo "✗ built ffmpeg reports --enable-gpl — refusing to install" >&2
    exit 1
fi
"$DEST/ffmpeg" -version | head -2
echo "==> LGPL ffmpeg installed into Resources/ffmpeg/"
