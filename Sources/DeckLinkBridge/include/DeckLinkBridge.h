#import <Foundation/Foundation.h>
#import <CoreVideo/CoreVideo.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// `NSError.code` in the "ASDeckLink" domain when the card's output could not
/// be enabled because another application holds it.
static const NSInteger ASDeckLinkErrorOutputBusy = 4;

/// Where the source picture lands on the output raster, and which part of the
/// coded buffer is shown. All values in pixels; `src…` in the coded buffer,
/// `dst…` on the output raster.
typedef struct {
    int srcX, srcY, srcWidth, srcHeight;
    int dstX, dstY, dstWidth, dstHeight;
} ASDeckLinkPictureFitResult;

/// The picture's place on the output raster. `displayWidth/Height` is the
/// source's true display size (PAR-corrected; the coded size for square
/// pixels): the coded buffer is stretched to that aspect.
///
/// Fit (`fill` NO): the whole picture, as large as fits, centred — a 1998×1080
/// Flat on a 1920×1080 raster is 1920×1038 with 21 px of black above and below.
/// Fill (`fill` YES): the raster is covered and what overhangs is cropped,
/// centred — that Flat is cut to its middle 1920 columns and shown 1:1.
static inline ASDeckLinkPictureFitResult ASDeckLinkPictureFit(int codedWidth, int codedHeight,
                                                              double displayWidth, double displayHeight,
                                                              int outputWidth, int outputHeight,
                                                              BOOL fill) {
    ASDeckLinkPictureFitResult r = { 0, 0, codedWidth, codedHeight, 0, 0, outputWidth, outputHeight };
    if (codedWidth <= 0 || codedHeight <= 0 || outputWidth <= 0 || outputHeight <= 0) return r;
    const double dw = displayWidth > 0 ? displayWidth : (double)codedWidth;
    const double dh = displayHeight > 0 ? displayHeight : (double)codedHeight;
    const double sx = (double)outputWidth / dw, sy = (double)outputHeight / dh;
    const double scale = fill ? (sx > sy ? sx : sy) : (sx < sy ? sx : sy);
    // The part of the display picture that is seen, centred.
    const double visW = fill && dw * scale > outputWidth ? outputWidth / scale : dw;
    const double visH = fill && dh * scale > outputHeight ? outputHeight / scale : dh;
    int cw = (int)lround(visW * codedWidth / dw), ch = (int)lround(visH * codedHeight / dh);
    if (cw < 1) cw = 1;
    if (cw > codedWidth) cw = codedWidth;
    if (ch < 1) ch = 1;
    if (ch > codedHeight) ch = codedHeight;
    int ow = (int)lround(visW * scale), oh = (int)lround(visH * scale);
    if (ow < 1) ow = 1;
    if (ow > outputWidth) ow = outputWidth;
    if (oh < 1) oh = 1;
    if (oh > outputHeight) oh = outputHeight;
    r.srcX = (codedWidth - cw) / 2;  r.srcY = (codedHeight - ch) / 2;
    r.srcWidth = cw;                 r.srcHeight = ch;
    r.dstX = (outputWidth - ow) / 2; r.dstY = (outputHeight - oh) / 2;
    r.dstWidth = ow;                 r.dstHeight = oh;
    return r;
}

/// Output pixel format the user can choose, independent of the source. Maps to a
/// BMDPixelFormat in the bridge. RGB formats are full 4:4:4; YUV are 4:2:2.
typedef NS_ENUM(NSInteger, ASDeckLinkPixelFormat) {
    ASDeckLinkPixelFormat8BitYUV  = 0,   // '2vuy' 4:2:2 — broadcast default
    ASDeckLinkPixelFormat10BitYUV = 1,   // 'v210' 4:2:2
    ASDeckLinkPixelFormat8BitRGB  = 2,   // 'BGRA' 4:4:4
    ASDeckLinkPixelFormat10BitRGB = 3,   // 'r210' 4:4:4
};

/// Target display colour space the output is transformed into, so a calibrated
/// reference monitor set to the same space shows accurate colour. The bridge
/// colour-manages each source frame into this space before handing it to the card.
/// What the card CONVERTS its output to on the SDI wire.
///
/// Independent of the pixel format above, which is only the frame buffer we
/// hand the card. Blackmagic's own control panel words it exactly this way —
/// "Video is converted to RGB 4:4:4" / "…to Y, Cb, Cr 4:2:2" — and treating it
/// as something derivable from the buffer format is what made a 4:4:4 request
/// look like it was being ignored: a v210 buffer can go out as RGB 4:4:4, and
/// an r210 buffer goes out as 4:2:2 unless this says otherwise.
typedef NS_ENUM(NSInteger, ASDeckLinkSDIColorSpace) {
    ASDeckLinkSDIColorSpaceYCbCr422 = 0,   // Video is converted to Y, Cb, Cr 4:2:2
    ASDeckLinkSDIColorSpaceRGB444   = 1,   // Video is converted to RGB 4:4:4
};

