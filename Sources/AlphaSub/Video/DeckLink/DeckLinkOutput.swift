import Foundation
import CoreVideo
import CoreMedia
import CoreGraphics
import AlphaSubCore
import DeckLinkBridge

/// A DeckLink output device as surfaced to the UI.
public struct DeckLinkDeviceInfo: Identifiable, Equatable, Sendable {
    public let id: String      // persistent identifier (survives relaunch)
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

/// An output display mode the device supports (resolution + frame rate + scan),
/// independent of the source video. `id` is the raw BMDDisplayMode value.
public struct DeckLinkOutputMode: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let width: Int
    public let height: Int
    public let fps: Double
    public let interlaced: Bool
    public let name: String
    public init(id: Int64, width: Int, height: Int, fps: Double, interlaced: Bool, name: String) {
        self.id = id; self.width = width; self.height = height
        self.fps = fps; self.interlaced = interlaced; self.name = name
    }

    /// A concise menu label, e.g. "1920×1080 25p" or "1920×1080 29.97i".
    public var label: String {
        let scan = interlaced ? "i" : "p"
        let f = fps.rounded() == fps ? String(format: "%.0f", fps) : String(format: "%.2f", fps)
        return "\(width)×\(height) \(f)\(scan)"
    }
}

/// Output pixel format choice, independent of the source. Maps to the bridge enum.
public enum DeckLinkPixelFormat: Int, CaseIterable, Sendable {
    case yuv8 = 0    // '2vuy' 4:2:2 8-bit — broadcast default
    case yuv10 = 1   // 'v210' 4:2:2 10-bit
    // rawValue 2 was 'BGRA' 8-bit RGB. Withdrawn: SDI has no 8-bit RGB
    // mapping — RGB on SDI is 10- or 12-bit — so it was a menu item promising
    // a signal that does not exist, and the card silently sent something else.
    // The raw value is NOT reused, and `migrating(storedRawValue:)` moves an
    // existing choice up to 10-bit rather than dropping it back to the default.
    case rgb10 = 3   // 'r210' RGB 10-bit

    /// The stored choice, with the withdrawn 8-bit RGB option carried to the
    /// nearest thing that works.
    public static func migrating(storedRawValue raw: Int) -> DeckLinkPixelFormat? {
        if raw == 2 { return .rgb10 }
        return DeckLinkPixelFormat(rawValue: raw)
    }

    /// What the operator sees.
    ///
    /// "YCbCr", not "YUV". YUV is the analogue colour-difference encoding; what
    /// goes down an SDI link is YCbCr, and a reference monitor's own status
    /// readout says YCbCr. Calling it YUV in the menu meant the app and the
    /// monitor described the same signal with two different words — which is
    /// exactly the situation where an operator starts doubting which one is
    /// telling the truth.
    ///
    /// The sampling is named ONLY where it is a property of this choice. 4:2:2
    /// is: those two formats are 4:2:2 buffers and go out 4:2:2. The RGB ones
    /// are not labelled 4:4:4 — 8-bit RGB 4:4:4 is not an SDI mapping at all
    /// (SDI RGB is 10- or 12-bit), so "4:4:4 RGB 8-bit" names a signal that
    /// does not exist. What these two actually select is the FRAME BUFFER the
    /// card is handed; what reaches the wire depends on the link, which is why
    /// it is reported separately rather than promised in a menu item.
    ///
    /// The case names stay `yuv8`/`yuv10`: they are the persisted raw values'
    /// identifiers and renaming them buys nothing a comment cannot.
    public var label: String {
        switch self {
        case .yuv8:  return "YCbCr 4:2:2 8-bit"
        case .yuv10: return "YCbCr 4:2:2 10-bit"
        case .rgb10: return "RGB 10-bit"
        }
    }
}

/// What the card converts its output to on the SDI wire.
///
/// A DEVICE setting, not a property of the frames we send: Blackmagic's own
/// control panel words it "Video is converted to RGB 4:4:4" / "…to Y, Cb, Cr
/// 4:2:2", and it applies whatever buffer format the card is fed. Inferring it
/// from the pixel format instead — RGB buffer means RGB wire — is wrong in both
/// directions and produced a 4:4:4 request that was accepted and never reached
/// the monitor.
public enum DeckLinkSDIColorSpace: Int, CaseIterable, Sendable {
    case ycbcr422 = 0
    case rgb444 = 1

    public var label: String {
        switch self {
        case .ycbcr422: return "Y, Cb, Cr 4:2:2"
        case .rgb444:   return "RGB 4:4:4"
        }
    }
}

/// How many SDI connectors carry one picture. Offered per device — most cards
/// do single and dual, some add quad, and a menu listing all three everywhere
/// would be offering hardware the operator hasn't got.
public enum DeckLinkSDILink: Int, CaseIterable, Sendable {
    case single = 0
    case dual = 1
    case quad = 2

    public var label: String {
        switch self {
        case .single: return "Single Link"
        case .dual:   return "Dual Link"
        case .quad:   return "Quad Link"
        }
    }
}

