import CoreGraphics
import AlphaSubCore

/// A target video output mode for a Blackmagic DeckLink device, expressed in
/// the units the DeckLink SDK's `EnableVideoOutput` expects.
///
/// The frame rate is given as a rational duration: `fps == frameDurationScale /
/// frameDurationValue`. This matches the SDK convention (e.g. 23.976 fps is a
/// frame *duration* of 1001 over a *time scale* of 24000).
///
/// This type is pure value math — it carries no SDK handle. The bridge layer
/// takes a `DeckLinkVideoMode`, asks the hardware whether it can be played
/// (`DoesSupportVideoMode`), and only then enables output. Producing the mode
/// here keeps the frame-rate → SDK translation unit-testable without hardware.
public struct DeckLinkVideoMode: Equatable, Sendable {
    public let width: Int
    public let height: Int
    /// Frame duration numerator (the "value" in SDK terms), e.g. 1001.
    public let frameDurationValue: Int64
    /// Frame duration denominator (the "time scale" in SDK terms), e.g. 24000.
    public let frameDurationScale: Int64
    /// Interlaced output. AlphaSub's `FrameRate` cases are all progressive, so
    /// this is `false` today; kept for when interlaced delivery is added.
    public let isInterlaced: Bool
    /// Human-readable label for menus / preferences, e.g. "1080p 23.98".
    public let label: String

    public init(width: Int, height: Int, frameDurationValue: Int64,
                frameDurationScale: Int64, isInterlaced: Bool, label: String) {
        self.width = width
        self.height = height
        self.frameDurationValue = frameDurationValue
        self.frameDurationScale = frameDurationScale
        self.isInterlaced = isInterlaced
        self.label = label
    }

    /// Nominal frames-per-second (scale / value). 0 when value is 0.
    public var fps: Double {
        guard frameDurationValue != 0 else { return 0 }
        return Double(frameDurationScale) / Double(frameDurationValue)
    }
}

public enum DeckLinkModeMapper {

    /// The rational frame duration `(value, scale)` for a `FrameRate`, where
    /// `fps == scale / value`. NTSC-derived rates use the 1001 numerator so the
    /// DeckLink genlock runs at the true 23.976/29.97/59.94 cadence.
    public static func frameDuration(for frameRate: FrameRate) -> (value: Int64, scale: Int64) {
        switch frameRate {
        case .fps23_976:                  return (1001, 24000)
        case .fps24:                      return (1, 24)
        case .fps25:                      return (1, 25)
        case .fps29_97_ndf, .fps29_97_df: return (1001, 30000)
        case .fps30:                      return (1, 30)
        case .fps47_952:                  return (1001, 48000)
        case .fps48:                      return (1, 48)
        case .fps50:                      return (1, 50)
        case .fps59_94_ndf, .fps59_94_df: return (1001, 60000)
        case .fps60:                      return (1, 60)
        }
    }

    /// Short "<height>p <fps>" label used in menus and preferences.
    static func label(width: Int, height: Int, frameRate: FrameRate) -> String {
        let fps: String
        switch frameRate {
        case .fps23_976:                  fps = "23.98"
        case .fps29_97_ndf, .fps29_97_df: fps = "29.97"
        case .fps47_952:                  fps = "47.95"
        case .fps59_94_ndf, .fps59_94_df: fps = "59.94"
        default:                          fps = frameRate.rawValue
        }
        return "\(height)p \(fps)"
    }

    /// Builds the target DeckLink output mode for a loaded video.
    ///
    /// `naturalSize` is the video's pixel dimensions; it is rounded to whole
    /// pixels and never returned below 2×2 so a degenerate probe can't produce
    /// an unusable mode. Actual hardware support is verified downstream by the
    /// bridge via `DoesSupportVideoMode`; this only translates the inputs.
    public static func mode(naturalSize: CGSize, frameRate: FrameRate) -> DeckLinkVideoMode {
        let w = max(2, Int(naturalSize.width.rounded()))
        let h = max(2, Int(naturalSize.height.rounded()))
        let dur = frameDuration(for: frameRate)
        return DeckLinkVideoMode(
            width: w,
            height: h,
            frameDurationValue: dur.value,
            frameDurationScale: dur.scale,
            isInterlaced: false,
            label: label(width: w, height: h, frameRate: frameRate)
        )
    }
}
