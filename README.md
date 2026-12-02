# AlphaShared

The Swift package that Cobalt Films' macOS apps **AlphaSUB** (subtitling) and
**AlphaDCP** (DCP authoring) are built on. It holds everything the two
products genuinely have in common and nothing either one owns alone: the
subtitle data model and formats, DCP reading and writing, JPEG 2000 playback,
rendering, colour science and the shared SwiftUI/AppKit interface.

```
AlphaShared  ──┬──▶  AlphaSUB
               └──▶  AlphaDCP
```

AlphaShared is free software under the **GNU General Public License, version 3
only** (SPDX: `GPL-3.0-only`, [`LICENSE`](LICENSE)), with an additional
permission for the Blackmagic DeckLink SDK
([`LICENSE-DeckLink-exception.md`](LICENSE-DeckLink-exception.md), GPL-3.0
section 7), like every app of the Alpha suite. Third-party components and
their licences are listed in [`THIRD-PARTY.md`](THIRD-PARTY.md).

Copyright © 2026 Cobalt Films. Contributions are accepted under the same terms —
GPL-3.0-only with the DeckLink additional permission — so that the permission
covers every part of the program.

## What is in here

| Area | Targets |
|---|---|
| Model & formats | `AlphaSubCore`, `AlphaSubFormats`, `AlphaSubProjectIO` |
| DCP | `AlphaSubDCPRead`, `AlphaSubDCPWrite`, `AlphaSubDCPNaming`, `AlphaSubDCPPlayback`, `AlphaSubDCPExport`, `ASDCPBridge` |
| Media | `AlphaSubVideo`, `AlphaSubWaveform`, `AlphaSubRender`, `AlphaSubVideoExport`, `AlphaSubColor`, `AlphaSubAudio`, `AlphaSubJ2K`, `AlphaSubScopes` |
| Shell | `AlphaSubUI`, `AlphaSubLanguage`, `AlphaSubToolBinaries` |
| Support | `ObjCExceptionCatcher`, `DeckLinkBridge` |

What is deliberately **not** here: transcription, AI, spelling/Hunspell and
collaboration (AlphaSUB only), and the reel/CPL authoring UI (AlphaDCP only).

## Build

Requirements: macOS 14 or later and Xcode (Swift 5.10 or later).

```bash
swift build
swift test          # about 2700 tests in 13 test targets; run serially
```

Run the suite serially. Several timing and throughput tests fail under
`--parallel` from CPU starvation rather than from any regression, and two
`swift test` runs at once do the same to each other.

### Zero external package dependencies

This is the property to protect. The apps pull in MLX, WhisperKit, FluidAudio
and swift-transformers, which bring a newer toolchain requirement; none of that
is needed to build a DCP, so this package depends on no other Swift package and
the DCP half compiles on a bare machine with a stock toolchain. Adding a
`.package(...)` here gives that up for both products at once.

### The one binary input: ASDCPLib

