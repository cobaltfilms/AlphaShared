#import "DeckLinkBridge.h"

// AlphaShared is GPL-3.0-only with an additional permission to combine it with
// the Blackmagic DeckLink SDK and DeckLink API framework: see
// LICENSE-DeckLink-exception.md at the repository root.

// The real implementation is compiled only when the Blackmagic Desktop Video
// SDK headers have been vendored onto the header search path (see
// Vendor/DeckLinkSDK/README.md). Otherwise a safe stub is compiled so the app
// builds and runs on a Mac without the SDK.
#if __has_include(<DeckLinkAPI.h>)
#define ALPHASUB_HAVE_DECKLINK_SDK 1
#else
#define ALPHASUB_HAVE_DECKLINK_SDK 0
#endif

#if ALPHASUB_HAVE_DECKLINK_SDK

#import <DeckLinkAPI.h>
// The versioned backward-compat output interface (and the v14_2_1 frame /
// callback it transitively includes). The umbrella DeckLinkAPI.h does NOT pull
// these in, so we import the specific header that declares both the classes and
// their interface IIDs (IID_IDeckLinkOutput_v11_4 etc.).
#import <DeckLinkAPIVideoOutput_v11_4.h>
// Same reasoning as the output interface: IDeckLinkConfiguration's IID changed
// at Desktop Video 15.3.1, and again before 10.11. Binding only the current one
// would leave every older driver with no configuration object at all — and the
// SDI wire format is set through exactly that object.
#import <DeckLinkAPIConfiguration_v15_3_1.h>
#import <DeckLinkAPIConfiguration_v10_11.h>
// The SDK's dispatch shim provides CreateDeckLinkIteratorInstance() etc. by
// dlopen-ing /Library/Frameworks/DeckLinkAPI.framework at runtime. Compiling it
// here (in this single translation unit) avoids linking the framework, so the
// app still launches when Desktop Video is not installed.
#import <DeckLinkAPIDispatch.cpp>
#import <Accelerate/Accelerate.h>
#include <vector>
#include <mutex>
#include <cmath>

// We bind Blackmagic's *versioned* output interface rather than the current one.
// `IDeckLinkOutput_v11_4` (and the frames it creates,
// `IDeckLinkMutableVideoFrame_v14_2_1`, whose pixel access is the legacy
// `GetBytes` rather than the SDK-15.3+ `IDeckLinkVideoBuffer`) have interface
// UUIDs honoured by Desktop Video 11.4 → 16+. Binding them makes AlphaSub run on
// older drivers — notably Desktop Video 12 — as well as the latest, without
// re-vendoring an older SDK. All output, frames, scheduling and the completion
// callback use this one consistent interface family.
typedef IDeckLinkOutput_v11_4                ASOutput;
typedef IDeckLinkMutableVideoFrame_v14_2_1   ASMutableFrame;
typedef IDeckLinkVideoFrame_v14_2_1          ASFrame;
typedef IDeckLinkVideoOutputCallback_v14_2_1 ASOutputCallback;

static const int kFramePoolSize   = 8;   // total pooled output frames
static const int kPrerollFrames   = 4;   // frames scheduled before playback starts

#pragma mark - Helpers

static NSString *CFStringToNS(CFStringRef s) {
    return s ? (NSString *)CFBridgingRelease(s) : @"";
}

/// Maps the public pixel-format choice to a BMDPixelFormat.
static BMDPixelFormat BMDPixelFormatFor(ASDeckLinkPixelFormat fmt) {
    switch (fmt) {
        case ASDeckLinkPixelFormat8BitYUV:  return bmdFormat8BitYUV;    // '2vuy'
        case ASDeckLinkPixelFormat10BitYUV: return bmdFormat10BitYUV;   // 'v210'
        case ASDeckLinkPixelFormat8BitRGB:  return bmdFormat8BitBGRA;   // 'BGRA'
        case ASDeckLinkPixelFormat10BitRGB: return bmdFormat10BitRGB;   // 'r210'
    }
    return bmdFormat8BitYUV;
}

/// Whether a pixel format carries RGB samples rather than YCbCr.
static bool IsRGBPixelFormat(BMDPixelFormat fmt) {
    return fmt == bmdFormat8BitBGRA || fmt == bmdFormat10BitRGB;
}

/// Reads a device attribute as an integer, or `fallback`.
///
/// SCALARS, not strings, everywhere in the signal-format diagnostics: os_log
/// redacts a dynamic `%@` to `<private>`, which is how the first round of this
/// investigation produced a log that answered none of its own questions.
static int64_t DeviceAttrInt(IDeckLink *device, BMDDeckLinkAttributeID id, int64_t fallback) {
    IDeckLinkProfileAttributes *attrs = nullptr;
    if (device->QueryInterface(IID_IDeckLinkProfileAttributes, (void **)&attrs) != S_OK || !attrs) {
        return fallback;
    }
    int64_t v = fallback;
    if (attrs->GetInt(id, &v) != S_OK) v = fallback;
    attrs->Release();
    return v;
}

static bool DeviceAttrFlag(IDeckLink *device, BMDDeckLinkAttributeID id, bool fallback) {
    IDeckLinkProfileAttributes *attrs = nullptr;
    if (device->QueryInterface(IID_IDeckLinkProfileAttributes, (void **)&attrs) != S_OK || !attrs) {
        return fallback;
    }
    bool v = fallback;
    if (attrs->GetFlag(id, &v) != S_OK) v = fallback;
    attrs->Release();
    return v;
}

/// Runs `body` against whichever IDeckLinkConfiguration interface this driver
/// answers to — the IID changed at Desktop Video 15.3.1 and again before 10.11.
/// Returns false when the device exposes none of them.
template <typename Body>
static bool WithConfiguration(IDeckLink *device, Body body) {
    if (!device) return false;
    IDeckLinkConfiguration *cfg = nullptr;
    if (device->QueryInterface(IID_IDeckLinkConfiguration, (void **)&cfg) == S_OK && cfg) {
        body(cfg); cfg->Release(); return true;
    }
    IDeckLinkConfiguration_v15_3_1 *cfg15 = nullptr;
    if (device->QueryInterface(IID_IDeckLinkConfiguration_v15_3_1, (void **)&cfg15) == S_OK && cfg15) {
        body(cfg15); cfg15->Release(); return true;
    }
    IDeckLinkConfiguration_v10_11 *cfg10 = nullptr;
    if (device->QueryInterface(IID_IDeckLinkConfiguration_v10_11, (void **)&cfg10) == S_OK && cfg10) {
        body(cfg10); cfg10->Release(); return true;
    }
    return false;
}

/// Which output connections are currently ACTIVE (a BMDVideoConnection
/// bitmask), per bmdDeckLinkConfigVideoOutputConnection. Distinguishes "the
/// SDI signal format is wrong" from "the monitor is on HDMI, where this
/// setting was never going to apply".
static int64_t ActiveOutputConnection(IDeckLink *device) {
    int64_t mask = 0;
    WithConfiguration(device, [&](auto *cfg) {
        int64_t v = 0;
        if (cfg->GetInt(bmdDeckLinkConfigVideoOutputConnection, &v) == S_OK) mask = v;
    });
    return mask;
}

/// Puts the SDI output into RGB 4:4:4, and makes the link able to carry it.
///
/// THE PIXEL FORMAT DOES NOT DECIDE THIS. `EnableVideoOutput` takes no pixel
/// format at all — the card learns that from the frames — and what it puts on
/// the wire is a separate, sticky, device-level setting. Left alone it stays at
/// its 4:2:2 default, so r210 frames were faithfully accepted, converted down,
/// and sent out as YCbCr 4:2:2.
///
/// TWO settings, not one, and the second is why the first alone did nothing:
///
///  - `bmdDeckLinkConfig444SDIVideoOutput` asks for 4:4:4.
///  - `bmdDeckLinkConfigSMPTELevelAOutput` must be OFF. At 2K/HD rates an RGB
///    4:4:4 10-bit signal does not fit in HD-SDI and has to go out over 3G. Of
///    the two 3G mappings, Level A carries 4:2:2 YCbCr only; RGB 4:4:4 rides as
///    Level B-DL (a dual-link stream muxed into one 3G link). A card left in
///    Level A therefore accepts the 4:4:4 request — SetFlag returns S_OK, and
///    GetFlag reads it back as ON — and still sends 4:2:2, because the signal
///    it was told to produce cannot carry anything else.
///
/// Both are read back rather than inferred from their HRESULTs, which lie.
/// `outLevelAWasOn` reports what Level A held BEFORE we touched it, so
/// `disableOutput` can put the operator's own preference back.
/// Clears a freshly created output frame.
///
/// The packers write `_outputWidth` pixels per row and nothing more, but two
/// formats have a row stride LONGER than that: v210 rounds each line up to a
/// 128-byte boundary and r210 to a 256-byte one. At 1920 and 2048 the padding
/// happens to be zero bytes, which is why this never mattered; at DCI Flat's
/// 1998 the r210 stride is 8192 against 7992 bytes of picture, and the 200-byte
/// tail of every line would be whatever the driver's allocator last left there.
///
/// Zeroed once at creation rather than per frame: the tail is never written, so
/// it stays black for the life of the pool, and a per-frame memset of a 8 MB
/// buffer at 24 fps is not free.
static void ZeroFrameBytes(ASMutableFrame *frame, int32_t rowBytes, int height) {
    void *bytes = nullptr;
    if (frame->GetBytes(&bytes) == S_OK && bytes) {
        memset(bytes, 0, (size_t)rowBytes * (size_t)height);
    }
}

