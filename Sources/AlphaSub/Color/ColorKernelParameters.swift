import Foundation

// MARK: - The transform, flattened for a GPU kernel
//
// The Metal path must produce the same picture as the CPU path, and the only
// reliable way to guarantee that is for both to be fed from the same
// `ColorTransform` rather than each carrying its own copy of the numbers. This
// struct is that shared payload: plain 4-byte scalars in declaration order, so
// it maps onto an identically-declared Metal struct without padding surprises.

public struct ColorKernelParameters: Equatable, Sendable {

    /// How the target's transfer curve is evaluated in the kernel.
    public enum TransferKind: UInt32, Sendable {
        /// `pow(l, 1/targetGamma)` — BT.1886, gamma 2.2, gamma 2.6.
        case pureGamma = 0
        /// IEC 61966-2-1 piecewise.
        case sRGB = 1
        /// ITU-R BT.709 camera OETF, piecewise.
        case rec709OETF = 2
        /// No encode.
        case linear = 3
    }

    // Row-major linear source -> linear target matrix.
    public var m0: Float, m1: Float, m2: Float
    public var m3: Float, m4: Float, m5: Float
    public var m6: Float, m7: Float, m8: Float

    /// Largest source code value (4095 for 12-bit DCDM).
    public var sourceMaximum: Float
    /// Source transfer: `linear = sourceScale * pow(v, sourceGamma)`.
    public var sourceScale: Float
    public var sourceGamma: Float
    /// Target transfer, used when `transferKind == .pureGamma`:
    /// `v = pow(linear / targetScale, 1 / targetGamma)`.
    public var targetGamma: Float
    public var targetScale: Float
    /// Output range, normalised: full is (0, 1), limited is (16/255, 219/255).
    public var rangeLow: Float
    public var rangeSpan: Float
    public var transferKind: UInt32
}

extension ColorTransform {

    /// Flattens this transform for a GPU kernel, or nil when the source
    /// transfer is not a scaled power law — the kernel decodes the source with
    /// a single `pow`, so a piecewise source (sRGB, BT.709 OETF) has no GPU
    /// form here and the caller must stay on the CPU. Every DCP source is
    /// `.dcdm`, so in practice this only ever returns nil for the authoring
    /// direction, which does not run on the GPU.
    public func kernelParameters(sourceBitDepth: Int = DCDM.bitDepth,
                                 targetRange: ColorRange = .full) -> ColorKernelParameters? {
        let sourceScale: Double
        let sourceGamma: Double
        switch source.transfer {
        case .dcdm:
            sourceScale = DCDM.luminanceScale
            sourceGamma = DCDM.gamma
        case .gamma26:
            sourceScale = 1.0
            sourceGamma = 2.6
        case .gamma22:
            sourceScale = 1.0
            sourceGamma = 2.2
        case .bt1886:
            sourceScale = 1.0
            sourceGamma = 2.4
        case .linear:
            sourceScale = 1.0
            sourceGamma = 1.0
        case .sRGB, .rec709OETF:
            return nil
        }

        let kind: ColorKernelParameters.TransferKind
        var targetGamma = 1.0
        var targetScale = 1.0
        switch target.transfer {
        case .bt1886:      kind = .pureGamma; targetGamma = 2.4
        case .gamma22:     kind = .pureGamma; targetGamma = 2.2
        case .gamma26:     kind = .pureGamma; targetGamma = 2.6
        case .dcdm:        kind = .pureGamma; targetGamma = DCDM.gamma
                           targetScale = DCDM.luminanceScale
        case .sRGB:        kind = .sRGB
        case .rec709OETF:  kind = .rec709OETF
        case .linear:      kind = .linear
        }

        let bounds = targetRange.bounds(bitDepth: 8)
        let m = matrix.values.map(Float.init)
        return ColorKernelParameters(
            m0: m[0], m1: m[1], m2: m[2],
            m3: m[3], m4: m[4], m5: m[5],
            m6: m[6], m7: m[7], m8: m[8],
            sourceMaximum: Float((1 << sourceBitDepth) - 1),
            sourceScale: Float(sourceScale),
            sourceGamma: Float(sourceGamma),
            targetGamma: Float(targetGamma),
            targetScale: Float(targetScale),
            rangeLow: Float(bounds.low / 255.0),
            rangeSpan: Float((bounds.high - bounds.low) / 255.0),
            transferKind: kind.rawValue)
    }
}