/// 3G-SDI mapping. Level B is the normal one.
public enum DeckLinkSDI3GFormat: Int, CaseIterable, Sendable {
    case levelB = 0
    case levelA = 1

    public var label: String {
        switch self {
        case .levelB: return "SMPTE Level B (Normal)"
        case .levelA: return "SMPTE Level A"
        }
    }
}

/// Target display colour space the output is transformed into, so a calibrated
/// reference monitor set to the same space shows accurate colour. Raw values are
/// 1:1 with the bridge `ASDeckLinkColorSpace`.
public enum DeckLinkColorSpace: Int, CaseIterable, Sendable {
    case rec709BT1886 = 0   // Rec.709 primaries, BT.1886 (~γ2.4) — broadcast default
    case p3d65 = 1          // Display-P3 primaries, D65 white, γ2.6 — DCI/cinema

    public var label: String {
        switch self {
        case .rec709BT1886: return "Rec.709 / BT.1886"
        case .p3d65:        return "P3-D65 (2.6)"
        }
    }
}

/// Abstraction over a DeckLink output device. A protocol so the orchestration
/// controller and UI can be wired and unit-tested with a fake, independent of
/// hardware and the SDK.
public protocol DeckLinkOutputting: AnyObject {
    /// Devices currently attached (empty without Desktop Video / the SDK).
    static func availableDevices() -> [DeckLinkDeviceInfo]
    /// Whether the DeckLink runtime is present at all.
    static var isRuntimeAvailable: Bool { get }

    /// All output display modes the given device supports. Safe before `open`.
    func availableModes(deviceID: String) -> [DeckLinkOutputMode]
    /// Selects the device with the given persistent id. Returns false if absent.
    func open(deviceID: String) -> Bool
    /// Enables output at an explicit display mode, pixel format and target colour
    /// space, independent of the source. `audioChannels` 0 = video only.
    func enableOutput(modeID: Int64, pixelFormat: DeckLinkPixelFormat,
                      colorSpace: DeckLinkColorSpace, audioChannels: Int) -> Result<Void, Error>
    /// Sets the source's PAR/aperture-corrected display size so the picture is fit
    /// (and subtitles laid out) against the aspect actually shown, not the coded
    /// raster. `.zero` falls back to the coded buffer dimensions. Safe to set live.
    func setSourceDisplaySize(_ size: CGSize)
    /// Fill the raster instead of fitting the whole picture: no black bars, the
    /// overhang cropped (a Flat on 1080p loses 39 px each side). Off by default.
    /// Lay subtitles out with the same choice (`PlayerMath.outputPictureRect`,
    /// `DCPOverlayGeometry.pictureRect`). Safe to set live.
    func setFillsFrame(_ fills: Bool)
    /// Enqueues one source frame for genlocked scheduled playback. The bridge owns
    /// the frame pool + timeline and auto-starts playback after a short preroll.
    /// Returns false when the card is behind (no free frame — drop) or not enabled.
    func enqueueVideoFrame(_ pixelBuffer: CVPixelBuffer, overlay: CGImage?) -> Bool
    /// Displays one frame immediately (paused / scrub), off the scheduled timeline.
    func displayVideoFrame(_ pixelBuffer: CVPixelBuffer, overlay: CGImage?) -> Bool
    /// Non-nil when output started but the card could not be configured exactly
    /// as asked. Cleared by the next `enableOutput`.
    var configurationWarning: String? { get }

    /// Which SDI output options the open device actually has.
    var supportsDualLinkSDI: Bool { get }
    var supportsQuadLinkSDI: Bool { get }
    var supportsSMPTELevelA: Bool { get }

    /// Applies the SDI Output settings — the same controls Desktop Video Setup
    /// exposes. Call before `enableOutput`. Returns nil, or what didn't apply.
    func applySDISettings(colorSpace: DeckLinkSDIColorSpace,
                          link: DeckLinkSDILink,
                          threeGig: DeckLinkSDI3GFormat) -> String?
    /// Frames still queued in hardware (backpressure / diagnostics).
    var bufferedVideoFrameCount: Int { get }
    func stopScheduledPlayback()
    /// Schedules audio on the hardware timeline. `streamTime` is the sample
    /// position in the 48 kHz output stream. The implementation must apply any
    /// manual A/V offset itself.
    func scheduleAudio(_ samples: UnsafePointer<Float>, frameCount: Int, at streamTime: CMTime)
    var bufferedAudioFrameCount: Int { get }
    func close()
}

public extension DeckLinkOutputting {
    /// A conformer with no picture to place (a test fake) has nothing to fill.
    func setFillsFrame(_ fills: Bool) {}
}

/// Concrete `DeckLinkOutputting` backed by the Objective-C++ `ASDeckLinkDevice`.
public final class DeckLinkOutput: DeckLinkOutputting {
    private var device: ASDeckLinkDevice?

    public init() {}

