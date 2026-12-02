import Foundation

// MARK: - Chromatic adaptation between reference whites
//
// The DCDM is at DCI white (x 0.314, y 0.351, ~6300 K); every display space we
// target except DCI P3 is at D65. Converting between them without adapting
// leaves a visible warm cast on white and a hue shift through the neutrals —
// the previous XYZColorConverter did exactly that and said so in a comment.
//
// Bradford is the method DCP-o-matic, DCIconverter, OpenColorIO and the ICC
// spec all use, so it is the default here. `none` reproduces the old
// behaviour: the source XYZ is fed to the destination matrix unchanged, as if
// it were already at the destination white.

public enum ChromaticAdaptation: String, CaseIterable, Sendable, Codable {

    /// Bradford cone response (industry standard).
    case bradford

    /// Von Kries (Hunt-Pointer-Estevez cone response).
    case vonKries

    /// No adaptation — the legacy "direct matrix" path.
    case none

    /// Cone response matrix, nil for `.none`.
    public var coneResponse: Matrix3x3? {
        switch self {
        case .bradford:
            return Matrix3x3(rows: ( 0.8951,  0.2664, -0.1614),
                             (-0.7502,  1.7135,  0.0367),
                             ( 0.0389, -0.0685,  1.0296))
        case .vonKries:
            return Matrix3x3(rows: ( 0.40024, 0.70760, -0.08081),
                             (-0.22630, 1.16532,  0.04570),
                             ( 0.00000, 0.00000,  0.91822))
        case .none:
            return nil
        }
    }

    /// Matrix taking XYZ measured under `source` white to XYZ under
    /// `destination` white: `M_B^-1 * diag(LMS_dst / LMS_src) * M_B`.
    public func matrix(from source: WhitePoint, to destination: WhitePoint) -> Matrix3x3 {
        guard let cone = coneResponse, let coneInverse = cone.inverted else { return .identity }
        if source == destination { return .identity }
        let src = cone.apply(source.xyz)
        let dst = cone.apply(destination.xyz)
        guard src.0 != 0, src.1 != 0, src.2 != 0 else { return .identity }
        let scale = Matrix3x3.diagonal(dst.0 / src.0, dst.1 / src.1, dst.2 / src.2)
        return coneInverse.multiplied(by: scale).multiplied(by: cone)
    }
}
