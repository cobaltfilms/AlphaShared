import Foundation

// MARK: - Transfer functions
//
// `encode` goes linear light -> code value (an OETF, or the inverse of a
// display EOTF); `decode` goes back. Both operate on normalised [0,1] values.
//
// The three curves people all call "Rec.709" are deliberately separate cases,
// because conflating them is the single most common colour bug in DCP tooling
// (DCP-o-matic #3072): BT.1886 is pure gamma 2.4, "Rec.709 gamma 2.2" is the
// simplified consumer approximation, and sRGB is a piecewise curve with a
// linear toe. Same primaries, three different pictures.

public enum TransferFunction: String, CaseIterable, Sendable, Codable {

    /// No transfer — linear light.
    case linear

    /// IEC 61966-2-1 sRGB, piecewise with a linear toe.
    case sRGB

    /// ITU-R BT.709 camera OETF, piecewise with a 4.5 slope toe.
    case rec709OETF

    /// ITU-R BT.1886 reference display EOTF — pure gamma 2.4.
    case bt1886

    /// Pure gamma 2.2 — the consumer-monitor approximation.
    case gamma22

    /// Pure gamma 2.6 — DCI projection.
    case gamma26

    /// SMPTE ST 428-1 DCDM: gamma 2.6 with the 52.37/48 luminance scaling that
    /// puts the 48 cd/m2 reference white at 1.0.
    case dcdm

    /// Linear light -> encoded value.
    public func encode(_ linear: Double) -> Double {
        let l = max(0.0, linear)
        switch self {
        case .linear:
            return l
        case .sRGB:
            return l <= 0.0031308 ? 12.92 * l : 1.055 * pow(l, 1.0 / 2.4) - 0.055
        case .rec709OETF:
            return l < 0.018 ? 4.5 * l : 1.099 * pow(l, 0.45) - 0.099
        case .bt1886:
            return pow(l, 1.0 / 2.4)
        case .gamma22:
            return pow(l, 1.0 / 2.2)
        case .gamma26:
            return pow(l, 1.0 / 2.6)
        case .dcdm:
            return pow(l / DCDM.luminanceScale, 1.0 / DCDM.gamma)
        }
    }

    /// Encoded value -> linear light.
    public func decode(_ encoded: Double) -> Double {
        let v = max(0.0, encoded)
        switch self {
        case .linear:
            return v
        case .sRGB:
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        case .rec709OETF:
            return v < 0.081 ? v / 4.5 : pow((v + 0.099) / 1.099, 1.0 / 0.45)
        case .bt1886:
            return pow(v, 2.4)
        case .gamma22:
            return pow(v, 2.2)
        case .gamma26:
            return pow(v, 2.6)
        case .dcdm:
            return DCDM.luminanceScale * pow(v, DCDM.gamma)
        }
    }
}

// MARK: - DCDM constants (SMPTE ST 428-1)

public enum DCDM {

    /// The DCDM transfer's peak luminance term, cd/m2.
    public static let peakLuminance = 52.37

    /// DCI reference white luminance, cd/m2.
    public static let referenceWhiteLuminance = 48.0

    /// `E = 52.37 * V^2.6`, normalised so reference white lands on 1.0.
    public static let luminanceScale = peakLuminance / referenceWhiteLuminance

    public static let gamma = 2.6

    /// DCDM essence is 12-bit per component.
    public static let bitDepth = 12

    public static let maximumCodeValue = (1 << bitDepth) - 1
}
