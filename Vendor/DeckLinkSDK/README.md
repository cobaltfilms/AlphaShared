# Blackmagic DeckLink SDK (headers not distributed)

AlphaShared's DeckLink video output (`Sources/DeckLinkBridge`) compiles against
the Blackmagic **Desktop Video SDK** headers. Those headers are Blackmagic
Design's, under the SDK's own licence agreement, and are **not distributed with
this repository**: `include/` holds only `.gitkeep`, and `.gitignore` keeps
anything you copy there out of git.

AlphaShared is GPL-3.0-only with an additional permission (GPL-3.0 section 7)
to combine it with the DeckLink SDK and the DeckLink API framework and convey
the result: see [`LICENSE-DeckLink-exception.md`](../../LICENSE-DeckLink-exception.md).
That permission grants no right in Blackmagic Design's own files.

The DeckLink runtime framework is never vendored either: it comes with the
user's *Desktop Video* install and is loaded at run time (`dlopen`) by the
SDK's dispatch shim, so an app still launches and simply reports "no devices"
on a Mac without Desktop Video.

## Build behaviour without the SDK

`DeckLinkBridge.mm` guards the real implementation with
`#if __has_include(<DeckLinkAPI.h>)`. Without the headers a **stub** is
compiled: `availableDevices` is empty, `isRuntimeAvailable` is `NO`, and every
output call is a safe no-op. Everything else builds, and the rest of the
feature is unit-tested against that stub.

The stub compiles **silently**. An app built without the headers ships without
SDI output and says "no Blackmagic Desktop Video" on a Mac that has it, so a
release build must check that it was given the headers.

## Building with the SDK

1. **Install Desktop Video** (driver and runtime) on the Mac with the DeckLink
   device: <https://www.blackmagicdesign.com/support> → "Desktop Video". This
   installs `/Library/Frameworks/DeckLinkAPI.framework`.

2. **Download the Desktop Video SDK** (free, needs a Blackmagic account):
   <https://www.blackmagicdesign.com/developer/product/capture-and-playback>
   → "Desktop Video SDK". Unzip it.

3. Give the build its `Mac/include/` folder, either way:

   - copy **all** files of `Mac/include/` into `Vendor/DeckLinkSDK/include/`
     (ignored by git), then `swift build`; or
   - leave the SDK where it is and pass an **absolute** path:
     `swift build -Xcc -I/path/to/SDK/Mac/include`. An app that depends on
     AlphaShared passes the same flag to its own `swift build`; it reaches this
     package's targets too.

   The bridge needs at least `DeckLinkAPI.h`, `DeckLinkAPIDispatch.cpp`,
   `DeckLinkAPIVersion.h`, `DeckLinkAPITypes.h`, `DeckLinkAPIModes.h`,
   `DeckLinkAPIConfiguration.h`, `DeckLinkAPIDeckControl.h`, the versioned
   `DeckLinkAPIVideoOutput_v11_4.h`, `DeckLinkAPIConfiguration_v15_3_1.h` and
   `DeckLinkAPIConfiguration_v10_11.h`, and whatever those include.

4. `DeckLinkOutput.availableDevices()` now returns the attached device(s).

## Notes for the real build

- `DeckLinkBridge.mm` `#include`s `DeckLinkAPIDispatch.cpp` directly so SwiftPM
  doesn't need it added as a separate source file. It must be included in
  exactly one translation unit (it is).
- Frames are wrapped **zero-copy** via `IDeckLinkMacOutput::CreateVideoFrameFromCVPixelBufferRef`
  (the macOS interface, QueryInterface'd from the output). It retains the
  CVPixelBuffer, so no per-frame memcpy. Falls back to `CreateVideoFrame`
  (`bmdFormat8BitBGRA`) + row copy if that interface is unavailable. The card
  does RGB→YCbCr for SDI; no CPU colour conversion.
- The bridge avoids `DoesSupportVideoMode` (its signature varies across SDK
  versions) by iterating `GetDisplayModeIterator` and matching
  width/height/fps. Signatures that should be stable:
  `ScheduleAudioSamples(void*, uint32_t, BMDTimeValue, BMDTimeScale, uint32_t*)`,
  `StartScheduledPlayback(BMDTimeValue, BMDTimeScale, double)`,
  `EnableAudioOutput(BMDAudioSampleRate, BMDAudioSampleType, uint32_t, BMDAudioOutputStreamType)`.
- Audio is **48 kHz / 32-bit integer** (`bmdAudioSampleType32bitInteger`,
  `bmdAudioOutputStreamContinuous`), converted from the float PCM tap — DeckLink
  has no float sample type. `EnableAudioOutput` accepts **only 2, 8, 16, 32 or
  64 channels**, so multichannel sources are downmixed to stereo
  (`DownmixMatrix`) or padded to 8 — 6 for 5.1 is refused.
- Scheduled playback ideally refills frames from
  `IDeckLinkVideoOutputCallback::ScheduledFrameCompleted`; v1 instead keeps
  scheduling a rolling window from the controller's display-link tick.