/// Row-byte stride for a given output pixel format and width, per the Desktop
/// Video SDK's own framesize formulas.
///
/// The two packed formats have ALIGNMENT rules, not just bytes-per-pixel:
/// v210 rounds the width up to 48 pixels × 128 bytes, and r210 rounds it up to
/// 64 pixels × 256 bytes. r210 used to be computed as `width * 4`, which is the
/// same number at 1920 and 2048 and wrong everywhere else — DCI Flat is 1998
/// wide, where the rule gives 8192 and `width * 4` gives 7992. A 200-byte
/// short stride per line is a sheared picture or a rejected frame, and it
/// would only ever have shown up on flat DCP content.
static int32_t RowBytesFor(BMDPixelFormat fmt, int width) {
    switch (fmt) {
        case bmdFormat8BitYUV:  return width * 2;                       // '2vuy'
        case bmdFormat10BitYUV: return ((width + 47) / 48) * 128;       // 'v210'
        case bmdFormat10BitRGB: return ((width + 63) / 64) * 256;       // 'r210'
        case bmdFormat8BitBGRA:
        default:                return width * 4;
    }
}

/// Reads a stable persistent id for the device, falling back to its name.
static NSString *PersistentIDForDevice(IDeckLink *device, NSString *fallback) {
    IDeckLinkProfileAttributes *attrs = nullptr;
    if (device->QueryInterface(IID_IDeckLinkProfileAttributes, (void **)&attrs) == S_OK && attrs) {
        int64_t pid = 0;
        HRESULT hr = attrs->GetInt(BMDDeckLinkPersistentID, &pid);
        attrs->Release();
        if (hr == S_OK) {
            return [NSString stringWithFormat:@"%llx", (unsigned long long)pid];
        }
    }
    return fallback;
}

#pragma mark - Colour management

/// Builds a calibrated-RGB target colour space (D65 white, pure-power gamma,
/// primaries → XYZ matrix). Rec.709/BT.1886 uses γ2.4 + Rec.709 primaries;
/// P3-D65 uses γ2.6 + Display-P3 primaries. A reference monitor set to the same
/// space + gamma then shows accurate colour.
static CGColorSpaceRef MakeTargetColorSpace(ASDeckLinkColorSpace space) {
    // Chromaticities (xy) for the primaries and the D65 white point.
    double rx, ry, gx, gy, bx, by, gamma;
    if (space == ASDeckLinkColorSpaceP3D65) {
        rx = 0.680; ry = 0.320; gx = 0.265; gy = 0.690; bx = 0.150; by = 0.060; gamma = 2.6;
    } else { // Rec.709 / BT.1886
        rx = 0.640; ry = 0.330; gx = 0.300; gy = 0.600; bx = 0.150; by = 0.060; gamma = 2.4;
    }
    const double wx = 0.3127, wy = 0.3290; // D65

    // XYZ of the white point (Y normalised to 1).
    const double Xw = wx / wy, Yw = 1.0, Zw = (1.0 - wx - wy) / wy;

    // Per-primary XYZ (Y = 1 columns), then solve for the per-channel scale S so
    // the primaries sum to the white point: M = P · diag(S), P·S = white.
    const double Xr = rx / ry, Yr = 1.0, Zr = (1.0 - rx - ry) / ry;
    const double Xg = gx / gy, Yg = 1.0, Zg = (1.0 - gx - gy) / gy;
    const double Xb = bx / by, Yb = 1.0, Zb = (1.0 - bx - by) / by;

    // Invert P = [[Xr Xg Xb],[Yr Yg Yb],[Zr Zg Zb]] to solve S = P^-1 · white.
    const double det = Xr * (Yg * Zb - Zg * Yb) - Xg * (Yr * Zb - Zr * Yb) + Xb * (Yr * Zg - Zr * Yg);
    if (fabs(det) < 1e-12) return CGColorSpaceCreateWithName(kCGColorSpaceITUR_709);
    const double i00 =  (Yg * Zb - Zg * Yb) / det;
    const double i01 = -(Xg * Zb - Zg * Xb) / det;
    const double i02 =  (Xg * Yb - Yg * Xb) / det;
    const double i10 = -(Yr * Zb - Zr * Yb) / det;
    const double i11 =  (Xr * Zb - Zr * Xb) / det;
    const double i12 = -(Xr * Yb - Yr * Xb) / det;
    const double i20 =  (Yr * Zg - Zr * Yg) / det;
    const double i21 = -(Xr * Zg - Zr * Xg) / det;
    const double i22 =  (Xr * Yg - Yr * Xg) / det;
    const double Sr = i00 * Xw + i01 * Yw + i02 * Zw;
    const double Sg = i10 * Xw + i11 * Yw + i12 * Zw;
    const double Sb = i20 * Xw + i21 * Yw + i22 * Zw;

    // RGB → XYZ matrix in the order CGColorSpaceCreateCalibratedRGB expects:
    // **column-major**, i.e. each RGB primary's (X,Y,Z) tristimulus contiguous —
    // { Xr,Yr,Zr,  Xg,Yg,Zg,  Xb,Yb,Zb }. Writing it row-major (transposed) builds
    // a wrong target space and tints the whole picture (green/gamma-off cast).
    const CGFloat matrix[9] = {
        (CGFloat)(Xr * Sr), (CGFloat)(Yr * Sr), (CGFloat)(Zr * Sr),
        (CGFloat)(Xg * Sg), (CGFloat)(Yg * Sg), (CGFloat)(Zg * Sg),
        (CGFloat)(Xb * Sb), (CGFloat)(Yb * Sb), (CGFloat)(Zb * Sb),
    };
    const CGFloat whitePoint[3] = { (CGFloat)Xw, (CGFloat)Yw, (CGFloat)Zw };
    const CGFloat blackPoint[3] = { 0, 0, 0 };
    const CGFloat gammav[3]     = { (CGFloat)gamma, (CGFloat)gamma, (CGFloat)gamma };
    CGColorSpaceRef cs = CGColorSpaceCreateCalibratedRGB(whitePoint, blackPoint, gammav, matrix);
    return cs ?: CGColorSpaceCreateWithName(kCGColorSpaceITUR_709);
}

#pragma mark - ASDeckLinkDisplayMode (real)

@implementation ASDeckLinkDisplayMode
- (instancetype)initWithModeID:(int64_t)modeID width:(NSInteger)width height:(NSInteger)height
                           fps:(double)fps interlaced:(BOOL)interlaced name:(NSString *)name {
    if ((self = [super init])) {
        _modeID = modeID; _width = width; _height = height;
        _fps = fps; _interlaced = interlaced; _name = [name copy] ?: @"";
    }
    return self;
}
@end

#pragma mark - ASDeckLinkDevice (real)

// Private hooks the C++ completion callback forwards into.
@interface ASDeckLinkDevice ()
- (void)recycleCompletedFrame:(ASMutableFrame *)frame result:(BMDOutputFrameCompletionResult)result;
- (void)scheduledPlaybackStopped;
@end

