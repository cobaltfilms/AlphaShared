import XCTest
import AVFoundation
@testable import AlphaSubVideo

/// Exercises the scrub-audio data path: decoding the window out of real media
/// and cutting audible grains from it. Actual loudspeaker output can't be
/// asserted, but silence caused by a failed decode or a mis-addressed grain can.
@MainActor
final class AudioScrubberTests: XCTestCase {

    /// "Tears of Steel" (Blender Foundation, CC BY 3.0), kept out of the
    /// repository for its size: `tears-of-steel/` in ALPHASHARED_PRIVATE_SAMPLES.
    private var sampleURL: URL {
        PrivateFixtures.sample("tears-of-steel/tears_of_steel_1080p.mp4")
    }

    private func waitForWindow(_ scrubber: AudioScrubber, timeout: TimeInterval = 20) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !scrubber.hasWindow && Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    func testDecodesAWindowOfRealAudio() async throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sampleURL.path),
                          "sample media not present")
        let scrubber = AudioScrubber()
        scrubber.begin(url: sampleURL, around: 30)
        await waitForWindow(scrubber)
        XCTAssertTrue(scrubber.hasWindow, "the scrub window never decoded")
        // ~20 s at 48 kHz; allow slack for the clip's own length.
        XCTAssertGreaterThan(scrubber.windowSampleCount, 48_000)
        scrubber.end()
    }

    func testGrainsCarrySignalWhileTheCursorMoves() async throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sampleURL.path),
                          "sample media not present")
        let scrubber = AudioScrubber()
        scrubber.begin(url: sampleURL, around: 30)
        await waitForWindow(scrubber)
        try XCTSkipUnless(scrubber.hasWindow, "the scrub window never decoded")

        // Walk the cursor forward the way a drag does, and collect what would
        // be played. Grains are rate-limited, so step in grain-sized hops.
        var peaks: [Float] = []
        var t = 30.0
        for _ in 0..<12 {
            t += 0.05
            if let grain = scrubber.debugGrain(at: t, reversed: false) {
                peaks.append(grain.max(by: { abs($0) < abs($1) }).map(abs) ?? 0)
            }
        }
        XCTAssertFalse(peaks.isEmpty, "no grains were produced")
        XCTAssertTrue(peaks.contains { $0 > 0.001 },
                      "every grain was silent — the window is not being addressed correctly")
        scrubber.end()
    }

    func testReverseGrainIsTheMirrorOfTheForwardOne() async throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sampleURL.path),
                          "sample media not present")
        let scrubber = AudioScrubber()
        scrubber.begin(url: sampleURL, around: 30)
        await waitForWindow(scrubber)
        try XCTSkipUnless(scrubber.hasWindow, "the scrub window never decoded")

        // A reverse grain reads the audio the cursor just passed over, so it
        // starts one grain-length earlier and runs backwards.
        guard let forward = scrubber.debugGrain(at: 30.0, reversed: false),
              let backward = scrubber.debugGrain(at: 30.08, reversed: true) else {
            return XCTFail("grains unavailable")
        }
        XCTAssertEqual(forward.count, backward.count)
        // Compare away from the fades. Converting seconds → sample index
        // truncates, so allow the pair to sit one sample apart.
        let mid = forward.count / 2
        let candidates = [-1, 0, 1].compactMap { shift -> Float? in
            let j = backward.count - 1 - mid + shift
            return backward.indices.contains(j) ? abs(forward[mid] - backward[j]) : nil
        }
        XCTAssertLessThan(candidates.min() ?? .infinity, 1e-6,
                          "the reverse grain is not the forward grain mirrored")
        scrubber.end()
    }

    /// The failure the user actually hears: grains generated but never handed
    /// to a running audio device.
    func testDraggingActuallyFeedsTheAudioDevice() async throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sampleURL.path),
                          "sample media not present")
        let scrubber = AudioScrubber()
        scrubber.begin(url: sampleURL, around: 30)
        await waitForWindow(scrubber)
        try XCTSkipUnless(scrubber.hasWindow, "the scrub window never decoded")
        try XCTSkipUnless(scrubber.engineError == nil,
                          "no audio device in this environment: \(scrubber.engineError ?? "")")

        // Simulate a drag: positions arriving faster than grains are emitted.
        var t = 30.0
        for _ in 0..<40 {
            t += 0.01
            scrubber.scrub(to: t)
            try? await Task.sleep(nanoseconds: 10_000_000)   // ~100 Hz
        }
        XCTAssertGreaterThan(scrubber.grainsScheduled, 1,
                             "the drag produced no scrub audio")
        XCTAssertTrue(scrubber.isRendering, "the player node never started")
        scrubber.end()
    }

    func testScrubBeforeTheWindowArrivesIsSilentNotCrashing() {
        let scrubber = AudioScrubber()
        scrubber.begin(url: nil, around: 0)
        scrubber.scrub(to: 1)
        scrubber.scrub(to: 2)
        scrubber.end()
    }
}
