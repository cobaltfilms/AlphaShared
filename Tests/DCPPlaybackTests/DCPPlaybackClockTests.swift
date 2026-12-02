import XCTest
@testable import AlphaSubDCPPlayback

final class DCPPlaybackClockTests: XCTestCase {

    func testFrameIndexAtTime() {
        let c = DCPPlaybackClock(fps: 24, frameCount: 2400)   // 100 s
        XCTAssertEqual(c.frameIndex(at: 0), 0)
        XCTAssertEqual(c.frameIndex(at: 1), 24)
        XCTAssertEqual(c.frameIndex(at: 0.99), 23)     // still frame 23 just before 1 s
        XCTAssertEqual(c.frameIndex(at: -5), 0, "clamped low")
        XCTAssertEqual(c.frameIndex(at: 999), 2399, "clamped to last frame")
    }

    func testDurationAndTimeOfFrame() {
        let c = DCPPlaybackClock(fps: 25, frameCount: 250)
        XCTAssertEqual(c.duration, 10, accuracy: 1e-9)
        XCTAssertEqual(c.time(ofFrame: 50), 2, accuracy: 1e-9)
    }

    func testPrefetchWindowClamps() {
        let c = DCPPlaybackClock(fps: 24, frameCount: 100)
        XCTAssertEqual(c.prefetchWindow(around: 0, ahead: 24, behind: 2), 0...24)
        XCTAssertEqual(c.prefetchWindow(around: 99, ahead: 24, behind: 2), 97...99)
        XCTAssertEqual(c.prefetchWindow(around: 50, ahead: 10, behind: 5), 45...60)
    }

    func testEmptyReel() {
        let c = DCPPlaybackClock(fps: 24, frameCount: 0)
        XCTAssertEqual(c.frameIndex(at: 3), 0)
        XCTAssertNil(c.prefetchWindow(around: 0, ahead: 5, behind: 5))
    }

    func testZeroFpsFallsBackTo24() {
        let c = DCPPlaybackClock(fps: 0, frameCount: 48)
        XCTAssertEqual(c.fps, 24)
        XCTAssertEqual(c.frameIndex(at: 1), 24)
    }

    /// A frame's own presentation time is that frame. The transport hands the
    /// picture exactly these times after every seek and frame step; floored
    /// bare, frame 29 at 25 fps (1.16 s × 25 = 28.999999999999996) showed
    /// frame 28 — one frame in twenty-two at 25 and 50 fps, one in sixty at
    /// 30 and 60, none at 24 or 48.
    func testEveryFramesOwnTimeIsThatFrame() {
        for fps in [24.0, 25.0, 30.0, 48.0, 50.0, 60.0, 96.0, 100.0, 120.0] {
            let c = DCPPlaybackClock(fps: fps, frameCount: 400_000)
            var wrong = 0
            for n in 0..<400_000 where c.frameIndex(at: c.time(ofFrame: n)) != n { wrong += 1 }
            XCTAssertEqual(wrong, 0, "\(fps) fps: \(wrong) frames shown as the one before")
        }
    }

    func testFrame29At25IsFrame29() {
        let c = DCPPlaybackClock(fps: 25, frameCount: 1000)
        XCTAssertEqual(c.frameIndex(at: 29.0 / 25.0), 29)
        XCTAssertEqual(c.frameIndex(at: 1.159), 28, "a time inside frame 28 is still frame 28")
    }
}
