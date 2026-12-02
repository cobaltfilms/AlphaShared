import XCTest
import AlphaSubCore
@testable import AlphaSubVideo

/// The auxiliary reel-local timecode shown for multi-reel DCPs next to the
/// primary (composition-time) display: each reel reports its own zero.
final class ReelLocalTimecodeTests: XCTestCase {

    private let boundaries = [(start: 0.0, end: 10.0), (start: 10.0, end: 1250.0)]

    func testNilWithoutBoundaries() {
        XCTAssertNil(PlaybackEngine.reelLocalTimecodeString(
            for: 42.5, reelBoundaries: [], frameRate: .fps24))
    }

    func testFirstReelStartsAtZero() {
        XCTAssertEqual(PlaybackEngine.reelLocalTimecodeString(
            for: 4.0, reelBoundaries: boundaries, frameRate: .fps24),
            "R1 00:00:04:00")
    }

    func testSecondReelRestartsAtZeroAtBoundary() {
        XCTAssertEqual(PlaybackEngine.reelLocalTimecodeString(
            for: 10.0, reelBoundaries: boundaries, frameRate: .fps24),
            "R2 00:00:00:00",
            "the second reel's first frame shows its own zero")
    }

    func testSecondReelLocalTime() {
        XCTAssertEqual(PlaybackEngine.reelLocalTimecodeString(
            for: 10.6, reelBoundaries: boundaries, frameRate: .fps24),
            "R2 00:00:00:14",
            "composition 10.6 s = reel 2 local 0.6 s = 14.4 frames @24 fps")
    }

    func testPositionBeforeFirstBoundaryClampsToZero() {
        let odd = [(start: 100.0, end: 200.0)]
        XCTAssertEqual(PlaybackEngine.reelLocalTimecodeString(
            for: 50.0, reelBoundaries: odd, frameRate: .fps24),
            "R1 00:00:00:00")
    }
}