    public static var isRuntimeAvailable: Bool { ASDeckLinkDevice.isRuntimeAvailable() }

    public static func availableDevices() -> [DeckLinkDeviceInfo] {
        ASDeckLinkDevice.availableDevices().map {
            DeckLinkDeviceInfo(id: $0.persistentID, name: $0.displayName)
        }
    }

    public func availableModes(deviceID: String) -> [DeckLinkOutputMode] {
        let dev = device ?? ASDeckLinkDevice.availableDevices().first { $0.persistentID == deviceID }
        guard let dev else { return [] }
        return dev.availableOutputModes().map {
            DeckLinkOutputMode(id: $0.modeID, width: Int($0.width), height: Int($0.height),
                               fps: $0.fps, interlaced: $0.interlaced, name: $0.name)
        }
    }

    public func open(deviceID: String) -> Bool {
        device = ASDeckLinkDevice.availableDevices().first { $0.persistentID == deviceID }
        return device != nil
    }

    public func enableOutput(modeID: Int64, pixelFormat: DeckLinkPixelFormat,
                             colorSpace: DeckLinkColorSpace, audioChannels: Int) -> Result<Void, Error> {
        guard let device else {
            return .failure(DeckLinkError.noDeviceOpen)
        }
        do {
            // rawValues are 1:1 with the bridge enums, so this never fails.
            let bridgeFormat = ASDeckLinkPixelFormat(rawValue: pixelFormat.rawValue)!
            let bridgeSpace = ASDeckLinkColorSpace(rawValue: colorSpace.rawValue)!
            try device.enableOutput(withModeID: modeID,
                                    pixelFormat: bridgeFormat,
                                    colorSpace: bridgeSpace,
                                    audioChannelCount: Int32(audioChannels))
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    public var configurationWarning: String? { device?.configurationWarning }

    public var supportsDualLinkSDI: Bool { device?.supportsDualLinkSDI ?? false }
    public var supportsQuadLinkSDI: Bool { device?.supportsQuadLinkSDI ?? false }
    public var supportsSMPTELevelA: Bool { device?.supportsSMPTELevelA ?? false }

    public func applySDISettings(colorSpace: DeckLinkSDIColorSpace,
                                 link: DeckLinkSDILink,
                                 threeGig: DeckLinkSDI3GFormat) -> String? {
        guard let device else { return nil }
        // rawValues are 1:1 with the bridge enums.
        return device.apply(ASDeckLinkSDIColorSpace(rawValue: colorSpace.rawValue)!,
                                         link: ASDeckLinkSDILink(rawValue: link.rawValue)!,
                                         threeGig: ASDeckLinkSDI3GFormat(rawValue: threeGig.rawValue)!)
    }

    public func setSourceDisplaySize(_ size: CGSize) {
        device?.setSourceDisplayWidth(Int32(max(0, size.width.rounded())),
                                      height: Int32(max(0, size.height.rounded())))
    }

    public func setFillsFrame(_ fills: Bool) {
        device?.setFillsFrame(fills)
    }

    public func enqueueVideoFrame(_ pixelBuffer: CVPixelBuffer, overlay: CGImage?) -> Bool {
        device?.enqueueVideoFrameBGRA(pixelBuffer, overlay: overlay) ?? false
    }

    public func displayVideoFrame(_ pixelBuffer: CVPixelBuffer, overlay: CGImage?) -> Bool {
        device?.displayVideoFrameBGRA(pixelBuffer, overlay: overlay) ?? false
    }

    public var bufferedVideoFrameCount: Int {
        Int(device?.bufferedVideoFrameCount() ?? 0)
    }

    public func stopScheduledPlayback() { device?.stopScheduledPlayback() }

    public func scheduleAudio(_ samples: UnsafePointer<Float>, frameCount: Int, at streamTime: CMTime) {
        device?.scheduleAudioSamples(samples, frameCount: UInt32(frameCount), streamTime: streamTime)
    }

    public var bufferedAudioFrameCount: Int {
        Int(device?.bufferedAudioSampleFrameCount() ?? 0)
    }

    public func close() {
        device?.disableOutput()
        device = nil
    }
}

public enum DeckLinkError: LocalizedError {
    case noDeviceOpen
    case noModeSelected
    /// Another application holds the card's output.
    case outputBusy

    /// True when `error` is the bridge saying the output is held by another
    /// process — the one failure an operator can fix by quitting something.
    public static func isOutputBusy(_ error: Error) -> Bool {
        if case DeckLinkError.outputBusy = error { return true }
        let ns = error as NSError
        return ns.domain == "ASDeckLink" && ns.code == 4
    }

    public var errorDescription: String? {
        switch self {
        case .outputBusy:
            return String(localized: "The SDI output is in use by another application. Quit it (DaVinci Resolve, Media Express, Desktop Video…) or release its video output, then turn the SDI output on again.")
        case .noDeviceOpen: return String(localized: "No DeckLink device is open.")
        case .noModeSelected: return String(localized: "No output video mode selected.")
        }
    }
}
