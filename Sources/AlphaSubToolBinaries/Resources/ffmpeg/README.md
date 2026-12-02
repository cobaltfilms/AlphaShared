# Bundled ffmpeg

`ffmpeg` and `ffprobe` in this folder are committed to the repository and ship
inside the apps' bundles (SwiftPM resource `.copy("Resources/ffmpeg")`), so
users need no Homebrew install.

- **Version:** ffmpeg 7.1.6 (newest point release of the 7.1 branch), built
  from the unmodified upstream tarball
  <https://ffmpeg.org/releases/ffmpeg-7.1.6.tar.xz>, SHA-256
  `d1406dea139dba8b99409d78222272fe25fe30cc5dad7e11c70874f45e4ed17f`.
- **How the source is verified:** the tarball's signature
  (`ffmpeg-7.1.6.tar.xz.asc`) was checked with the FFmpeg release signing key
  `<ffmpeg-devel@ffmpeg.org>`, fingerprint
  `FCF9 86EA 15E6 E293 A564  4F10 B432 2F04 D676 58D8` (the fingerprint
  published on <https://ffmpeg.org/download.html>; the same key from
  ffmpeg.org and from keyserver.ubuntu.com). The build script pins that
  tarball's SHA-256 and refuses to build anything else.
- **Licence:** LGPL-2.1-or-later. The build is configured with
  `--disable-gpl --disable-nonfree`, so no GPL or non-free component is
  compiled in. The licence text is `LICENSE.LGPL`; `BUILD-INFO.txt` records the
  source and configuration, and `ffmpeg -buildconf` prints the full
  configure line.
- **How it is built:** [`scripts/build-ffmpeg-lgpl.sh`](../../../../scripts/build-ffmpeg-lgpl.sh)
  downloads that tarball, checks its SHA-256 and configures a minimal static
  build (only the encoders, decoders, muxers, demuxers and filters the apps
  use). The committed binaries are universal (arm64 + x86_64): `UNIVERSAL=1 bash
  scripts/build-ffmpeg-lgpl.sh`. The script remaps the source and build paths
  (`-ffile-prefix-map`) and passes no `--prefix`, so no path, user name or
  machine name of the build Mac ends up in the binaries; it checks this before
  installing them. They link only macOS system libraries and frameworks and
  are ad-hoc signed; the apps re-sign them when they are packaged.
- **Updating:** these binaries decode untrusted media (imports, DCP audio and
  proxies). Follow new 7.1.x point releases; the steps are at the top of the
  build script.

At run time `FFTool` (`Sources/AlphaSub/Core/FFTool.swift`) resolves the bundled
copy first and falls back to an `ffmpeg` on the `PATH`.
