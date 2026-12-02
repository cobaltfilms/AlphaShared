import Foundation

// MARK: - ITU-R BS.1770 K-weighting
//
// Two biquads in series: a high-shelf standing in for the acoustic effect of a
// head in a sound field, then a high-pass ("RLB") that discards the sub-bass
// the ear barely weighs. Together they are "K-weighting", and everything the
// broadcast world calls LUFS is measured through them.
//
// WHY THESE ARE DESIGNED AND NOT PASTED
//
// BS.1770 publishes its coefficients at 48 kHz only. Pasting that one table
// gives a filter that is silently wrong at every other rate — and while a DCP
// is 48 or 96 kHz, the source a film is normalised FROM is routinely 44.1.
// So the analog prototype the standard was derived from is implemented here
// and bilinear-transformed to whatever rate arrives; the tests then check that
// at 48 kHz it reproduces the published table to the last digit the standard
// prints.

/// One biquad section, transposed direct form II, in double precision.
///
/// The RLB stage puts its poles very close to the unit circle (38 Hz at 48 kHz),
/// which is where single-precision state accumulates audible error over a
/// programme-length signal.
public struct Biquad: Sendable, Equatable {
    public let b0, b1, b2, a1, a2: Double
    private var s1: Double = 0
    private var s2: Double = 0

    public init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
    }

    public mutating func reset() { s1 = 0; s2 = 0 }

    public mutating func process(_ x: Double) -> Double {
        let y = b0 * x + s1
        s1 = b1 * x - a1 * y + s2
        s2 = b2 * x - a2 * y
        return y
    }

    /// Magnitude response at `hz`, for checking a design rather than for use in
    /// the signal path.
    public func magnitude(atHz hz: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * hz / sampleRate
        let cw = cos(w), sw = sin(w)
        let c2w = cos(2 * w), s2w = sin(2 * w)
        let nr = b0 + b1 * cw + b2 * c2w
        let ni = -(b1 * sw + b2 * s2w)
        let dr = 1 + a1 * cw + a2 * c2w
        let di = -(a1 * sw + a2 * s2w)
        let n = (nr * nr + ni * ni).squareRoot()
        let d = (dr * dr + di * di).squareRoot()
        return d > 0 ? n / d : 0
    }
}

public enum KWeightingFilter {

    // The prototype BS.1770's 48 kHz table was generated from.
    private static let shelfF0 = 1681.974450955533
    private static let shelfGainDB = 3.999843853973347
    private static let shelfQ = 0.7071752369554196
    private static let highPassF0 = 38.13547087602444
    private static let highPassQ = 0.5003270373238773

    /// Stage 1 — the high-shelf.
    public static func shelvingStage(sampleRate: Double) -> Biquad {
        let k = tan(Double.pi * shelfF0 / sampleRate)
        let vh = pow(10, shelfGainDB / 20)
        // Not vh.squareRoot(): the standard's derivation uses this exponent,
        // and rounding it to 0.5 moves the 48 kHz coefficients in the fourth
        // decimal — enough for the conformance test below to notice.
        let vb = pow(vh, 0.4996667741545416)
        let k2 = k * k
        let denominator = 1 + k / shelfQ + k2
        return Biquad(
            b0: (vh + vb * k / shelfQ + k2) / denominator,
            b1: 2 * (k2 - vh) / denominator,
            b2: (vh - vb * k / shelfQ + k2) / denominator,
            a1: 2 * (k2 - 1) / denominator,
            a2: (1 - k / shelfQ + k2) / denominator)
    }

    /// Stage 2 — the RLB high-pass.
    public static func highPassStage(sampleRate: Double) -> Biquad {
        let k = tan(Double.pi * highPassF0 / sampleRate)
        let k2 = k * k
        let denominator = 1 + k / highPassQ + k2
        return Biquad(
            b0: 1, b1: -2, b2: 1,
            a1: 2 * (k2 - 1) / denominator,
            a2: (1 - k / highPassQ + k2) / denominator)
    }

    /// Both stages, in order.
    public static func stages(sampleRate: Double) -> [Biquad] {
        [shelvingStage(sampleRate: sampleRate), highPassStage(sampleRate: sampleRate)]
    }

    /// Combined K-weighting magnitude at `hz`.
    ///
    /// At 1 kHz this is +0.691 dB, and that is not a coincidence: it is exactly
    /// the −0.691 offset in the loudness formula, which exists to cancel it so
    /// that a 1 kHz tone reads its own dBFS level.
    public static func magnitude(atHz hz: Double, sampleRate: Double) -> Double {
        stages(sampleRate: sampleRate).reduce(1.0) {
            $0 * $1.magnitude(atHz: hz, sampleRate: sampleRate)
        }
    }
}
