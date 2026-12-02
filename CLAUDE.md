# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

AlphaShared is the Swift package **AlphaSUB** (subtitling) and **AlphaDCP**
(DCP authoring) are both built on. It holds everything the two products
genuinely have in common and nothing either one owns alone.

| Repository | Holds |
|---|---|
| `AlphaShared` (here) | Model, formats, DCP read/write, UI chrome, video, waveform, render, colour, tool binaries |
| `AlphaSub` | The AlphaSUB app: editor UI, spelling, AI, transcription, collaboration |
| `AlphaDCP` | The AlphaDCP app: DCP authoring, reels, CPL/PKL, validation |

Changes here reach an app only when it bumps its dependency, so a fix is not
delivered until it is committed, **tagged**, and the version raised in the app's
`Package.swift`.

## Release line

There is one line, `main`, for both apps. Fixes go on `main` first. Apps pin
`.upToNextMinor(from:)`, so moving to a new minor is always an explicit bump in
the app — a tag here changes nothing until then.

## Zero external package dependencies

This is the property to protect, and it is not an accident. The apps pull in
MLX, WhisperKit, FluidAudio and swift-transformers, which drag along a Swift
6.1 toolchain requirement. None of that is needed to build a DCP, so keeping this package dependency-free means
the DCP half compiles on a bare machine with a stock toolchain.

Adding a `.package(...)` here gives that up for both products at once.

The one binary input is `ASDCPLib.xcframework`, fetched by
`binaryTarget(url:checksum:)` from a public GitHub release. It is a binary
target specifically because **SwiftPM refuses a remote dependency containing
`unsafeFlags`**, which is what linking asdcplib by library-search-path
required. Rebuild it with `scripts/build-asdcp.sh` then
`scripts/make-asdcp-xcframework.sh`, publish under a **new immutable tag**, and
update URL and checksum together — SwiftPM caches by checksum and refuses a tag
whose contents changed.

## Commands

```bash
swift build
swift test          # about 2700 tests in 13 test targets
swift test --filter AlphaSubDCPTests
swift test --filter AlphaSubFormatsTests.SRTFormatTests
```

Run the suite serially. Throughput, leak and SecureMode tests fail under
`--parallel` from CPU starvation rather than any regression; verify a failure in
isolation before believing it. Never run two `swift test` at once.

Real-world material is never committed (it belongs to its rights holders).
Tests that need it read `ALPHASHARED_PRIVATE_SAMPLES` (subtitle samples) or
`ALPHASHARED_FIXTURES` (DCPs, MXFs) through the `PrivateFixtures` helper copied
into each test target, and skip when the variable is unset or the file is
missing; README.md lists the expected names. Never put a real film title,
company, person, cinema, projector serial or absolute path to your machine in a
test, a comment or a fixture — use the demo film "A Quiet Sea" (`AQuietSea`),
`ExampleFilm`, distributor `XYZ`, facility `DEMO`, serials like
`Barco-ICMP.0000000001`. `RegenEncryptedDCPTests` and `GenerateSampleVF` write
into `ALPHASHARED_FIXTURES` and run only with `REGEN_DCP=1` / `REGEN_KDM=1`.

`Vendor/DeckLinkSDK/include/` is empty in git: without Blackmagic's headers
`DeckLinkBridge` compiles a stub (no devices). See `Vendor/DeckLinkSDK/README.md`.

## Architecture

31 targets, 20 products. The main ones:

| Target | Path | Purpose |
|--------|------|---------|
| `AlphaSubCore` | `Sources/AlphaSub/Core/` | Data model, format protocols, format registry |
| `AlphaSubFormats` | `Sources/AlphaSub/Formats/` | All import/export format handlers |
| `AlphaSubUI` | `Sources/AlphaSub/UI/` | SwiftUI + AppKit views shared by both apps |
| `AlphaSubVideo` | `Sources/AlphaSub/Video/` | AVFoundation playback engine |
| `AlphaSubWaveform` | `Sources/AlphaSub/Waveform/` | Waveform + spectrogram rendering |
| `AlphaSubRender` / `AlphaSubVideoExport` | `Sources/AlphaSub/Render/`, `VideoExport/` | Burn-in and video export |
| `AlphaSubDCPRead` / `DCPWrite` / `DCPNaming` / `DCPPlayback` / `DCPExport` | `Sources/AlphaSub/DCP*/` | DCP reading, writing, DCNC naming, JPEG 2000 playback |
| `AlphaSubColor` | `Sources/AlphaSub/Color/` | XYZ/DCDM colour science |
| `AlphaSubToolBinaries` | `Sources/AlphaSubToolBinaries/` | Bundled ffmpeg, grok, asdcp |
| `ASDCPBridge` / `DeckLinkBridge` / `ObjCExceptionCatcher` | `Sources/*/` | ObjC++ bridges |

### Core Data Model (`AlphaSubCore`)

`SubtitleDocument` → `[Track]` → `[Subtitle]` → `[TextBlock]` → `[TextSegment]`

- **`Timecode`** — frame-accurate, stored as `Int64 totalFrames + FrameRate`.
  Parses both SMPTE (`HH:MM:SS:FF`) and millisecond (`HH:MM:SS,mmm`) formats.
  Drop-frame uses `;`. Note that `fromSeconds` **floors** (playback) while
  ms-parsing and `converted(to:)` round to nearest — collapsing those re-breaks
  a fixed bug.