[asdcplib](https://github.com/cinecert/asdcplib) (with OpenSSL's `libcrypto`)
is linked as `ASDCPLib.xcframework`, which SwiftPM downloads from a public
GitHub release — the URL and checksum are in `Package.swift`
(`https://github.com/cobaltfilms/AlphaSub/releases/download/vendor-asdcplib-20260906/ASDCPLib.xcframework.zip`).
It is a binary target because SwiftPM refuses a remote dependency containing
`unsafeFlags`, which linking asdcplib by library search path would need.
Rebuild it from source with `scripts/build-asdcp.sh` then
`scripts/make-asdcp-xcframework.sh`, publish it under a **new** tag, and update
URL and checksum together — SwiftPM caches by checksum and refuses a tag whose
contents changed.

### Bundled tool binaries are committed

`Sources/AlphaSubToolBinaries/Resources/` carries ffmpeg/ffprobe (LGPL build),
Grok (AGPL, run as a separate process) and the asdcplib tools in git, on
purpose: an app consuming this package receives it as a SwiftPM checkout, and
nothing can run a fetch script into a checkout before the resource bundle is
built. Anything uncommitted is simply absent, and the bundle ships empty
**without an error**. The scripts that produce them are in `scripts/`
(`build-ffmpeg-lgpl.sh`, `build-grok.sh`, `build-asdcp-tools.sh`).

## Not included

- **Blackmagic DeckLink SDK headers.** `Vendor/DeckLinkSDK/include/` is empty
  in this repository. Without the headers `DeckLinkBridge` compiles a stub: no
  devices, and every output call is a no-op; everything else builds and runs.
  To build SDI output, download the Desktop Video SDK from Blackmagic Design and
  either copy its `Mac/include/` files into `Vendor/DeckLinkSDK/include/`
  (ignored by git) or pass an absolute path at build time:
  `swift build -Xcc -I/path/to/SDK/Mac/include`. An app that depends on this
  package must do the same in its own build, or it ships the stub. Conveying
  such a build is covered by the DeckLink additional permission above.
  See [`Vendor/DeckLinkSDK/README.md`](Vendor/DeckLinkSDK/README.md).
- **Real-world test material.** Subtitle files and DCPs from real productions
  belong to their rights holders and are not distributed. The tests that need
  them skip (see below).

## Tests that need private fixtures

A plain `swift test` on a fresh clone passes: every test that needs material
not in the repository skips with a message naming what it looks for. To run
them, point two environment variables at folders that hold the material:

| Variable | Holds |
|---|---|
| `ALPHASHARED_PRIVATE_SAMPLES` | subtitle samples, laid out as below |
| `ALPHASHARED_FIXTURES` | DCP packages and media files, by the names below |

`ALPHASHARED_PRIVATE_SAMPLES`:

```
srt/*.srt                     real SRT files (all are imported); srt/sample_B.srt is also format-detected
stl/*.stl                     real EBU STL files
dcp_xml/*.xml                 real SMPTE DCP subtitle XML; sample_A_DCP.xml, sample_C_DCP_EN.xml (25 fps)
mvtt/sample_A.mvtt            Annotation Edit project (recent, 25 fps); mvtt/sample_B.mvtt (older, top cues)
long_FR.srt                   a long real-world French SRT (lint and layout-fix probes)
reference_FR.stl              a broadcast-delivery reference STL (ISO 6937 accents)
encrypted_dcp/                encrypted_sub.mxf and the test.dcpdig holding its keys
tears-of-steel/*.mp4          "Tears of Steel" (Blender Foundation, CC BY 3.0)
```

`ALPHASHARED_FIXTURES` (folders are DCP packages; symbolic links are fine):

```
short-iop-ov/  short-smpte-ov/          a short's InterOp and SMPTE OVs (Resolve, 2K scope, 5.1)
short-iop-picture.mxf  short-smpte-picture.mxf   their picture track files
reels-smpte-ov/                         a multi-reel SMPTE OV; reels-picture-a.mxf, reels-picture-b.mxf from it
short-encrypted-smpte-ov.keys.json      keys of an encrypted SMPTE OV; short-encrypted-smpte-picture.mxf its picture
short-encrypted-vf-fr/                  an encrypted package with its sibling .dcpdig
short-smpte-export-subtitle.mxf         a subtitle track file written by AlphaSub
feature-smpte-ov/  feature-smpte-vf/    a feature OV (25 fps, 5.1 in 16 channels) and a VF referencing it
feature-rewrapped-audio.mxf             that OV's sound track after an AlphaDCP rewrap
easydcp-encrypted-feature.dcpdig        an easyDCP key digest
easydcp-player-certificate/             a recipient certificate (KDM tests)
tears-of-steel-smpte-picture.mxf        picture track of a Tears of Steel DCP (throughput)
demo-dcp/film/                          the "A Quiet Sea" demo package
StEM2_IMF_24_ENG-IAB.mxf, 788782_StEM-2_…_SMPTE_OV/   ASC StEM2 test material (IAB, Atmos)
```

A few tests have their own variables (`ALPHASUB_AUDIO_SAMPLE`,
`ALPHASUB_TEST_CERTS`, `ALPHASUB_TEST_SUBS`, `ALPHASUB_ATMOS_DCP`,
`ALPHASHARED_QC_SAMPLE`); performance tests run only with
`ALPHASUB_PERF_TESTS=1`. Tests write only to temporary folders, except the
generators that write test DCPs and KDMs into `ALPHASHARED_FIXTURES`, which run
only with `REGEN_DCP=1` (or `REGEN_KDM=1`).
