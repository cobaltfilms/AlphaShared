import XCTest
@testable import AlphaSubAudio

// The response table published with ITU-R BS.468. If the implementation drifts
// from these, Leq(m) is measuring something that is not Leq(m) — and it will
// still return a plausible-looking number, which is why this table is here
// rather than a spot check at 1 kHz.

final class ITU468WeightingTests: XCTestCase {

    /// frequency Hz → weighting dB, from the standard.
    private let table: [(Double, Double)] = [
        (31.5,  -29.9),
        (63,    -23.9),
        (100,   -19.8),
        (200,   -13.8),
        (400,    -7.8),
        (800,    -1.9),
        (1000,    0.0),
        (2000,    5.6),
        (3150,    9.0),
        (4000,   10.5),
        (5000,   11.7),
        (6300,   12.2),
        (7100,   12.0),
        (8000,   11.4),
        (9000,   10.1),
        (10000,   8.1),
        (12500,   0.0),
        (14000,  -5.3),
        (16000, -11.7),
        (20000, -22.2),
    ]

    func testResponseMatchesThePublishedTable() {
        for (hz, expected) in table {
            let actual = ITU468Weighting.decibels(atHz: hz)
            XCTAssertEqual(actual, expected, accuracy: 0.4,
                           "\(hz) Hz: expected \(expected) dB, got \(String(format: "%.2f", actual))")
        }
    }

    func testOneKilohertzIsExactlyUnity() {
        // The curve is defined to pass 0 dB at 1 kHz, and everything else is
        // relative to it.
        XCTAssertEqual(ITU468Weighting.amplitudeWeight(atHz: 1000), 1.0, accuracy: 1e-12)
        XCTAssertEqual(ITU468Weighting.decibels(atHz: 1000), 0.0, accuracy: 1e-9)
    }

    func testCurvePeaksAroundSixPointThreeKilohertz() {
        // The characteristic BS.468 shape: most sensitive where the ear is
        // least forgiving, not flat and not A-weighted.
        let peak = stride(from: 100.0, to: 20000.0, by: 10.0)
            .max { ITU468Weighting.decibels(atHz: $0) < ITU468Weighting.decibels(atHz: $1) }!
        XCTAssertEqual(peak, 6300, accuracy: 500)
    }

    func testPowerWeightIsAmplitudeSquared() {
        for hz in [50.0, 1000.0, 6300.0, 15000.0] {
            let a = ITU468Weighting.amplitudeWeight(atHz: hz)
            XCTAssertEqual(ITU468Weighting.powerWeight(atHz: hz), a * a, accuracy: 1e-12)
        }
    }

    func testBinWeightsCoverTheWholeSpectrumIncludingDCAndNyquist() {
        let weights = ITU468Weighting.powerWeights(fftSize: 4096, sampleRate: 48_000)
        XCTAssertEqual(weights.count, 2049)
        XCTAssertEqual(weights[0], 0, accuracy: 1e-12, "DC must not be weighted in")

        // Bin at 1 kHz: 1000 / (48000/4096) = 85.33 → bin 85 is 996 Hz.
        XCTAssertEqual(weights[85], 1.0, accuracy: 0.01)
    }

    func testZeroAndNegativeFrequenciesAreHarmless() {
        XCTAssertEqual(ITU468Weighting.amplitudeWeight(atHz: 0), 0)
        XCTAssertEqual(ITU468Weighting.amplitudeWeight(atHz: -100), 0)
    }
}