/// How many physical SDI connectors carry one picture. Devices differ: most
/// offer single and dual, some add quad. Query the `supports…` properties.
typedef NS_ENUM(NSInteger, ASDeckLinkSDILink) {
    ASDeckLinkSDILinkSingle = 0,
    ASDeckLinkSDILinkDual   = 1,
    ASDeckLinkSDILinkQuad   = 2,
};

/// 3G-SDI mapping. Level B is the normal one; Level A exists for equipment
/// that wants it. Only meaningful at 3G rates.
typedef NS_ENUM(NSInteger, ASDeckLinkSDI3GFormat) {
    ASDeckLinkSDI3GFormatLevelB = 0,   // "Are output as SMPTE Level B (Normal)"
    ASDeckLinkSDI3GFormatLevelA = 1,   // "Are output as SMPTE Level A"
};

typedef NS_ENUM(NSInteger, ASDeckLinkColorSpace) {
    ASDeckLinkColorSpaceRec709BT1886 = 0,  // Rec.709 primaries, BT.1886 (~γ2.4) — broadcast default
    ASDeckLinkColorSpaceP3D65        = 1,  // Display-P3 primaries, D65 white, γ2.6 — DCI/cinema
};

/// A display mode the device can output (resolution + frame rate + scan type).
@interface ASDeckLinkDisplayMode : NSObject
@property (nonatomic, readonly) int64_t modeID;     // raw BMDDisplayMode value
@property (nonatomic, readonly) NSInteger width;
@property (nonatomic, readonly) NSInteger height;
@property (nonatomic, readonly) double fps;
@property (nonatomic, readonly) BOOL interlaced;
@property (nonatomic, readonly) NSString *name;     // e.g. "1080p23.98"
@end

/// Thin Objective-C facade over the Blackmagic DeckLink C++ SDK, so the rest of
/// AlphaSub can drive SDI/HDMI output from Swift without touching C++/COM.
///
/// The implementation has two paths, selected at compile time:
///   - When the Desktop Video SDK headers are vendored (`<DeckLinkAPI.h>` is on
///     the header search path), the real implementation is compiled.
///   - Otherwise a stub is compiled: `+isRuntimeAvailable` is NO,
///     `+availableDevices` is empty, and every instance method is a safe no-op.
///
/// **Driver compatibility.** The output path binds Blackmagic's *versioned*
/// `IDeckLinkOutput_v11_4` interface (and `IDeckLinkMutableVideoFrame_v14_2_1`,
/// whose pixel access is the legacy `GetBytes` rather than the SDK-15.3+
/// `IDeckLinkVideoBuffer`). Those interface UUIDs are honoured by Desktop Video
/// 11.4 through 16+, so AlphaSub runs on older drivers (e.g. DV12) as well as
/// the latest — without re-vendoring an older SDK.
///
/// At runtime the SDK's dispatch shim `dlopen`s the DeckLink framework from
/// /Library/Frameworks, so even the real build degrades gracefully (no devices)
/// on a Mac without Desktop Video installed.
@interface ASDeckLinkDevice : NSObject

/// Stable identifier for persisting the user's device choice across launches.
@property (nonatomic, readonly) NSString *persistentID;
/// Human-readable name, e.g. "DeckLink Mini Monitor 4K".
@property (nonatomic, readonly) NSString *displayName;

/// All output-capable DeckLink devices. Empty when the SDK/runtime is absent.
+ (NSArray<ASDeckLinkDevice *> *)availableDevices;

/// Which SDI output options this device actually has, so the UI offers only
/// what the hardware can do rather than a fixed list that lies on half of it.
@property (nonatomic, readonly) BOOL supportsDualLinkSDI;
@property (nonatomic, readonly) BOOL supportsQuadLinkSDI;
@property (nonatomic, readonly) BOOL supportsSMPTELevelA;

/// Applies the SDI output settings — the same four controls Blackmagic's
/// Desktop Video Setup exposes under "SDI Output".
///
/// These are DEVICE settings, not per-stream ones: they persist on the card
/// across processes, which is why they are written explicitly every time
/// output is enabled rather than only when they change. Call before
/// `enableOutputWithModeID:`.
///
/// Returns nil when everything applied, or a sentence naming what did not —
/// read back rather than inferred from return codes, because this device
/// returns success for settings it then ignores.
- (nullable NSString *)applySDIColorSpace:(ASDeckLinkSDIColorSpace)colorSpace
                                     link:(ASDeckLinkSDILink)link
                                 threeGig:(ASDeckLinkSDI3GFormat)threeGig;

/// DIAGNOSTIC: drive the device through the CURRENT `IDeckLinkOutput`
/// interface — not the versioned `_v11_4` one the player uses — and push a
/// 10-bit RGB test pattern for `seconds`, with 4:4:4 SDI output enabled.
///
/// Exists to answer one question the app cannot answer about itself: when a
/// 4:4:4 request is accepted, reads back as applied, and still arrives at the
/// monitor as YCbCr 4:2:2, is that this application's pipeline or is it the
/// device? This path shares nothing with the player — different output
/// interface, its own frame, its own pattern — so if the monitor reports RGB
/// here the fault is ours, and if it does not, it is not.
///
/// The pattern is alternating one-pixel red and blue columns. Chroma in 4:2:2
/// is horizontally subsampled, so those columns smear into magenta; at 4:4:4
/// they stay separate. That is a second, independent verdict that does not
/// depend on trusting the monitor's own status readout.
///
/// Returns a human-readable report. Blocks for `seconds`.
+ (NSString *)runRGB444ProbeForDeviceID:(NSString *)deviceID
                                 modeID:(int64_t)modeID
                                seconds:(double)seconds;