- **`TextStyle`** — `OptionSet` bitmask (italic, bold, underline, ruby,
  strikethrough) enabling partial inline styling within a line.
- **`Subtitle`** — positioning (`VerticalPosition`, `HorizontalPosition`), flags
  (`isForced`, `isMusic`, `isOffSpeech`, `isNewScene`), an `isAI` marker, and
  CPS computed from `textBlocks`.
- **`FormatMetadata`** — `[String: String]` on `Track` for lossless
  round-tripping of format-specific fields that don't map to the core model.
- **`featureMetadata`** — `[String: Data]` on `SubtitleDocument` for inert
  beta-feature payload. Stable releases preserve it unchanged.
- Native project file format is JSON (`SubtitleDocument` via `JSONEncoder`).

### Format System (`AlphaSubFormats`)

Every format implements one or both static protocols from `FormatProtocol.swift`:

```swift
protocol FormatImporter {
    static var formatID: FormatID { get }
    static func canImport(_ data: Data) -> Bool   // sniff bytes for auto-detection
    static func import(_ data: Data, options: ImportOptions?) throws -> [Track]
}

protocol FormatExporter {
    static var formatID: FormatID { get }
    static func export(_ tracks: [Track], options: ExportOptions?) throws -> Data
    // exportToFiles() has a default implementation wrapping the above
}
```

`FormatRegistry.shared` is a singleton populated at launch by
`registerAllFormats()` in `FormatStubs.swift`. New formats must be added there.
(The PNG-sequence exporter is the exception: it lives in `AlphaSubRender` and is
registered from the app, so it is invisible to `registerAllFormats()`.)

Implemented: SRT, EBU STL, SCC, WebVTT, TTML (+ Netflix/Amazon/iTunes/DaVinci
variants), ASS, TXT, AVID, FCP7/Premiere xmeml, DCP SMPTE 428-7, DCP InterOp.

Multi-file exports (e.g. DCP with font bundles) use `ExportResult` with multiple
`ExportFile` entries instead of raw `Data`.

### Adding a New Format

1. Create `Sources/AlphaSub/Formats/XYZFormat.swift` conforming to
   `FormatImporter` and/or `FormatExporter`.
2. Add a `FormatID` static constant in `Core/FormatProtocol.swift`.
3. Register it in `registerAllFormats()` in `Formats/FormatStubs.swift`.
4. Add tests in `Tests/FormatTests/` with synthetic input written in the test;
   a real-world file goes in `ALPHASHARED_PRIVATE_SAMPLES`, never in git.

## Localization

`Localization/Shared.xcstrings` holds the 923 keys **shared code** renders.
Nothing here compiles a `.lproj`: `LocalizedStringKey` resolves against
`Bundle.main`, which is the running app's bundle, so each app merges this
catalog with its own and compiles the union.

```bash
python3 scripts/gen_localizations.py      # T in this file is the source of truth
python3 scripts/check-localizations.py    # MISSING is fatal; unused is not
```

Unused keys are deliberately not drift here: this catalog's consumers are not in
this repository, so "used" cannot be decided from inside it, and keys no tool
can attribute are kept here on purpose so neither app loses one. `GLOSSARY.md`
governs tone and terminology for all three catalogs.

## Tool binaries are committed

`Sources/AlphaSubToolBinaries/Resources/` carries real ffmpeg, grok and asdcp
executables (~47 MB) in git, on purpose. An app consuming this package remotely
receives it as a SwiftPM checkout, and nothing can run a fetch script into a
checkout before the resource bundle is built — an uncommitted binary is simply
absent and the bundle ships **empty with no error**.

Resource-bundle names are `<Package>_<Target>.bundle`, so they are
`AlphaShared_*` here. Code that hardcodes `AlphaSub_*` will silently find
nothing.

## Open source

AlphaShared and every app of the Alpha suite are **open source under
GPL-3.0-only** (with the DeckLink additional permission in
`LICENSE-DeckLink-exception.md`);
the public home of each repository is `github.com/cobaltfilms/<Repo>`.

- **Nothing secret or private may live in the sources**: no token, key,
  certificate, host name, LAN address or client material.
- The updater reads a public, anonymous feed (`UpdateFeed`: appcasts on
  raw.githubusercontent.com, notes from the GitHub releases API, downloads only
  under `github.com/cobaltfilms/AlphaSub/releases/download/`) and carries no
  credential; `UpdateFeedTests` keeps it that way. Another app adopts the
  updater with `UpdateManager(feed: .gitHub(product:repository:))`.
- Third-party obligations are in `THIRD-PARTY.md`: grok stays AGPL and a
  subprocess, ffmpeg LGPL, asdcplib BSD-3, OpenSSL Apache-2.0.

## Licences

AlphaShared's own code is GPL-3.0-only (`LICENSE`, plus the DeckLink additional
permission in `LICENSE-DeckLink-exception.md`). `THIRD-PARTY.md` is the written offer. asdcplib is BSD-3, OpenSSL Apache-2.0,
the bundled ffmpeg LGPL, and grok AGPL — the last is why it is invoked as a
subprocess and never linked.