// Bridges IDeckLinkVideoOutputCallback_v14_2_1 → the owning ObjC device. The
// device outlives the callback (it stops playback and releases this before
// dealloc), so the unretained back-pointer is safe.
namespace {
class ASOutputCallbackImpl : public ASOutputCallback {
public:
    explicit ASOutputCallbackImpl(ASDeckLinkDevice *owner) : _owner(owner), _ref(1) {}

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **ppv) override {
        if (!ppv) return E_POINTER;
        CFUUIDBytes unk = CFUUIDGetUUIDBytes(IUnknownUUID);
        if (memcmp(&iid, &unk, sizeof(iid)) == 0 ||
            memcmp(&iid, &IID_IDeckLinkVideoOutputCallback_v14_2_1, sizeof(iid)) == 0) {
            AddRef();
            *ppv = static_cast<ASOutputCallback *>(this);
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef(void) override { return ++_ref; }
    ULONG STDMETHODCALLTYPE Release(void) override {
        ULONG r = --_ref;
        if (r == 0) delete this;
        return r;
    }

    HRESULT STDMETHODCALLTYPE ScheduledFrameCompleted(ASFrame *completedFrame,
                                                      BMDOutputFrameCompletionResult result) override {
        [_owner recycleCompletedFrame:static_cast<ASMutableFrame *>(completedFrame) result:result];
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE ScheduledPlaybackHasStopped(void) override {
        [_owner scheduledPlaybackStopped];
        return S_OK;
    }
private:
    ASDeckLinkDevice *_owner;   // unretained; owner outlives the callback
    std::atomic<ULONG> _ref;
};
} // namespace

@implementation ASDeckLinkDevice {
    IDeckLink *_device;
    ASOutput *_output;
    ASOutputCallbackImpl *_callback;

    // Output configuration.
    int _outputWidth;
    int _outputHeight;
    BMDPixelFormat _outputPixelFormat;
    /// Set by `enableOutputWithModeID:` when the card could not be configured
    /// exactly as asked but output still started. Nil when everything applied.
    NSString *_configurationWarning;
    ASDeckLinkColorSpace _colorSpace;
    int _audioChannels;
    BOOL _videoEnabled;
    BOOL _audioEnabled;

    // Scheduled-playback timeline.
    BMDTimeValue _frameDuration;   // output frame duration in _timeScale units
    BMDTimeScale _timeScale;
    BMDTimeValue _scheduledTime;   // next frame's display time
    int _prerollCount;
    BOOL _playbackStarted;
    uint64_t _lateCount, _droppedCount;

    // Frame pool (output pixel format), guarded by _poolMutex.
    std::vector<ASMutableFrame *> _allFrames;
    std::vector<ASMutableFrame *> _freeFrames;
    ASMutableFrame *_scrubFrame;   // dedicated frame for the paused/scrub path
    std::mutex _poolMutex;

    // Compose scratch (single-threaded: caller serialises compose on one queue).
    uint8_t *_composeBGRA;         // output-res BGRA, stride _outputWidth*4
    size_t   _composeBGRASize;
    // Cached overlay draw context + colour space. Recreated only when
    // `_composeBGRA` is (re)allocated, so the per-frame overlay composite no
    // longer creates+destroys a CGColorSpace/CGContext every frame.
    CGContextRef _overlayCtx;
    CGColorSpaceRef _overlayCS;
    uint8_t *_v210Row;             // cached '2vuy' row buffer for v210 packing
    size_t   _v210RowSize;
    uint8_t *_ccSource;            // colour-managed source-res BGRA
    size_t   _ccSourceSize;
    int _ccW, _ccH;
    void *_scaleTemp;
    size_t _scaleTempSize;
    int _tmpSrcW, _tmpSrcH, _tmpDstW, _tmpDstH;

    // Colour management.
    CGColorSpaceRef _dstCS;
    vImageConverterRef _ccConverter;
    void *_ccTemp;                 // preallocated AnyToAny scratch (no per-frame malloc)
    size_t _ccTempSize;
    int _ccTempW, _ccTempH;
    // Fast path: when source & target share primaries (Rec.709 → Rec.709/BT.1886),
    // the transform is a pure per-channel gamma, captured exactly as a 256-entry
    // LUT and applied per frame with vImageTableLookUp (≈10× cheaper than the
    // general ICC AnyToAny path — keeps compose inside the frame budget).
    Pixel_8 _colorLUT[256];
    Pixel_8 _identityLUT[256];
    BOOL _useColorLUT;

    // YUV conversion info (Rec.709 matrix), built lazily.
    vImage_ARGBToYpCbCr _argbToYpCbCr;
    BOOL _haveYpCbCr;

    // Source display size (PAR/aperture-corrected). When non-zero the picture is
    // fit using this aspect and the coded buffer stretched into it — so an
    // anamorphic master (e.g. 2376×1080 shown 16:9) fills the raster instead of
    // being letterboxed as a 2.2:1 picture. 0 = use the coded buffer dimensions.
    int _srcDisplayW, _srcDisplayH;
    // Fill the raster (crop what overhangs) instead of fitting the whole picture.
    BOOL _fillsFrame;

    // Cached interleaved int32 buffer for the float→int32 audio conversion.
    // Avoids a per-chunk heap allocation (the vector was reallocated every call).
    std::vector<int32_t> _audioIntBuf;
}

@synthesize persistentID = _persistentID;
@synthesize displayName = _displayName;

- (instancetype)initWithDevice:(IDeckLink *)device {
    if ((self = [super init])) {
        _device = device;
        _device->AddRef();
        CFStringRef name = nullptr;
        _device->GetDisplayName(&name);
        _displayName = CFStringToNS(name);
        if (_displayName.length == 0) _displayName = @"DeckLink";
        _persistentID = PersistentIDForDevice(_device, _displayName);
    }
    return self;
}

- (void)dealloc {
    [self disableOutput];
    if (_device) { _device->Release(); _device = nullptr; }
}

+ (NSString *)runRGB444ProbeForDeviceID:(NSString *)deviceID
                                 modeID:(int64_t)modeID
                                seconds:(double)seconds {
    NSMutableString *r = [NSMutableString string];
    IDeckLinkIterator *it = CreateDeckLinkIteratorInstance();
    if (!it) return @"DeckLink runtime not available.";
    IDeckLink *device = nullptr, *found = nullptr;
    while (it->Next(&device) == S_OK) {
        CFStringRef dn = nullptr; device->GetDisplayName(&dn);
        NSString *pid = PersistentIDForDevice(device, CFStringToNS(dn));
        if (!found && (deviceID.length == 0 || [pid isEqualToString:deviceID])) {
            found = device;            // keep this one
        } else {
            device->Release();
        }
        device = nullptr;
    }
    it->Release();
    if (!found) return @"No matching DeckLink device.";

    // THE POINT OF THE PROBE: the current interface, not IDeckLinkOutput_v11_4.
    IDeckLinkOutput *out = nullptr;
    if (found->QueryInterface(IID_IDeckLinkOutput, (void **)&out) != S_OK || !out) {
        found->Release();
        return @"This driver does not expose the current IDeckLinkOutput interface.";
    }
    [r appendString:@"bound CURRENT IDeckLinkOutput (not _v11_4)\n"];

    bool got444 = false;
    WithConfiguration(found, [&](auto *cfg) {
        cfg->SetFlag(bmdDeckLinkConfig444SDIVideoOutput, true);
        cfg->GetFlag(bmdDeckLinkConfig444SDIVideoOutput, &got444);
    });
    [r appendFormat:@"444 flag readback: %d\n", (int)got444];

    IDeckLinkDisplayMode *dm = nullptr;
    if (out->GetDisplayMode((BMDDisplayMode)modeID, &dm) != S_OK || !dm) {
        out->Release(); found->Release();
        return @"Unknown display mode.";
    }
    const int w = (int)dm->GetWidth(), h = (int)dm->GetHeight();
    BMDTimeValue dur = 0; BMDTimeScale ts = 0;
    dm->GetFrameRate(&dur, &ts);
    dm->Release();

    // The card's OWN answer for the stride, beside the one we compute.
    int32_t rbSDK = 0;
    out->RowBytesForPixelFormat(bmdFormat10BitRGB, w, &rbSDK);
    const int32_t rbOurs = RowBytesFor(bmdFormat10BitRGB, w);
    [r appendFormat:@"%dx%d @ %.3f  rowBytes: SDK=%d ours=%d %@\n", w, h,
        dur ? (double)ts / (double)dur : 0, rbSDK, rbOurs,
        (rbSDK == rbOurs) ? @"(match)" : @"(MISMATCH)"];
    const int32_t rb = rbSDK > 0 ? rbSDK : rbOurs;

    if (out->EnableVideoOutput((BMDDisplayMode)modeID, bmdVideoOutputFlagDefault) != S_OK) {
        out->Release(); found->Release();
        return [r stringByAppendingString:@"EnableVideoOutput FAILED\n"];
    }

    IDeckLinkMutableVideoFrame *frame = nullptr;
    if (out->CreateVideoFrame(w, h, rb, bmdFormat10BitRGB, bmdFrameFlagDefault, &frame) != S_OK || !frame) {
        out->DisableVideoOutput(); out->Release(); found->Release();
        return [r stringByAppendingString:@"CreateVideoFrame FAILED\n"];
    }

    // Modern pixel access: IDeckLinkVideoBuffer, not the legacy GetBytes.
    IDeckLinkVideoBuffer *buf = nullptr;
    void *bytes = nullptr;
    if (frame->QueryInterface(IID_IDeckLinkVideoBuffer, (void **)&buf) == S_OK && buf) {
        buf->StartAccess(bmdBufferAccessWrite);
        buf->GetBytes(&bytes);
        [r appendString:@"pixel access: IDeckLinkVideoBuffer\n"];
    } else {
        // SDK 15.3+ removed GetBytes from IDeckLinkMutableVideoFrame entirely,
        // so on the current interface there is no fallback to take.
        [r appendString:@"pixel access: IDeckLinkVideoBuffer UNAVAILABLE\n"];
    }
    if (!bytes) {
        if (buf) { buf->EndAccess(bmdBufferAccessWrite); buf->Release(); }
        frame->Release(); out->DisableVideoOutput(); out->Release(); found->Release();
        return [r stringByAppendingString:@"no frame bytes\n"];
    }

    // Alternating 1-pixel red / blue columns, full-scale 10-bit.
    for (int y = 0; y < h; y++) {
        uint32_t *row = (uint32_t *)((uint8_t *)bytes + (size_t)y * (size_t)rb);
        for (int x = 0; x < w; x++) {
            const uint32_t R = (x & 1) ? 0 : 1023;
            const uint32_t B = (x & 1) ? 1023 : 0;
            row[x] = OSSwapHostToBigInt32((R << 20) | (0u << 10) | B);
        }
    }
    if (buf) { buf->EndAccess(bmdBufferAccessWrite); buf->Release(); }

    const double frameSecs = (dur && ts) ? (double)dur / (double)ts : 1.0 / 24.0;
    const int count = (int)(seconds / frameSecs);
    int shown = 0;
    for (int i = 0; i < count; i++) {
        if (out->DisplayVideoFrameSync(frame) == S_OK) shown++;
        usleep((useconds_t)(frameSecs * 1e6));
    }
    [r appendFormat:@"displayed %d/%d frames\n", shown, count];

    frame->Release();
    out->DisableVideoOutput();
    out->Release();
    found->Release();
    [r appendString:@"\nLook at the monitor NOW:\n"
                     "  crisp red/blue 1-pixel stripes  -> RGB 4:4:4 is reaching the wire\n"
                     "  solid or smeared magenta        -> the link is 4:2:2\n"];
    return r;
}

+ (BOOL)isRuntimeAvailable {
    IDeckLinkIterator *it = CreateDeckLinkIteratorInstance();
    if (!it) return NO;
    it->Release();
    return YES;
}

+ (NSArray<ASDeckLinkDevice *> *)availableDevices {
    NSMutableArray<ASDeckLinkDevice *> *result = [NSMutableArray array];
    IDeckLinkIterator *it = CreateDeckLinkIteratorInstance();
    if (!it) {
        NSLog(@"[ASDeckLink] CreateDeckLinkIteratorInstance returned null — DeckLinkAPI.framework not loaded (Desktop Video missing, or hardened-runtime library validation blocked it)");
        return result;
    }
    IDeckLink *device = nullptr;
    int total = 0;
    while (it->Next(&device) == S_OK) {
        CFStringRef dn = nullptr; device->GetDisplayName(&dn);
        CFStringRef mn = nullptr; device->GetModelName(&mn);
        // A device exposes output only in profiles where its sub-device is an
        // output. We probe the versioned v11_4 output interface specifically so
        // a device that can't bind it (older driver still wins on enumeration,
        // but enable would fail) is visible and diagnosable.
        ASOutput *out = nullptr;
        BOOL hasOutput = (device->QueryInterface(IID_IDeckLinkOutput_v11_4, (void **)&out) == S_OK && out);
        if (out) out->Release();
        NSLog(@"[ASDeckLink] device %d: display='%@' model='%@' output(v11_4)=%@",
              total, CFStringToNS(dn), CFStringToNS(mn), hasOutput ? @"YES" : @"NO");
        if (hasOutput) {
            [result addObject:[[ASDeckLinkDevice alloc] initWithDevice:device]];
        }
        device->Release();
        device = nullptr;
        total++;
    }
    it->Release();
    NSLog(@"[ASDeckLink] availableDevices: %lu output-capable of %d total device(s)",
          (unsigned long)result.count, total);
    return result;
}

- (NSArray<ASDeckLinkDisplayMode *> *)availableOutputModes {
    NSMutableArray<ASDeckLinkDisplayMode *> *result = [NSMutableArray array];
    ASOutput *out = _output;
    BOOL temporary = NO;
    if (!out) {
        if (_device->QueryInterface(IID_IDeckLinkOutput_v11_4, (void **)&out) != S_OK || !out) return result;
        temporary = YES;
    }
    IDeckLinkDisplayModeIterator *modeIt = nullptr;
    if (out->GetDisplayModeIterator(&modeIt) == S_OK && modeIt) {
        IDeckLinkDisplayMode *dm = nullptr;
        while (modeIt->Next(&dm) == S_OK) {
            BMDTimeValue dur = 0; BMDTimeScale ts = 0;
            dm->GetFrameRate(&dur, &ts);
            double fps = dur != 0 ? (double)ts / (double)dur : 0;
            BMDFieldDominance fd = dm->GetFieldDominance();
            BOOL interlaced = (fd == bmdLowerFieldFirst || fd == bmdUpperFieldFirst);
            CFStringRef cfName = nullptr;
            dm->GetName(&cfName);
            ASDeckLinkDisplayMode *m =
                [[ASDeckLinkDisplayMode alloc] initWithModeID:(int64_t)dm->GetDisplayMode()
                                                        width:dm->GetWidth()
                                                       height:dm->GetHeight()
                                                          fps:fps
                                                   interlaced:interlaced
                                                         name:CFStringToNS(cfName)];
            [result addObject:m];
            dm->Release();
        }
        modeIt->Release();
    }
    if (temporary) out->Release();
    return result;
}

- (BOOL)enableOutputWithModeID:(int64_t)modeID
                   pixelFormat:(ASDeckLinkPixelFormat)pixelFormat
                    colorSpace:(ASDeckLinkColorSpace)colorSpace
             audioChannelCount:(int)audioChannelCount
                         error:(NSError * _Nullable * _Nullable)error {
    [self disableOutput];
    if (_device->QueryInterface(IID_IDeckLinkOutput_v11_4, (void **)&_output) != S_OK || !_output) {
        NSLog(@"[ASDeckLink] device does not expose IDeckLinkOutput_v11_4 (Desktop Video < 11.4?)");
        if (error) *error = [NSError errorWithDomain:@"ASDeckLink" code:1
                                            userInfo:@{NSLocalizedDescriptionKey: @"Device output interface unavailable (Desktop Video 11.4 or newer required)"}];
        return NO;
    }
    NSLog(@"[ASDeckLink] bound IDeckLinkOutput_v11_4 (compatible with Desktop Video 11.4 → 16+)");

    BMDDisplayMode chosen = (BMDDisplayMode)modeID;
    IDeckLinkDisplayMode *dm = nullptr;
    if (_output->GetDisplayMode(chosen, &dm) != S_OK || !dm) {
        NSLog(@"[ASDeckLink] Unknown display mode 0x%x", (unsigned)chosen);
        _output->Release(); _output = nullptr;
        if (error) *error = [NSError errorWithDomain:@"ASDeckLink" code:2
                                            userInfo:@{NSLocalizedDescriptionKey: @"Selected output mode is not supported by this device"}];
        return NO;
    }
    _outputWidth = (int)dm->GetWidth();
    _outputHeight = (int)dm->GetHeight();
    BMDTimeValue dur = 0; BMDTimeScale ts = 0;
    dm->GetFrameRate(&dur, &ts);
    _frameDuration = dur > 0 ? dur : 1000;
    _timeScale = ts > 0 ? ts : 25000;
    dm->Release();

    _outputPixelFormat = BMDPixelFormatFor(pixelFormat);
    _colorSpace = colorSpace;

    bool supported = false;
    BMDDisplayMode actualMode = bmdModeUnknown;
    _output->DoesSupportVideoMode(bmdVideoConnectionUnspecified, chosen, _outputPixelFormat,
                                  bmdSupportedVideoModeDefault, &actualMode, &supported);
    NSLog(@"[ASDeckLink] mode 0x%x %dx%d @ %.3f, pixelFormat 0x%x colorSpace %ld supported=%d",
          (unsigned)chosen, _outputWidth, _outputHeight,
          _frameDuration ? (double)_timeScale / (double)_frameDuration : 0,
          (unsigned)_outputPixelFormat, (long)_colorSpace, supported);

    // The SDI wire format, which the pixel format alone does not set. Written
    // on EVERY enable, in both directions: the flag lives on the device and
    // survives the process, so a YUV selection after an RGB one has to clear
    // what the RGB one turned on.
    // The SDI signal format is NOT decided here any more. It is four explicit
    // device settings the operator chooses — colour space, link, 3G level —
    // applied by `applySDIColorSpace:link:threeGig:` before this is called.
    // Deriving 4:4:4 from "the pixel format looks like RGB" was wrong twice
    // over: a YCbCr buffer can be converted to RGB 4:4:4 on the wire, and an
    // RGB buffer goes out 4:2:2 unless the card is told otherwise.
    _configurationWarning = nil;
    if (!supported) {
        _configurationWarning = @"This device reports that it doesn't support this resolution and pixel format together. The picture may not appear as configured.";
    }

    HRESULT enHR = _output->EnableVideoOutput(chosen, bmdVideoOutputFlagDefault);
    if (enHR != S_OK) {
        NSLog(@"[ASDeckLink] EnableVideoOutput failed hr=0x%x", (unsigned)enHR);
        _output->Release(); _output = nullptr;
        // E_ACCESSDENIED is the SDK's answer when another process holds this
        // output (DaVinci Resolve, Media Express, a second copy of the app).
        // It gets its own code so the app can say so: "EnableVideoOutput
        // failed" told an operator nothing about the program they had to quit.
        BOOL busy = (enHR == E_ACCESSDENIED);
        if (error) *error = [NSError errorWithDomain:@"ASDeckLink" code:(busy ? ASDeckLinkErrorOutputBusy : 3)
                                            userInfo:@{NSLocalizedDescriptionKey: busy
                                                ? @"The DeckLink output is in use by another application."
                                                : [NSString stringWithFormat:@"EnableVideoOutput failed (0x%x)", (unsigned)enHR]}];
        return NO;
    }
    _videoEnabled = YES;

    // Build the target colour space once.
    _dstCS = MakeTargetColorSpace(_colorSpace);

    // Register the completion callback and build the frame pool.
    _callback = new ASOutputCallbackImpl(self);
    _output->SetScheduledFrameCompletionCallback(_callback);
    [self buildFramePool];

    _scheduledTime = 0;
    _prerollCount = 0;
    _playbackStarted = NO;
    _lateCount = _droppedCount = 0;

    if (audioChannelCount > 0) {
        if (_output->EnableAudioOutput(bmdAudioSampleRate48kHz,
                                       bmdAudioSampleType32bitInteger,
                                       (uint32_t)audioChannelCount,
                                       bmdAudioOutputStreamContinuous) == S_OK) {
            _audioEnabled = YES;
            _audioChannels = audioChannelCount;
        }
    }
    return YES;
}

- (void)buildFramePool {
    std::lock_guard<std::mutex> lock(_poolMutex);
    const int32_t rb = RowBytesFor(_outputPixelFormat, _outputWidth);
    HRESULT lastHR = S_OK;
    for (int i = 0; i < kFramePoolSize; i++) {
        ASMutableFrame *f = nullptr;
        lastHR = _output->CreateVideoFrame(_outputWidth, _outputHeight, rb,
                                           _outputPixelFormat, bmdFrameFlagDefault, &f);
        if (lastHR == S_OK && f) {
            ZeroFrameBytes(f, rb, _outputHeight);
            _allFrames.push_back(f);
            _freeFrames.push_back(f);
        }
    }
    // A separate frame for the paused/scrub (DisplayVideoFrameSync) path.
    _output->CreateVideoFrame(_outputWidth, _outputHeight, rb,
                              _outputPixelFormat, bmdFrameFlagDefault, &_scrubFrame);
    if (_scrubFrame) ZeroFrameBytes(_scrubFrame, rb, _outputHeight);
    // An empty pool is why "this pixel format doesn't work" had no symptom to
    // look at: `enqueueVideoFrameBGRA` returns NO on an empty pool, so nothing
    // composes, nothing schedules, playback never starts and not one line is
    // logged. Say it here, where the reason is still in hand.
    NSLog(@"[ASDeckLink] frame pool: %zu/%d frames, %dx%d rowBytes=%d fmt=0x%x lastHR=0x%x",
          _allFrames.size(), kFramePoolSize, _outputWidth, _outputHeight,
          rb, (unsigned)_outputPixelFormat, (unsigned)lastHR);
}

#pragma mark - SDI output settings

- (BOOL)supportsDualLinkSDI {
    return DeviceAttrFlag(_device, BMDDeckLinkSupportsDualLinkSDI, false);
}
- (BOOL)supportsQuadLinkSDI {
    return DeviceAttrFlag(_device, BMDDeckLinkSupportsQuadLinkSDI, false);
}
- (BOOL)supportsSMPTELevelA {
    return DeviceAttrFlag(_device, BMDDeckLinkSupportsSMPTELevelAOutput, false);
}

- (nullable NSString *)applySDIColorSpace:(ASDeckLinkSDIColorSpace)colorSpace
                                     link:(ASDeckLinkSDILink)link
                                 threeGig:(ASDeckLinkSDI3GFormat)threeGig {
    if (!_device) return @"No DeckLink device is open.";

    const bool wantRGB   = (colorSpace == ASDeckLinkSDIColorSpaceRGB444);
    const bool wantLevelA = (threeGig == ASDeckLinkSDI3GFormatLevelA);
    int64_t wantLink = bmdLinkConfigurationSingleLink;
    if (link == ASDeckLinkSDILinkDual) wantLink = bmdLinkConfigurationDualLink;
    if (link == ASDeckLinkSDILinkQuad) wantLink = bmdLinkConfigurationQuadLink;

    bool got444 = !wantRGB, gotLevelA = !wantLevelA;
    int64_t gotLink = -1;
    bool wrotePrefs = false;

    const bool haveConfig = WithConfiguration(_device, [&](auto *cfg) {
        // Link FIRST. 4:4:4 is only carryable by some topologies, and a card
        // asked for 4:4:4 while still on a link that cannot hold it is the
        // shape of this whole bug: the flag is accepted and the wire does not
        // change.
        cfg->SetInt(bmdDeckLinkConfigSDIOutputLinkConfiguration, wantLink);
        cfg->GetInt(bmdDeckLinkConfigSDIOutputLinkConfiguration, &gotLink);

        cfg->SetFlag(bmdDeckLinkConfigSMPTELevelAOutput, wantLevelA);
        cfg->GetFlag(bmdDeckLinkConfigSMPTELevelAOutput, &gotLevelA);

        cfg->SetFlag(bmdDeckLinkConfig444SDIVideoOutput, wantRGB);
        cfg->GetFlag(bmdDeckLinkConfig444SDIVideoOutput, &got444);

        // Commit. Desktop Video Setup's own changes stick across processes, and
        // this is the call that does that — without it the driver can treat a
        // write as advisory. Cheap, and it removes the last difference between
        // what we do and what the vendor's control panel does.
        wrotePrefs = (cfg->WriteConfigurationToPreferences() == S_OK);
    });
    if (!haveConfig) return @"This device exposes no configuration interface.";

    NSLog(@"[ASDeckLink] SDI out: 444 want=%d got=%d | levelA want=%d got=%d | "
           "link want=0x%llx got=0x%llx | prefsWritten=%d",
          (int)wantRGB, (int)got444, (int)wantLevelA, (int)gotLevelA,
          (unsigned long long)wantLink, (unsigned long long)gotLink, (int)wrotePrefs);

    NSMutableArray<NSString *> *failed = [NSMutableArray array];
    if (got444 != wantRGB) {
        [failed addObject:wantRGB ? @"RGB 4:4:4" : @"YCbCr 4:2:2"];
    }
    if (gotLink != wantLink) [failed addObject:@"the SDI link configuration"];
    if (gotLevelA != wantLevelA) [failed addObject:@"the 3G-SDI level"];
    if (failed.count == 0) return nil;
    return [NSString stringWithFormat:
            @"This device didn't accept %@. It reported success and kept its previous setting — "
             "check the SDI Output section of Blackmagic Desktop Video Setup.",
            [failed componentsJoinedByString:@" or "]];
}

- (void)disableOutput {
    if (_output && _videoEnabled) {
        _output->StopScheduledPlayback(0, nullptr, 0);
        _output->SetScheduledFrameCompletionCallback(nullptr);
    }
    {
        std::lock_guard<std::mutex> lock(_poolMutex);
        for (ASMutableFrame *f : _allFrames) f->Release();
        _allFrames.clear();
        _freeFrames.clear();
        if (_scrubFrame) { _scrubFrame->Release(); _scrubFrame = nullptr; }
    }
    if (_callback) { _callback->Release(); _callback = nullptr; }

    if (_composeBGRA) { free(_composeBGRA); _composeBGRA = nullptr; _composeBGRASize = 0; }
    if (_overlayCtx) { CGContextRelease(_overlayCtx); _overlayCtx = nullptr; }
    if (_overlayCS) { CGColorSpaceRelease(_overlayCS); _overlayCS = nullptr; }
    if (_v210Row) { free(_v210Row); _v210Row = nullptr; _v210RowSize = 0; }
    if (_ccSource) { free(_ccSource); _ccSource = nullptr; _ccSourceSize = 0; _ccW = _ccH = 0; }
    if (_scaleTemp) { free(_scaleTemp); _scaleTemp = nullptr; _scaleTempSize = 0; _tmpSrcW = _tmpSrcH = _tmpDstW = _tmpDstH = 0; }
    if (_ccTemp) { free(_ccTemp); _ccTemp = nullptr; _ccTempSize = 0; _ccTempW = _ccTempH = 0; }
    if (_ccConverter) { vImageConverter_Release(_ccConverter); _ccConverter = nullptr; }
    _useColorLUT = NO;
    if (_dstCS) { CGColorSpaceRelease(_dstCS); _dstCS = nullptr; }
    _haveYpCbCr = NO;
    { std::vector<int32_t>().swap(_audioIntBuf); }

    if (_output) {
        if (_audioEnabled) { _output->DisableAudioOutput(); _audioEnabled = NO; }
        if (_videoEnabled) { _output->DisableVideoOutput(); _videoEnabled = NO; }
        _output->Release();
        _output = nullptr;
    }
    _audioChannels = 0;
    _outputWidth = 0;
    _outputHeight = 0;
}

#pragma mark - Completion callback hooks

- (void)recycleCompletedFrame:(ASMutableFrame *)frame result:(BMDOutputFrameCompletionResult)result {
    if (result == bmdOutputFrameDisplayedLate) _lateCount++;
    else if (result == bmdOutputFrameDropped)  _droppedCount++;
    if ((_lateCount + _droppedCount) && ((_lateCount + _droppedCount) % 60 == 0)) {
        NSLog(@"[ASDeckLink] scheduled playback: %llu late, %llu dropped", _lateCount, _droppedCount);
    }
    std::lock_guard<std::mutex> lock(_poolMutex);
    if (frame) _freeFrames.push_back(frame);
}

- (void)scheduledPlaybackStopped {
    // All scheduled frames are done; return them to the free list.
    std::lock_guard<std::mutex> lock(_poolMutex);
    _freeFrames = _allFrames;
}

- (void)stopScheduledPlayback {
    if (_output && _videoEnabled) {
        _output->StopScheduledPlayback(0, nullptr, 0);
    }
    // Audio is scheduled in CONTINUOUS mode, where the card plays what it was
    // given in the order it was given and the stream time is advisory. So
    // whatever is still buffered when the timeline is torn down would play on
    // after it — against picture from a different position. That is how a
    // composition reloaded mid-session ended up with sound offset from its own
    // picture on SDI while the screen was fine, and why quitting and re-opening
    // "fixed" it: only a fresh EnableAudioOutput was clearing the buffer.
    if (_output && _audioEnabled) {
        _output->FlushBufferedAudioSamples();
    }
    std::lock_guard<std::mutex> lock(_poolMutex);
    _freeFrames = _allFrames;
    _scheduledTime = 0;
    _prerollCount = 0;
    _playbackStarted = NO;
}

- (uint32_t)bufferedVideoFrameCount {
    if (!_output || !_videoEnabled) return 0;
    uint32_t count = 0;
    _output->GetBufferedVideoFrameCount(&count);
    return count;
}

#pragma mark - Scratch buffers

- (BOOL)ensureComposeBuffer {
    const size_t need = (size_t)_outputWidth * (size_t)_outputHeight * 4;
    if (_composeBGRA && _composeBGRASize == need && _overlayCtx) return YES;
    if (_composeBGRA) free(_composeBGRA);
    _composeBGRA = (uint8_t *)malloc(need);
    _composeBGRASize = _composeBGRA ? need : 0;
    if (!_composeBGRA) return NO;

    // (Re)build the cached overlay context + colour space against the freshly
    // (re)allocated compose buffer, so the per-frame overlay draw never
    // allocates a CGColorSpace/CGContext. Drawn into the same _composeBGRA
    // memory each frame; the pointer is fixed for the lifetime of the buffer.
    if (_overlayCtx) { CGContextRelease(_overlayCtx); _overlayCtx = nullptr; }
    if (_overlayCS) { CGColorSpaceRelease(_overlayCS); _overlayCS = nullptr; }
    _overlayCS = CGColorSpaceCreateDeviceRGB();
    if (_overlayCS) {
        _overlayCtx = CGBitmapContextCreate(_composeBGRA, _outputWidth, _outputHeight, 8,
                                            (size_t)_outputWidth * 4, _overlayCS,
                                            kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    }
    return _overlayCtx != nullptr;
}

/// Lazily allocates (once per output width) the '2vuy' row buffer used by the
/// v210 packer. Avoids a per-frame heap allocation on the 10-bit YUV path.
- (BOOL)ensureV210RowBuffer {
    const size_t need = (size_t)_outputWidth * 2;
    if (_v210Row && _v210RowSize == need) return YES;
    if (_v210Row) free(_v210Row);
    _v210Row = (uint8_t *)malloc(need);
    _v210RowSize = _v210Row ? need : 0;
    return _v210Row != nullptr;
}

- (BOOL)ensureCCSourceForW:(int)w h:(int)h {
    const size_t need = (size_t)w * (size_t)h * 4;
    if (_ccSource && _ccW == w && _ccH == h) return YES;
    if (_ccSource) free(_ccSource);
    _ccSource = (uint8_t *)malloc(need);
    _ccSourceSize = _ccSource ? need : 0;
    _ccW = _ccSource ? w : 0; _ccH = _ccSource ? h : 0;
    return _ccSource != nullptr;
}

- (BOOL)ensureScaleTempForSrcW:(int)sw srcH:(int)sh dstW:(int)dw dstH:(int)dh {
    if (_scaleTemp && sw == _tmpSrcW && sh == _tmpSrcH && dw == _tmpDstW && dh == _tmpDstH) return YES;
    if (_scaleTemp) { free(_scaleTemp); _scaleTemp = NULL; }
    vImage_Buffer s = { NULL, (vImagePixelCount)sh, (vImagePixelCount)sw, (size_t)sw * 4 };
    vImage_Buffer d = { NULL, (vImagePixelCount)dh, (vImagePixelCount)dw, (size_t)dw * 4 };
    vImage_Error sz = vImageScale_ARGB8888(&s, &d, NULL, kvImageGetTempBufferSize | kvImageEdgeExtend);
    if (sz < 0) return NO;
    _scaleTempSize = (size_t)sz;
    _scaleTemp = sz > 0 ? malloc(_scaleTempSize) : nullptr;
    _tmpSrcW = sw; _tmpSrcH = sh; _tmpDstW = dw; _tmpDstH = dh;
    return sz == 0 || _scaleTemp != nullptr;
}

/// Builds (once) the source→target colour converter from the pixel buffer's own
/// colour attachments to `_dstCS`. Returns NO if a converter can't be made, in
/// which case the caller ships pixels without a colour transform.
- (BOOL)ensureColorConverterForBuffer:(CVPixelBufferRef)pb {
    if (_ccConverter) return YES;
    if (!_dstCS) return NO;
    CGColorSpaceRef srcCS = nullptr;
    CFDictionaryRef attach = CVBufferCopyAttachments(pb, kCVAttachmentMode_ShouldPropagate);
    if (attach) { srcCS = CVImageBufferCreateColorSpaceFromAttachments(attach); CFRelease(attach); }
    if (!srcCS) srcCS = CGColorSpaceCreateWithName(kCGColorSpaceITUR_709);

    vImage_CGImageFormat srcFmt = {
        .bitsPerComponent = 8, .bitsPerPixel = 32, .colorSpace = srcCS,
        .bitmapInfo = (CGBitmapInfo)(kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little),
        .version = 0, .decode = NULL, .renderingIntent = kCGRenderingIntentDefault,
    };
    vImage_CGImageFormat dstFmt = srcFmt;
    dstFmt.colorSpace = _dstCS;

    vImage_Error err = kvImageNoError;
    _ccConverter = vImageConverter_CreateWithCGImageFormat(&srcFmt, &dstFmt, NULL, kvImageNoFlags, &err);
    CGColorSpaceRelease(srcCS);
    if (!_ccConverter || err != kvImageNoError) {
        static BOOL logged = NO;
        if (!logged) { logged = YES; NSLog(@"[ASDeckLink] colour converter unavailable (err %ld) — shipping source colour", (long)err); }
        _ccConverter = nullptr;
        return NO;
    }

    // If the target shares the source primaries (Rec.709/BT.1886; HD sources are
    // Rec.709), the whole transform is a separable per-channel gamma. Sample the
    // converter once on a grey ramp to capture it as a 256-entry LUT, then apply
    // it per frame with the cheap vImageTableLookUp instead of the costly ICC
    // AnyToAny path. P3 output keeps AnyToAny (its primary matrix isn't separable).
    for (int i = 0; i < 256; i++) _identityLUT[i] = (Pixel_8)i;
    _useColorLUT = NO;
    if (_colorSpace == ASDeckLinkColorSpaceRec709BT1886) {
        Pixel_8 rampIn[256 * 4], rampOut[256 * 4];
        for (int i = 0; i < 256; i++) { rampIn[i*4+0]=i; rampIn[i*4+1]=i; rampIn[i*4+2]=i; rampIn[i*4+3]=255; }
        vImage_Buffer rs = { rampIn, 1, 256, 256 * 4 };
        vImage_Buffer rd = { rampOut, 1, 256, 256 * 4 };
        if (vImageConvert_AnyToAny(_ccConverter, &rs, &rd, NULL, kvImageNoFlags) == kvImageNoError) {
            for (int i = 0; i < 256; i++) _colorLUT[i] = rampOut[i*4+2]; // grey → R=G=B
            _useColorLUT = YES;
            NSLog(@"[ASDeckLink] colour: fast per-channel LUT (Rec.709/BT.1886)");
        }
    }
    if (!_useColorLUT) NSLog(@"[ASDeckLink] colour: ICC AnyToAny path (colorSpace %ld)", (long)_colorSpace);
    return YES;
}

#pragma mark - Compose pipeline

/// Colour-manages + scales the source into `_composeBGRA` (output res, black
/// blanking around an aspect-preserving fit-rect), then draws the overlay.
- (BOOL)composeBGRAFromPixelBuffer:(CVPixelBufferRef)pb overlay:(CGImageRef)overlay {
    if (![self ensureComposeBuffer]) return NO;
    const int outW = _outputWidth, outH = _outputHeight;
    const size_t outStride = (size_t)outW * 4;

    CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    const int srcW = (int)CVPixelBufferGetWidth(pb);
    const int srcH = (int)CVPixelBufferGetHeight(pb);
    const size_t srcStride = CVPixelBufferGetBytesPerRow(pb);
    void *srcBase = CVPixelBufferGetBaseAddress(pb);
    if (!srcBase || srcW <= 0 || srcH <= 0) { CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly); return NO; }

    // Colour-manage source → target space into a tightly-packed source-res buffer.
    const uint8_t *scaleSrc = (const uint8_t *)srcBase;
    size_t scaleSrcStride = srcStride;
    if ([self ensureColorConverterForBuffer:pb] && [self ensureCCSourceForW:srcW h:srcH]) {
        vImage_Buffer s = { srcBase, (vImagePixelCount)srcH, (vImagePixelCount)srcW, srcStride };
        vImage_Buffer d = { _ccSource, (vImagePixelCount)srcH, (vImagePixelCount)srcW, (size_t)srcW * 4 };
        if (_useColorLUT) {
            // Fast per-channel gamma LUT (Rec.709/BT.1886). Tables map ARGB channel
            // positions; our buffer is BGRA so positions 0/1/2 are colour (B,G,R)
            // and 3 is alpha (identity).
            if (vImageTableLookUp_ARGB8888(&s, &d, _colorLUT, _colorLUT, _colorLUT, _identityLUT, kvImageNoFlags) == kvImageNoError) {
                scaleSrc = _ccSource;
                scaleSrcStride = (size_t)srcW * 4;
            }
        } else {
            // General ICC path (P3 etc.). Preallocate the AnyToAny scratch once
            // per source size — a per-frame NULL temp mallocs every frame.
            if (_ccTempW != srcW || _ccTempH != srcH) {
                if (_ccTemp) { free(_ccTemp); _ccTemp = NULL; }
                vImage_Error need = vImageConvert_AnyToAny(_ccConverter, &s, &d, NULL, kvImageGetTempBufferSize);
                _ccTempSize = need > 0 ? (size_t)need : 0;
                _ccTemp = _ccTempSize ? malloc(_ccTempSize) : NULL;
                _ccTempW = srcW; _ccTempH = srcH;
            }
            if (vImageConvert_AnyToAny(_ccConverter, &s, &d, _ccTemp, kvImageNoFlags) == kvImageNoError) {
                scaleSrc = _ccSource;
                scaleSrcStride = (size_t)srcW * 4;
            }
        }
    }

    // Aspect-preserving fit into the output frame, using the source's DISPLAY
    // aspect (PAR-corrected) rather than the coded buffer aspect. For square-pixel
    // sources dispW/dispH == the coded size (no change); for an anamorphic master
    // the coded 2376×1080 (2.2:1) is fit as 16:9 and the buffer stretched into it,
    // filling the raster instead of letterboxing. The compositor lays subtitles
    // out against the same display size, so overlay and picture stay aligned.
    //
    // Filling instead (`_fillsFrame`), the raster is covered and the overhang
    // cropped: only the visible middle of the source is read, so a Flat on
    // 1080p is its middle 1920 columns copied 1:1, with no bars and no scaling.
    memset(_composeBGRA, 0, _composeBGRASize);
    const double dispW = (_srcDisplayW > 0) ? (double)_srcDisplayW : (double)srcW;
    const double dispH = (_srcDisplayH > 0) ? (double)_srcDisplayH : (double)srcH;
    const ASDeckLinkPictureFitResult place = ASDeckLinkPictureFit(srcW, srcH, dispW, dispH,
                                                                  outW, outH, _fillsFrame);
    const int fitW = place.dstWidth, fitH = place.dstHeight;
    const int cropW = place.srcWidth, cropH = place.srcHeight;
    const uint8_t *cropBase = scaleSrc + (size_t)place.srcY * scaleSrcStride + (size_t)place.srcX * 4;
    uint8_t *winBase = _composeBGRA + (size_t)place.dstY * outStride + (size_t)place.dstX * 4;

    if (fitW == cropW && fitH == cropH) {
        const size_t copyBytes = (size_t)cropW * 4;
        for (int row = 0; row < cropH; row++) {
            memcpy(winBase + (size_t)row * outStride, cropBase + (size_t)row * scaleSrcStride, copyBytes);
        }
    } else {
        vImage_Buffer src = { (void *)cropBase, (vImagePixelCount)cropH, (vImagePixelCount)cropW, scaleSrcStride };
        vImage_Buffer dstWin = { winBase, (vImagePixelCount)fitH, (vImagePixelCount)fitW, outStride };
        BOOL haveTemp = [self ensureScaleTempForSrcW:cropW srcH:cropH dstW:fitW dstH:fitH];
        // Fast resampler (edge-extend, no HQ Lanczos): live monitoring needs to
        // hit the output frame rate, and the quality difference is invisible on a
        // reference monitor. HQ here was a major lag contributor. (Matching the
        // output mode to the source resolution skips scaling entirely above.)
        vImage_Error verr = vImageScale_ARGB8888(&src, &dstWin, haveTemp ? _scaleTemp : NULL,
                                                 kvImageEdgeExtend);
        if (verr != kvImageNoError) {
            static BOOL logged = NO;
            if (!logged) { logged = YES; NSLog(@"[ASDeckLink] vImageScale error %ld", (long)verr); }
            CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
            return NO;
        }
    }
    CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);

    // Overlay at native output resolution over the opaque picture (the overlay
    // is already positioned within the active picture area by the compositor).
    // The draw context is cached in `_overlayCtx` (built in ensureComposeBuffer)
    // and shares memory with `_composeBGRA`, so no per-frame CGColorSpace /
    // CGContext is created here.
    if (overlay && _overlayCtx) {
        CGContextDrawImage(_overlayCtx, CGRectMake(0, 0, outW, outH), overlay);
    }
    return YES;
}

#pragma mark - Pixel-format packers (from _composeBGRA)

/// Builds the Rec.709 ARGB→YpCbCr conversion once (video range, 8-bit 4:2:2).
- (BOOL)ensureYpCbCrInfo {
    if (_haveYpCbCr) return YES;
    vImage_YpCbCrPixelRange range = { 16, 128, 235, 240, 255, 0, 255, 0 }; // 8-bit video range
    vImage_Error err = vImageConvert_ARGBToYpCbCr_GenerateConversion(
        kvImage_ARGBToYpCbCrMatrix_ITU_R_709_2, &range, &_argbToYpCbCr,
        kvImageARGB8888, kvImage422CbYpCrYp8, kvImageNoFlags);
    _haveYpCbCr = (err == kvImageNoError);
    return _haveYpCbCr;
}

/// Packs `_composeBGRA` into the output frame in the configured pixel format.
- (BOOL)packComposeIntoFrame:(ASMutableFrame *)frame {
    void *dst = nullptr;
    if (frame->GetBytes(&dst) != S_OK || !dst) return NO;
    const int outW = _outputWidth, outH = _outputHeight;
    const long dstStride = frame->GetRowBytes();
    const size_t srcStride = (size_t)outW * 4;

    switch (_outputPixelFormat) {
        case bmdFormat8BitBGRA: {
            for (int r = 0; r < outH; r++)
                memcpy((uint8_t *)dst + (size_t)r * dstStride, _composeBGRA + (size_t)r * srcStride, srcStride);
            return YES;
        }
        case bmdFormat8BitYUV: {
            if (![self ensureYpCbCrInfo]) return NO;
            uint8_t permute[4] = { 3, 2, 1, 0 }; // BGRA bytes → ARGB channel order
            vImage_Buffer s = { _composeBGRA, (vImagePixelCount)outH, (vImagePixelCount)outW, srcStride };
            vImage_Buffer d = { dst, (vImagePixelCount)outH, (vImagePixelCount)outW, (size_t)dstStride };
            return vImageConvert_ARGB8888To422CbYpCrYp8(&s, &d, &_argbToYpCbCr, permute, kvImageNoFlags) == kvImageNoError;
        }
        case bmdFormat10BitYUV:
            return [self pack2vuyToV210IntoFrame:frame];
        case bmdFormat10BitRGB:
            return [self packR210IntoFrame:frame];
        default:
            return NO;
    }
}

/// v210 (10-bit 4:2:2). The decode path is 8-bit (32BGRA), so the 10-bit
/// container carries 8-bit-precision data (samples promoted x4). We first build
/// an 8-bit '2vuy' (Cb Y Cr Y) row, then pack groups of 6 pixels into v210.
- (BOOL)pack2vuyToV210IntoFrame:(ASMutableFrame *)frame {
    if (![self ensureYpCbCrInfo]) return NO;
    if (![self ensureV210RowBuffer]) return NO;
    void *dst = nullptr;
    if (frame->GetBytes(&dst) != S_OK || !dst) return NO;
    const int outW = _outputWidth, outH = _outputHeight;
    const long dstStride = frame->GetRowBytes();

    uint8_t permute[4] = { 3, 2, 1, 0 };
    for (int y = 0; y < outH; y++) {
        vImage_Buffer s = { _composeBGRA + (size_t)y * (size_t)outW * 4, 1, (vImagePixelCount)outW, (size_t)outW * 4 };
        vImage_Buffer d = { _v210Row, 1, (vImagePixelCount)outW, (size_t)outW * 2 };
        if (vImageConvert_ARGB8888To422CbYpCrYp8(&s, &d, &_argbToYpCbCr, permute, kvImageNoFlags) != kvImageNoError) return NO;

        uint32_t *out = (uint32_t *)((uint8_t *)dst + (size_t)y * dstStride);
        // 2vuy is Cb Y0 Cr Y1 per pixel pair. Promote 8→10 bits (<<2) and pack
        // 6 pixels (3 pairs) into 4 little-endian 32-bit words.
        auto samp = [&](int idx) -> uint32_t {
            if (idx < 0) idx = 0; if (idx >= outW * 2) idx = outW * 2 - 1;
            return (uint32_t)_v210Row[idx] << 2;
        };
        int words = ((outW + 47) / 48) * 128 / 4;
        int px = 0;
        for (int w = 0; w < words; w += 4) {
            // pair0 at px, pair1 at px+2, pair2 at px+4 → byte offsets *2
            int b0 = px * 2;       // Cb0 Y0 Cr0 Y1
            int b1 = (px + 2) * 2; // Cb2 Y2 Cr2 Y3
            int b2 = (px + 4) * 2; // Cb4 Y4 Cr4 Y5
            uint32_t Cb0 = samp(b0 + 0), Y0 = samp(b0 + 1), Cr0 = samp(b0 + 2), Y1 = samp(b0 + 3);
            uint32_t Cb2 = samp(b1 + 0), Y2 = samp(b1 + 1), Cr2 = samp(b1 + 2), Y3 = samp(b1 + 3);
            uint32_t Cb4 = samp(b2 + 0), Y4 = samp(b2 + 1), Cr4 = samp(b2 + 2), Y5 = samp(b2 + 3);
            out[w + 0] = Cb0 | (Y0 << 10) | (Cr0 << 20);
            out[w + 1] = Y1  | (Cb2 << 10) | (Y2 << 20);
            out[w + 2] = Cr2 | (Y3 << 10) | (Cb4 << 20);
            out[w + 3] = Y4  | (Cr4 << 10) | (Y5 << 20);
            px += 6;
        }
    }
    return YES;
}

/// r210 (10-bit RGB, big-endian). 8-bit source promoted to 10 bits (<<2).
- (BOOL)packR210IntoFrame:(ASMutableFrame *)frame {
    void *dst = nullptr;
    if (frame->GetBytes(&dst) != S_OK || !dst) return NO;
    const int outW = _outputWidth, outH = _outputHeight;
    const long dstStride = frame->GetRowBytes();
    for (int y = 0; y < outH; y++) {
        const uint8_t *src = _composeBGRA + (size_t)y * (size_t)outW * 4;
        uint32_t *out = (uint32_t *)((uint8_t *)dst + (size_t)y * dstStride);
        for (int x = 0; x < outW; x++) {
            uint32_t B = (uint32_t)src[x * 4 + 0] << 2;
            uint32_t G = (uint32_t)src[x * 4 + 1] << 2;
            uint32_t R = (uint32_t)src[x * 4 + 2] << 2;
            uint32_t word = (R << 20) | (G << 10) | B;
            out[x] = OSSwapHostToBigInt32(word);
        }
    }
    return YES;
}

- (void)setSourceDisplayWidth:(int)width height:(int)height {
    _srcDisplayW = width > 0 ? width : 0;
    _srcDisplayH = height > 0 ? height : 0;
}

- (void)setFillsFrame:(BOOL)fills {
    _fillsFrame = fills;
}

#pragma mark - Scheduled playback (genlock)

- (BOOL)enqueueVideoFrameBGRA:(CVPixelBufferRef)pixelBuffer overlay:(CGImageRef)overlay {
    if (!_output || !_videoEnabled || !pixelBuffer) return NO;

    ASMutableFrame *frame = nullptr;
    {
        std::lock_guard<std::mutex> lock(_poolMutex);
        if (_freeFrames.empty()) return NO;   // card is behind — drop this source frame
        frame = _freeFrames.back();
        _freeFrames.pop_back();
    }

    const BOOL composed = [self composeBGRAFromPixelBuffer:pixelBuffer overlay:overlay];
    const BOOL packed = composed ? [self packComposeIntoFrame:frame] : NO;
    if (!composed || !packed) {
        // Once per enable, not per frame: at 24 fps a per-frame log of a
        // permanent failure is its own denial of service.
        static BOOL logged = NO;
        if (!logged) {
            logged = YES;
            NSLog(@"[ASDeckLink] frame dropped before scheduling: composed=%d packed=%d fmt=0x%x",
                  (int)composed, (int)packed, (unsigned)_outputPixelFormat);
        }
        std::lock_guard<std::mutex> lock(_poolMutex);
        _freeFrames.push_back(frame);
        return NO;
    }

    HRESULT hr = _output->ScheduleVideoFrame(frame, _scheduledTime, _frameDuration, _timeScale);
    if (hr != S_OK) {
        static BOOL logged = NO;
        if (!logged) { logged = YES; NSLog(@"[ASDeckLink] ScheduleVideoFrame failed hr=0x%x", (unsigned)hr); }
        std::lock_guard<std::mutex> lock(_poolMutex);
        _freeFrames.push_back(frame);
        return NO;
    }
    _scheduledTime += _frameDuration;

    // Preroll a few frames before letting the hardware clock run, so playback
    // starts with a cushion against jitter (smooth, no first-frame stutter).
    if (!_playbackStarted) {
        _prerollCount++;
        if (_prerollCount >= kPrerollFrames) {
            HRESULT shr = _output->StartScheduledPlayback(0, _timeScale, 1.0);
            NSLog(@"[ASDeckLink] StartScheduledPlayback after %d preroll frames hr=0x%x", _prerollCount, (unsigned)shr);
            _playbackStarted = YES;
        }
    }
    return YES;
}

- (BOOL)displayVideoFrameBGRA:(CVPixelBufferRef)pixelBuffer overlay:(CGImageRef)overlay {
    if (!_output || !_videoEnabled || !pixelBuffer || !_scrubFrame) return NO;
    if (![self composeBGRAFromPixelBuffer:pixelBuffer overlay:overlay] ||
        ![self packComposeIntoFrame:_scrubFrame]) return NO;
    HRESULT hr = _output->DisplayVideoFrameSync(_scrubFrame);
    static BOOL logged = NO;
    if (!logged) { logged = YES; NSLog(@"[ASDeckLink] DisplayVideoFrameSync first frame hr=0x%x", (unsigned)hr); }
    return hr == S_OK;
}

#pragma mark - Audio

/// Float [-1, 1] → interleaved 32-bit signed integer PCM (DeckLink has no float
/// sample type). Fills the cached `_audioIntBuf` so no per-chunk heap allocation
/// is needed.
- (const int32_t *)int32FromFloat:(const float *)samples frameCount:(uint32_t)frameCount {
    const uint32_t total = frameCount * (uint32_t)_audioChannels;
    if (_audioIntBuf.size() < total) _audioIntBuf.resize(total);
    for (uint32_t i = 0; i < total; i++) {
        float v = samples[i];
        if (v > 1.0f) v = 1.0f; else if (v < -1.0f) v = -1.0f;
        _audioIntBuf[i] = (int32_t)lrintf(v * 2147483647.0f);
    }
    return _audioIntBuf.data();
}

- (void)scheduleAudioSamples:(const float *)samples frameCount:(uint32_t)frameCount streamTime:(CMTime)streamTime {
    if (!_output || !_audioEnabled || !samples || frameCount == 0) return;
    const int32_t *ints = [self int32FromFloat:samples frameCount:frameCount];
    uint32_t written = 0;
    BMDTimeValue t = (BMDTimeValue)(CMTimeGetSeconds(streamTime) * (double)48000);
    _output->ScheduleAudioSamples((void *)ints, frameCount, t, 48000, &written);
}

- (uint32_t)bufferedAudioSampleFrameCount {
    if (!_output || !_audioEnabled) return 0;
    uint32_t count = 0;
    _output->GetBufferedAudioSampleFrameCount(&count);
    return count;
}

@end

#else  // ---------------------------------------------------------------------
// Stub build (no SDK headers vendored).

@implementation ASDeckLinkDisplayMode
- (instancetype)initWithModeID:(int64_t)modeID width:(NSInteger)width height:(NSInteger)height
                           fps:(double)fps interlaced:(BOOL)interlaced name:(NSString *)name {
    if ((self = [super init])) {
        _modeID = modeID; _width = width; _height = height;
        _fps = fps; _interlaced = interlaced; _name = [name copy] ?: @"";
    }
    return self;
}
@end

@implementation ASDeckLinkDevice
@synthesize persistentID = _persistentID;
@synthesize displayName = _displayName;

+ (BOOL)isRuntimeAvailable { return NO; }
+ (NSArray<ASDeckLinkDevice *> *)availableDevices { return @[]; }
+ (NSString *)runRGB444ProbeForDeviceID:(NSString *)deviceID
                                 modeID:(int64_t)modeID
                                seconds:(double)seconds {
    return @"Built without the DeckLink SDK.";
}

- (NSArray<ASDeckLinkDisplayMode *> *)availableOutputModes { return @[]; }

- (nullable NSString *)configurationWarning { return nil; }
- (BOOL)enableOutputWithModeID:(int64_t)modeID
                   pixelFormat:(ASDeckLinkPixelFormat)pixelFormat
                    colorSpace:(ASDeckLinkColorSpace)colorSpace
             audioChannelCount:(int)audioChannelCount
                         error:(NSError * _Nullable * _Nullable)error {
    if (error) *error = [NSError errorWithDomain:@"ASDeckLink" code:-1
                                        userInfo:@{NSLocalizedDescriptionKey:
                          @"Built without the Blackmagic Desktop Video SDK."}];
    return NO;
}
- (BOOL)supportsDualLinkSDI { return NO; }
- (BOOL)supportsQuadLinkSDI { return NO; }
- (BOOL)supportsSMPTELevelA { return NO; }
- (nullable NSString *)applySDIColorSpace:(ASDeckLinkSDIColorSpace)colorSpace
                                     link:(ASDeckLinkSDILink)link
                                 threeGig:(ASDeckLinkSDI3GFormat)threeGig { return nil; }
- (void)disableOutput {}
- (void)setSourceDisplayWidth:(int)width height:(int)height {}
- (void)setFillsFrame:(BOOL)fills {}
- (BOOL)enqueueVideoFrameBGRA:(CVPixelBufferRef)pixelBuffer overlay:(CGImageRef)overlay { return NO; }
- (uint32_t)bufferedVideoFrameCount { return 0; }
- (void)stopScheduledPlayback {}
- (BOOL)displayVideoFrameBGRA:(CVPixelBufferRef)pixelBuffer overlay:(CGImageRef)overlay { return NO; }
- (void)scheduleAudioSamples:(const float *)samples frameCount:(uint32_t)frameCount streamTime:(CMTime)streamTime {}
- (uint32_t)bufferedAudioSampleFrameCount { return 0; }

@end

#endif
