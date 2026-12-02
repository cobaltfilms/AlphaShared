import Foundation

// MARK: - A source space, a target space, and the linear matrix between them
//
//   encoded source
//     -> decode source transfer          (to linear)
//     -> chromatic adaptation            (if the white points differ)
//     -> matrix                          (primaries change / XYZ <-> RGB)
//     -> encode target transfer
//
// The middle three steps collapse into one 3x3 matrix, built once here. The
// transform is symmetric by construction: swapping source and target produces
// the inverse conversion, which is what makes the same engine serve AlphaSUB's
// decode-for-display path and AlphaDCP's encode-for-authoring path.

public struct ColorTransform: Equatable, Sendable {

    public let source: ColorSpace
    public let target: ColorSpace
    public let adaptation: ChromaticAdaptation

    /// Linear source components -> linear target components.
    public let matrix: Matrix3x3

    public init(from source: ColorSpace,
                to target: ColorSpace,
                adaptation: ChromaticAdaptation = .bradford) {
        self.source = source
        self.target = target
        self.adaptation = adaptation
        self.matrix = Self.buildMatrix(from: source, to: target, adaptation: adaptation)
    }

    private static func buildMatrix(from source: ColorSpace,
                                    to target: ColorSpace,
                                    adaptation: ChromaticAdaptation) -> Matrix3x3 {
        let adapt = adaptation.matrix(from: source.whitePoint, to: target.whitePoint)
        switch (source.primaries, target.primaries) {
        case (nil, nil):
            // XYZ -> XYZ: adaptation only.
            return adapt
        case (nil, let destination?):
            // XYZ -> RGB: adapt the connection space to the display white
            // first, then hit it with the display's own matrix.
            return destination.xyzToRGB.multiplied(by: adapt)
        case (let origin?, nil):
            // RGB -> XYZ: the authoring direction.
            return adapt.multiplied(by: origin.rgbToXYZ)
        case (let origin?, let destination?):
            return destination.xyzToRGB
                .multiplied(by: adapt)
                .multiplied(by: origin.rgbToXYZ)
        }
    }

    /// True when source and target are the same space (the matrix is identity
    /// and both transfers match), so callers can skip the conversion entirely.
    public var isIdentity: Bool {
        source == target
    }

    /// The inverse conversion. Used by the authoring path and by the
    /// round-trip tests.
    public var inverse: ColorTransform {
        ColorTransform(from: target, to: source, adaptation: adaptation)
    }

    // MARK: Scalar application (reference implementation)

    /// Encoded, normalised source triple -> encoded, normalised target triple.
    /// Out-of-gamut results are clipped per channel; v1 does no gamut
    /// compression or tone mapping (see the plan's out-of-scope list).
    public func apply(_ v: (Double, Double, Double), clip: Bool = true) -> (Double, Double, Double) {
        let decode = source.transfer
        let linear = (decode.decode(v.0), decode.decode(v.1), decode.decode(v.2))
        var out = matrix.apply(linear)
        if clip {
            out = (min(max(out.0, 0), 1), min(max(out.1, 0), 1), min(max(out.2, 0), 1))
        }
        let encode = target.transfer
        return (encode.encode(out.0), encode.encode(out.1), encode.encode(out.2))
    }

    /// Linear source -> linear target, skipping both transfers.
    public func applyLinear(_ v: (Double, Double, Double)) -> (Double, Double, Double) {
        matrix.apply(v)
    }
}
