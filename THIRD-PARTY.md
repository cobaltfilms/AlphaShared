# Third-Party Components & Source Offer

AlphaShared's own code is licensed under the GNU General Public License,
version 3 only (SPDX: `GPL-3.0-only`, `LICENSE`), with an additional permission
for the Blackmagic DeckLink SDK (`LICENSE-DeckLink-exception.md`). This file
lists the third-party components this repository contains, links or loads, and
is the **written source offer** the LGPL and AGPL require for the components
redistributed here in binary form. The apps built on AlphaShared (AlphaSUB,
AlphaDCP) list what they add in their own `THIRD-PARTY.md`.

AlphaShared depends on no other Swift package.

## Linked: asdcplib and OpenSSL (`ASDCPLib.xcframework`)

- **asdcplib** (CineCert) — BSD-3-Clause — <https://github.com/cinecert/asdcplib>.
- **OpenSSL 3 `libcrypto`** — Apache-2.0 — <https://www.openssl.org/source/>
  (taken from Homebrew `openssl@3`).
- A binary target downloaded from a public GitHub release; the URL and
  checksum are in `Package.swift`. Built by
  [`scripts/build-asdcp.sh`](scripts/build-asdcp.sh) and
  [`scripts/make-asdcp-xcframework.sh`](scripts/make-asdcp-xcframework.sh);
  asdcplib's `COPYING` travels inside the XCFramework.
- **Known gap:** `scripts/build-asdcp.sh` (the XCFramework) clones the
  repository's current HEAD rather than a pinned tag or commit, and the
  revision of the published XCFramework is not recorded. The bundled `asdcp-*`
  tools are pinned: `scripts/build-asdcp-tools.sh` fetches commit
  `905d6047f67c8211c2d22f29fb0e2e44c142b59b` and refuses any other.

## Bundled subprocess tools (`Sources/AlphaSubToolBinaries/Resources/`)

These run as **separate helper processes**; none is linked into AlphaShared or
an app. Each folder carries the full licence texts (`licenses/` for grok and
asdcp).

| Binary | Licence | Licence text | Source |
|---|---|---|---|
| `ffmpeg/ffmpeg`, `ffmpeg/ffprobe` (7.1.6, universal) | LGPL-2.1-or-later | `ffmpeg/LICENSE.LGPL` | unmodified <https://ffmpeg.org/releases/ffmpeg-7.1.6.tar.xz> (SHA-256 `d1406dea139dba8b99409d78222272fe25fe30cc5dad7e11c70874f45e4ed17f`; signature checked with the FFmpeg release signing key `FCF986EA15E6E293A5644F10B4322F04D67658D8`; the build script pins the SHA-256 and refuses any other tarball), `--disable-gpl --disable-nonfree` (`BUILD-INFO.txt`); [`scripts/build-ffmpeg-lgpl.sh`](scripts/build-ffmpeg-lgpl.sh) |
| `grok/grk_decompress`, `grk_compress`, `libgrokj2k`, `libgrokj2kcodec` (20.4.25) | AGPL-3.0 | `grok/licenses/grok-20.4.25-LICENSE-AGPL-3.0.txt` | unmodified tag `v20.4.25` (commit `46ab34dee9590dcd97026e40e9ecd9383706bcad`, pinned and verified by the script) of <https://github.com/GrokImageCompression/grok>, compiled by [`scripts/build-grok.sh`](scripts/build-grok.sh) |
| compiled into `libgrokj2k` / `libgrokj2kcodec` | highway 1.3.0 (Apache-2.0 or BSD-3), taskflow 4.1.0 (MIT), OpenJPH-derived HTJ2K coder (BSD-2), spdlog 2.0.0 (MIT), CLI11 2.5.0 (BSD-3), Rust crate thiserror 2.0.18 (MIT or Apache-2.0), Rust standard library 1.89.0 (MIT or Apache-2.0) | `grok/licenses/` (one file each) | vendored in the Grok tag above; Rust from rustup |
| `grok/libtiff.6` | libtiff 4.7.2 (libtiff licence) | `grok/licenses/libtiff-4.7.2-LICENSE.md.txt` | Homebrew `libtiff` |
| `grok/libpng16.16` | libpng 1.6.59 (libpng licence) | `grok/licenses/libpng-1.6.59-LICENSE.txt` | Homebrew `libpng` |
| `grok/libjpeg.8.3.2` | libjpeg-turbo 3.2.1 (IJG, BSD-3, zlib) | `grok/licenses/libjpeg-turbo-3.2.1-*.txt` | Homebrew `jpeg-turbo` |
| `grok/liblcms2.2` | Little CMS 2.19.1 (MIT) | `grok/licenses/little-cms2-2.19.1-LICENSE.txt` | Homebrew `little-cms2` |
| `grok/liblzma.5` | xz 5.8.4 (0BSD) | `grok/licenses/xz-5.8.4-*.txt` | Homebrew `xz` |
| `grok/libzstd.1.5.7` | zstd 1.5.7 (BSD-3, used under it; dual-licensed with GPL-2.0) | `grok/licenses/zstd-1.5.7-*.txt` | Homebrew `zstd` |
| `grok/libfmt.12.2.0` | fmt 12.2.0 (MIT) | `grok/licenses/fmt-12.2.0-LICENSE.txt` | Homebrew `fmt` |
| `grok/libwebp.7.2.0`, `grok/libsharpyuv.0.1.2` | libwebp 1.6.0 (BSD-3) | `grok/licenses/libwebp-libsharpyuv-1.6.0-COPYING.txt` | Homebrew `webp` |
| `asdcp/asdcp-info`, `asdcp/asdcp-unwrap` | BSD-3-Clause | `asdcp/licenses/asdcplib-COPYING.txt` | <https://github.com/cinecert/asdcplib> at commit `905d6047f67c8211c2d22f29fb0e2e44c142b59b` (pinned and verified by the script), built without XML support by [`scripts/build-asdcp-tools.sh`](scripts/build-asdcp-tools.sh) |
| `asdcp/libcrypto.3.dylib` | OpenSSL 3.6.3 (Apache-2.0) | `asdcp/licenses/openssl-3.6.3-LICENSE.txt` | <https://github.com/openssl/openssl> tag `openssl-3.6.3` (Homebrew `openssl@3`) |

