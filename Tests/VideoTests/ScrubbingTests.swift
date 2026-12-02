import XCTest
@testable import AlphaSubVideo

@MainActor
final class ScrubbingTests: XCTestCase {
    func testScrubClampsAndUpdatesCurrentTimeImmediately() {
        let engine = PlaybackEngine()
        engine.scrub(to: -5)
        XCTAssertEqual(engine.currentTime, 0)       // clamped low; duration is 0
        engine.scrub(to: 100)
        XCTAssertEqual(engine.currentTime, 0)       // clamped to duration (0)
    }

    func testBeginEndScrubbingRestoresPausedState() {
        let engine = PlaybackEngine()
        engine.beginScrubbing()
        engine.endScrubbing()
        XCTAssertEqual(engine.direction, .paused)
        XCTAssertEqual(engine.rate, 1.0)            // untouched default
    }

    func testBeginScrubbingIsIdempotent() {
        let engine = PlaybackEngine()
        engine.beginScrubbing()
        engine.beginScrubbing()                     // must not trap or double-store
        engine.endScrubbing()
        XCTAssertEqual(engine.direction, .paused)
    }

    func testEndWithoutBeginIsNoOp() {
        let engine = PlaybackEngine()
        engine.endScrubbing()                       // must not change state
        XCTAssertEqual(engine.direction, .paused)
    }
}
