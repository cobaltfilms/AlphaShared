import XCTest
@testable import AlphaSubVideo

/// Unit tests for the pure cut-decision logic (synthetic distance arrays —
/// no video needed) plus an optional integration run on the demo clip.
final class ShotChangeDetectorTests: XCTestCase {

    /// Quiet background with one large spike → exactly one cut, at the spike.
    func testSingleSpikeDetected() {
        var d = [Double](repeating: 0.02, count: 40)
        d[20] = 0.9
        XCTAssertEqual(ShotChangeDetector.cutIndices(from: d), [20])
    }

    /// Two spikes closer than `minSpacing` (a camera flash spikes on the way
    /// in and on the way out) → only the first fires.
    func testFlashSuppressedByMinSpacing() {
        var d = [Double](repeating: 0.02, count: 40)
        d[20] = 0.9
        d[23] = 0.85
        XCTAssertEqual(ShotChangeDetector.cutIndices(from: d, minSpacing: 8), [20])
    }

    /// The same two spikes far enough apart → both fire.
    func testSpacedCutsBothDetected() {
        var d = [Double](repeating: 0.02, count: 60)
        d[10] = 0.9
        d[30] = 0.9
        XCTAssertEqual(ShotChangeDetector.cutIndices(from: d, minSpacing: 8), [10, 30])
    }

    /// A spike below the absolute floor never fires, even though it towers
    /// over a near-silent background statistically.
    func testBelowAbsoluteFloorIgnored() {
        var d = [Double](repeating: 0.001, count: 40)
        d[20] = 0.15   // < default floor of 0.18
        XCTAssertEqual(ShotChangeDetector.cutIndices(from: d), [])
    }

    /// Busy, high-motion content: a value that would be a clear cut on quiet
    /// footage is *normal* here, so the adaptive (mean + k·stddev) threshold
    /// must suppress it.
    func testAdaptiveThresholdSuppressesBusyContent() {
        // Alternating 0.25 / 0.45 → mean 0.35, stddev 0.1. Candidate 0.5 is
        // a local peak and above the floor but below mean + 3·stddev.
        var d = (0..<60).map { $0 % 2 == 0 ? 0.25 : 0.45 }
        d[30] = 0.5
        XCTAssertEqual(ShotChangeDetector.cutIndices(from: d), [])

        // The identical 0.5 spike over a quiet background *is* a cut.
        var quiet = [Double](repeating: 0.02, count: 60)
        quiet[30] = 0.5
        XCTAssertEqual(ShotChangeDetector.cutIndices(from: quiet), [30])
    }

    /// A ramp into a cut (partial dissolve/motion blur) fires once, on the
    /// peak frame, not on the rising edge.
    func testRampFiresOnPeakOnly() {
        var d = [Double](repeating: 0.02, count: 40)
        d[14] = 0.3
        d[15] = 0.9
        XCTAssertEqual(ShotChangeDetector.cutIndices(from: d), [15])
    }

    func testEmptyInput() {
        XCTAssertEqual(ShotChangeDetector.cutIndices(from: []), [])
    }

    /// Spikes at the array boundaries are handled (no out-of-range window).
    func testSpikesAtBoundaries() {
        var d = [Double](repeating: 0.02, count: 30)
        d[0] = 0.9
        d[29] = 0.9
        XCTAssertEqual(ShotChangeDetector.cutIndices(from: d, minSpacing: 8), [0, 29])
    }

    func testHistogramDistanceRange() {
        let a = [1.0, 0.0, 0.0, 0.0]
        let b = [0.0, 0.0, 0.0, 1.0]
        XCTAssertEqual(ShotChangeDetector.histogramDistance(a, a), 0, accuracy: 1e-12)
        XCTAssertEqual(ShotChangeDetector.histogramDistance(a, b), 1, accuracy: 1e-12)
    }

    // MARK: - Optional integration (needs the demo clip on disk)

    /// Runs the full AVFoundation pipeline on the lowres demo clip when it
    /// is present in `tears-of-steel/` of ALPHASHARED_PRIVATE_SAMPLES; skipped
    /// otherwise (and on CI).
    func testDetectorFindsCutsInSampleClip() async throws {
        let dir = PrivateFixtures.sample("tears-of-steel")
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil)) ?? []
        guard let clip = files.first(where: { $0.pathExtension.lowercased() == "mp4" }) else {
            throw XCTSkip(PrivateFixtures.skipMessage("tears-of-steel/*.mp4",
                                                      in: PrivateFixtures.samplesVariable))
        }
        let cuts = try await ShotChangeDetector.detectShotChanges(
            in: clip,
            progress: { _ in },
            isCancelled: { false }
        )
        XCTAssertFalse(cuts.isEmpty, "expected at least one shot change in the demo clip")
        XCTAssertEqual(cuts, cuts.sorted(), "cut times must be ascending")
        XCTAssertTrue(cuts.allSatisfy { $0 >= 0 })
    }
}