The Homebrew libraries are the unmodified bottles of those versions; their
source is available from each project and with `brew fetch --deps grokj2k`.
The libjpeg-turbo licence asks for this acknowledgement: *this software is
based in part on the work of the Independent JPEG Group.*

Grok is AGPL-3.0, which is why it is only ever started as a subprocess. Its
complete corresponding source is the tag above.

## Data: ISDCF language registry

`Sources/AlphaSub/DCPNaming/Resources/isdcf_languages.json` is a snapshot
(schema 1.0.1, last modified 2026-03-03) of the ISDCF language registry
(<https://registry.isdcf.com/languages>), used to map DCNC language codes
to RFC 5646 tags.

- Source: <https://github.com/ISDCF/registries> (`src/main/data/languages.json`),
  as served by the registry site, with its `schemaVersion` / `lastModified`
  wrapper.
- Copyright (c), InterSociety Digital Cinema Forum (ISDCF).
- Licence: Creative Commons Attribution 4.0 International (CC BY 4.0),
  <https://creativecommons.org/licenses/by/4.0/>, as stated in the upstream
  `LICENSE.txt`.
- Not modified by this package: it is the registry's file as published on
  the date above. It may lag upstream — compared on 2026-12-14, upstream had
  since added two entries (`MIC`, Spanish Sign Language) and corrected the
  spelling of one name (`EAU`); every other row is identical.

## Loaded at run time, not distributed: Blackmagic DeckLink

SDI output (`DeckLinkBridge`) uses the Blackmagic **Desktop Video SDK**. Its
headers are **not distributed** with AlphaShared: `Vendor/DeckLinkSDK/include/`
is empty, and without them the bridge compiles a stub that reports no devices.
A developer who downloads the SDK from Blackmagic Design can build the real
bridge (see `Vendor/DeckLinkSDK/README.md`); that build compiles the SDK's
dispatch source, which at run time loads `DeckLinkAPI.framework` from the
user's own Desktop Video installation. The framework is never shipped.
Conveying such a build is allowed by the additional permission in
[`LICENSE-DeckLink-exception.md`](LICENSE-DeckLink-exception.md) (GPL-3.0
section 7); Blackmagic Design's own files stay under Blackmagic's terms.

## Not in this repository

- **ClairMeta** (DCP QC) is run as a separate Python process, either from a
  `clairmeta-runtime` an app ships in its bundle (AlphaDCP does, and lists
  CPython and each Python package in its own `THIRD-PARTY.md`), or from a
  virtual environment `ClairMetaInstaller` creates on the user's Mac with
  `pip install clairmeta` from PyPI, at the user's request. AlphaShared itself
  contains no Python and redistributes none.
- **Spell-check dictionaries** are an AlphaSUB feature. AlphaSUB fetches
  Hunspell dictionaries from <https://github.com/wooorm/dictionaries> and, for
  Arabic, <https://sourceforge.net/projects/arramooz/>; each dictionary keeps
  its own licence (MPL, GPL, LGPL, BSD…), listed in AlphaSUB's `THIRD-PARTY.md`.

---
If you cannot access any of the URLs above, write to <issues@alpha-sub.com> and
we will provide the corresponding source on physical media at cost.
