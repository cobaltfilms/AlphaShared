import Foundation

// MARK: - ITU-R BS.468 weighting
//
// The frequency weighting Leq(m) is measured through. Cinema loudness is not
// the flat energy of the soundtrack: BS.468 is a psychoacoustic curve that
// peaks around 6.3 kHz — where the ear is least forgiving — and rolls sharply
// away below 100 Hz, which is why a wall of low end does not by itself make a
// trailer fail and a bright, harsh one does.
//
// The standard defines the curve as an ANALYTIC response, not as a filter
// design, so that is what is implemented here. There is no IIR approximation to
// go subtly wrong at some sample rate nobody tested: the weight for a given
// frequency is evaluated directly, and applied to power spectra. That is exact
// for the energy measurement Leq(m) actually is, and it is checkable — the
// tests walk the response table published with the standard.

public enum ITU468Weighting {

    // Coefficients of the response function given in BS.468. They are the
    // standard's own numbers; do not "simplify" them.
    private static let a1 = -4.737338981378384e-24
    private static let a2 =  2.043828333606125e-15
    private static let a3 = -1.363894795463638e-7
    private static let b1 =  1.306612257412824e-19
    private static let b2 = -2.118150887518656e-11
    private static let b3 =  5.559488023498642e-4
    private static let numerator = 1.246332637532143e-4

    /// Unnormalised response magnitude at `frequency` Hz.
    private static func rawResponse(_ frequency: Double) -> Double {
        let f = frequency
        let f2 = f * f
        let f3 = f2 * f
        let f4 = f2 * f2
        let f5 = f4 * f
        let f6 = f4 * f2

        let h1 = a1 * f6 + a2 * f4 + a3 * f2 + 1
        let h2 = b1 * f5 + b2 * f3 + b3 * f
        let denominator = (h1 * h1 + h2 * h2).squareRoot()
        guard denominator > 0 else { return 0 }
        return numerator * f / denominator
    }

    /// The response at 1 kHz, which the curve is defined to pass at 0 dB.
    ///
    /// Normalising by this rather than by the +18.2 dB constant the standard
    /// quotes makes 1 kHz exactly 0 dB by construction, instead of within
    /// rounding of it.
    private static let referenceResponse = rawResponse(1000)

    /// Linear amplitude weight at `frequency` Hz. 1.0 at 1 kHz.
    public static func amplitudeWeight(atHz frequency: Double) -> Double {
        guard frequency > 0, referenceResponse > 0 else { return 0 }
        return rawResponse(frequency) / referenceResponse
    }

    /// Power weight — amplitude squared. This is what multiplies a power
    /// spectrum, and having it named stops the squaring being forgotten.
    public static func powerWeight(atHz frequency: Double) -> Double {
        let a = amplitudeWeight(atHz: frequency)
        return a * a
    }

    /// Weighting in dB at `frequency` Hz, as the standard's table states it.
    public static func decibels(atHz frequency: Double) -> Double {
        let a = amplitudeWeight(atHz: frequency)
        guard a > 0 else { return -.infinity }
        return 20 * log10(a)
    }

    /// Power weights for the bins of an `fftSize`-point real FFT at
    /// `sampleRate`. Precomputed once per analysis: evaluating a sixth-order
    /// polynomial per bin per block would otherwise dominate the measurement.
    public static func powerWeights(fftSize: Int, sampleRate: Double) -> [Double] {
        let bins = fftSize / 2 + 1
        guard bins > 0, sampleRate > 0 else { return [] }
        return (0..<bins).map { k in
            powerWeight(atHz: Double(k) * sampleRate / Double(fftSize))
        }
    }
}