/// YES when the DeckLink runtime framework loaded (Desktop Video installed) and
/// the bridge was built against the SDK.
+ (BOOL)isRuntimeAvailable;

/// All output display modes the device supports (resolution + fps + scan).
/// Empty when the SDK/runtime is absent. Safe to call before enabling output.
- (NSArray<ASDeckLinkDisplayMode *> *)availableOutputModes;

/// Enables video + (optional) audio output at the given display mode, pixel
/// format and target colour space, independent of the source. The bridge scales,
/// colour-manages and converts each source frame to match. `modeID` is a raw
/// BMDDisplayMode (from `availableOutputModes`). Pass `audioChannelCount` 0 to
/// disable audio. Returns NO + `error` on failure.
- (BOOL)enableOutputWithModeID:(int64_t)modeID
                   pixelFormat:(ASDeckLinkPixelFormat)pixelFormat
                    colorSpace:(ASDeckLinkColorSpace)colorSpace
             audioChannelCount:(int)audioChannelCount
                         error:(NSError * _Nullable * _Nullable)error;

/// Non-nil when output started but the card could NOT be configured exactly as
/// asked — most usefully, when an RGB pixel format was selected and the device
/// refused to switch its SDI wire format to 4:4:4, so the picture is going out
/// subsampled. Set by `enableOutputWithModeID:`, cleared by the next one.
///
/// A warning rather than a failure: the picture is correct, only its container
/// is not what was asked for, and taking the monitor black over that would be
/// the worse trade. But it must be surfaced — otherwise the operator sets RGB,
/// the menu agrees, and the monitor says 4:2:2 with nothing anywhere to explain
/// the disagreement.
@property (nonatomic, readonly, nullable) NSString *configurationWarning;

/// Tears down video + audio output and the scheduled-playback frame pool.
- (void)disableOutput;

/// Sets the source's true display size (pixel-aspect / clean-aperture corrected),
/// in pixels. When non-zero the bridge fits the picture using this aspect and
/// stretches the coded buffer into it, so an anamorphic master (e.g. 2376×1080
/// shown 16:9) fills the raster instead of being letterboxed at its coded 2.2:1
/// aspect. Pass 0×0 to fall back to the coded buffer dimensions. Safe to update
/// live (the presentation size can arrive after output is enabled).
- (void)setSourceDisplayWidth:(int)width height:(int)height;

/// Fill the raster instead of fitting the whole picture: no black bars, and
/// whatever overhangs the raster is cropped (see `ASDeckLinkPictureFit`).
/// Off by default. Safe to change live; applies from the next composed frame.
- (void)setFillsFrame:(BOOL)fills;

/// Enqueues one composited BGRA (kCVPixelFormatType_32BGRA) frame for genlocked
/// scheduled playback. The bridge owns a small frame pool and the output
/// timeline: it composes (scale + colour-manage + convert + overlay) into a free
/// pooled frame, schedules it on the hardware clock, and — once enough frames
/// are prerolled — starts scheduled playback automatically. Returns NO when no
/// free frame is available (the card is behind; the source frame is dropped) or
/// output is not enabled. The (output-resolution) `overlay`, if any, is
/// composited over the picture.
- (BOOL)enqueueVideoFrameBGRA:(CVPixelBufferRef)pixelBuffer
                      overlay:(nullable CGImageRef)overlay;

/// Number of frames still queued in the hardware (for backpressure / diagnostics).
- (uint32_t)bufferedVideoFrameCount;

/// Stops scheduled playback and flushes queued frames. Output stays enabled.
- (void)stopScheduledPlayback;

/// Displays one BGRA frame immediately (scrub / paused / live monitoring), not on
/// the scheduled timeline. The source is scaled to the output mode with
/// aspect-preserving blanking, colour-managed, and the (output-resolution)
/// `overlay` image, if any, is composited over the picture.
- (BOOL)displayVideoFrameBGRA:(CVPixelBufferRef)pixelBuffer
                      overlay:(nullable CGImageRef)overlay;

/// Schedules interleaved 32-bit float audio on the playback timeline.
/// `frameCount` is the per-channel sample count; the buffer holds
/// `frameCount * channelCount` floats. `streamTime` is the sample position in
/// the 48 kHz output stream (continuous streams append in order).
- (void)scheduleAudioSamples:(const float *)samples
                  frameCount:(uint32_t)frameCount
                  streamTime:(CMTime)streamTime;

/// Count of audio sample-frames still buffered in hardware — lets the caller
/// throttle how far ahead it schedules. 0 in the stub build.
- (uint32_t)bufferedAudioSampleFrameCount;

@end

NS_ASSUME_NONNULL_END
