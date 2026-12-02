import Foundation

// MARK: - Chromaticities, white points and the RGB<->XYZ matrices they imply
//
// No matrix in this module is hard-coded. Every one is derived from published
// chromaticity coordinates using the standard construction (Lindbloom,
// "RGB/XYZ Matrices"): build the primaries' XYZ, solve for the per-primary
// scale factors that put the white point at RGB (1,1,1), then scale the
// columns. Deriving rather than transcribing means the sRGB matrix the tests
// check against Lindbloom's published values is the *same code path* the DCI
// P3 matrix comes out of, so one verified case validates the construction.

/// An xy chromaticity coordinate (CIE 1931).
public struct Chromaticity: Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    /// XYZ of this chromaticity at unit luminance (Y = 1).
    public var xyz: (X: Double, Y: Double, Z: Double) {
        (x / y, 1.0, (1.0 - x - y) / y)
    }
}

/// A reference white. Stored as XYZ because the canonical published values for
/// D65 (0.95047, 1.0, 1.08883) do not round-trip exactly through the rounded
/// chromaticity pair (0.3127, 0.3290) — deriving matrices from the rounded xy
/// shifts the third row by ~1e-3 against every published table.
public struct WhitePoint: Equatable, Sendable {
    public let X: Double
    public let Y: Double
    public let Z: Double

    public init(X: Double, Y: Double, Z: Double) {
        self.X = X
        self.Y = Y
        self.Z = Z
    }

    /// From a chromaticity, at unit luminance.
    public init(x: Double, y: Double) {
        self.X = x / y
        self.Y = 1.0
        self.Z = (1.0 - x - y) / y
    }

    public var chromaticity: Chromaticity {
        let sum = X + Y + Z
        return Chromaticity(x: X / sum, y: Y / sum)
    }

    public var xyz: (X: Double, Y: Double, Z: Double) { (X, Y, Z) }

    /// CIE D65, the reference white of sRGB, Rec.709 and Display P3.
    public static let d65 = WhitePoint(X: 0.95047, Y: 1.0, Z: 1.08883)

    /// DCI white (x = 0.314, y = 0.351, ~6300 K) — the reference white of the
    /// DCDM and of DCI P3 projection. SMPTE ST 428-1 / ST 431-2.
    public static let dci = WhitePoint(x: 0.314, y: 0.351)
}

/// The three additive primaries of an RGB space plus its reference white.
public struct ColorPrimaries: Equatable, Sendable {
    public let red: Chromaticity
    public let green: Chromaticity
    public let blue: Chromaticity
    public let white: WhitePoint

    public init(red: Chromaticity, green: Chromaticity, blue: Chromaticity, white: WhitePoint) {
        self.red = red
        self.green = green
        self.blue = blue
        self.white = white
    }

    /// ITU-R BT.709 primaries at D65 — shared by sRGB and Rec.709.
    public static let rec709 = ColorPrimaries(
        red:   Chromaticity(x: 0.640, y: 0.330),
        green: Chromaticity(x: 0.300, y: 0.600),
        blue:  Chromaticity(x: 0.150, y: 0.060),
        white: .d65)

    /// SMPTE EG 432-1 P3 primaries at DCI white — theatrical projection.
    public static let dciP3 = ColorPrimaries(
        red:   Chromaticity(x: 0.680, y: 0.320),
        green: Chromaticity(x: 0.265, y: 0.690),
        blue:  Chromaticity(x: 0.150, y: 0.060),
        white: .dci)

    /// The same P3 primaries at D65 — Apple's Display P3 / P3-D65 mastering.
    public static let p3D65 = ColorPrimaries(
        red:   Chromaticity(x: 0.680, y: 0.320),
        green: Chromaticity(x: 0.265, y: 0.690),
        blue:  Chromaticity(x: 0.150, y: 0.060),
        white: .d65)

    /// Linear RGB -> XYZ, at this space's own white point (no adaptation).
    public var rgbToXYZ: Matrix3x3 {
        let r = red.xyz, g = green.xyz, b = blue.xyz
        let base = Matrix3x3(rows: (r.X, g.X, b.X),
                             (r.Y, g.Y, b.Y),
                             (r.Z, g.Z, b.Z))
        // Solve base * S = white for the per-primary scale vector S.
        guard let inverse = base.inverted else { return .identity }
        let s = inverse.apply(white.xyz)
        return Matrix3x3(rows: (r.X * s.0, g.X * s.1, b.X * s.2),
                         (r.Y * s.0, g.Y * s.1, b.Y * s.2),
                         (r.Z * s.0, g.Z * s.1, b.Z * s.2))
    }

    /// XYZ -> linear RGB, at this space's own white point (no adaptation).
    public var xyzToRGB: Matrix3x3 {
        rgbToXYZ.inverted ?? .identity
    }
}
