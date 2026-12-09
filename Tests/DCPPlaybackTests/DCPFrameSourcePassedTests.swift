import XCTest
@testable import AlphaSubDCPPlayback

/// A machine that decodes a little slower than the material must skip frames,
/// not fall behind for ever: what the playhead has passed is given up.
final class DCPFrameSourcePassedTests: XCTestCase {

    /// Never finishes a frame, so every armed decode stays in flight.
    final class StuckProvider: DCPPlanarPictureProvider, @unchecked Sendable {
        let frameCount: Int
        init(frameCount: Int) { self.frameCount = frameCount }
        func planarFrame(at index: Int) async throws -> DCPPlanarFrame {
            try await Task.sleep(nanoseconds: 60_000_000_000)
            throw CancellationError()
        }
    }

    func testPlayingForwardDropsWhatThePlayheadPassed() async throws {
        let source = try DCPFrameSource(segments: [.init(provider: StuckProvider(frameCount: 200))])
        await source.reposition(to: 10, ahead: 16, behind: 2)
        let before = await source.inFlightFrames
        XCTAssertTrue(before.contains(10))

        // Playback moved on by 20 frames with nothing decoded: no seek, just late.
        await source.reposition(to: 30, ahead: 16, behind: 2)
        let after = await source.inFlightFrames
        XCTAssertFalse(after.contains { $0 < 28 }, "frames already passed are still queued: \(after)")
        XCTAssertTrue(after.contains(30))
        XCTAssertTrue(after.contains(46))
        await source.flush()
    }

    func testPlayingBackwardsDropsWhatThePlayheadPassed() async throws {
        let source = try DCPFrameSource(segments: [.init(provider: StuckProvider(frameCount: 200))])
        await source.reposition(to: 100, ahead: 2, behind: 16, descending: true)
        await source.reposition(to: 70, ahead: 2, behind: 16, descending: true)
        let after = await source.inFlightFrames
        XCTAssertFalse(after.contains { $0 > 86 }, "frames already passed are still queued: \(after)")
        XCTAssertTrue(after.contains(70))
        await source.flush()
    }
}
