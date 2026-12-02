import Foundation

// MARK: - The named colour spaces the suite converts between
//
// Each case is a (primaries, white point, transfer) triple. The names are
// deliberately explicit: `rec709` alone would be ambiguous between BT.1886,
// gamma 2.2 and sRGB, which are three different pictures over the same
// primaries, so each gets its own case and its own UI label.

public enum ColorSpace: String, CaseIterable, Sendable, Codable {

    /// Rec.709 primaries, D65, IEC 61966-2-1 piecewise transfer. Web and PC.
    case sRGB

    /// Rec.709 primaries, D65, BT.1886 (pure gamma 2.4). Broadcast SDR.
    case rec709

    /// Rec.709 primaries, D65, pure gamma 2.2. Consumer-monitor approximation.
    case rec709Gamma22

    /// P3 primaries, DCI white, gamma 2.6. Theatrical projection.
    case dciP3

    /// P3 primaries, D65, sRGB transfer — Apple's Display P3. The primaries
    /// and white of P3-D65 on a computer-display curve; NOT what a mastering
    /// spec means by "P3-D65" (that is `p3D65Gamma26`).
    case p3D65

    /// P3 primaries, D65, pure gamma 2.6 — "P3-D65" as mastering and delivery
    /// specs mean it (SMPTE ST 2067-21's P3D65): the picture a colourist
    /// graded on a D65 projector or reference monitor for cinema. Same
    /// primaries and white as Display P3 and a different curve, so choosing
    /// the wrong one of the two lifts or crushes every midtone.
    case p3D65Gamma26

    /// SMPTE ST 428-1 DCDM X'Y'Z': 12-bit, gamma 2.6, DCI white. Not an RGB
    /// space — it is the connection space the DCP itself is encoded in.
    case dcdmXYZ

    /// nil for `dcdmXYZ`, which has no RGB primaries.
    public var primaries: ColorPrimaries? {
        switch self {
        case .sRGB, .rec709, .rec709Gamma22: return .rec709
        case .dciP3: return .dciP3
        case .p3D65, .p3D65Gamma26: return .p3D65
        case .dcdmXYZ: return nil
        }
    }

    public var whitePoint: WhitePoint {
        primaries?.white ?? .dci
    }

    public var transfer: TransferFunction {
        switch self {
        case .sRGB, .p3D65: return .sRGB
        case .rec709: return .bt1886
        case .rec709Gamma22: return .gamma22
        case .dciP3, .p3D65Gamma26: return .gamma26
        case .dcdmXYZ: return .dcdm
        }
    }

    /// True for the XYZ connection space, false for the RGB display spaces.
    public var isXYZ: Bool { self == .dcdmXYZ }

    /// The RGB display spaces, in the order the UI lists them. `dcdmXYZ` is
    /// excluded: it is a source/target for authoring, never a monitor.
    public static let displayTargets: [ColorSpace] =
        [.sRGB, .rec709, .rec709Gamma22, .dciP3, .p3D65Gamma26, .p3D65]

    /// Untranslated identifier for logs, presets and test failures. UI labels
    /// are localised separately at the picker.
    public var identifier: String { rawValue }
}

// MARK: - Signal range

/// Whether the encoded code values span the full quantisation range or the
/// narrow video range (16-235 for 8-bit luma). Getting this wrong washes out
/// blacks or crushes them, so it travels alongside the colour space rather
/// than being assumed at the point of quantisation.
public enum ColorRange: String, CaseIterable, Sendable, Codable {
    case full
    case limited

    /// The code-value floor and ceiling for `bitDepth`-bit samples.
    public func bounds(bitDepth: Int) -> (low: Double, high: Double) {
        let maximum = Double((1 << bitDepth) - 1)
        switch self {
        case .full:
            return (0, maximum)
        case .limited:
            // 16/255 and 235/255 of full scale, scaled to the bit depth.
            let scale = Double(1 << (bitDepth - 8))
            return (16 * scale, 235 * scale)
        }
    }
}
