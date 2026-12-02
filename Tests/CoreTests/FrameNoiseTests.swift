import XCTest
@testable import AlphaSubCore

/// Seconds that ARE a frame boundary do not always multiply back to a whole
/// number of frames. Everything that turns a time into a frame, or asks
/// whether a cue is on at a time, has to read such a time as the boundary it
/// is — otherwise the answer is the frame before, on some frames and not on
/// others.
final class FrameNoiseTests: XCTestCase {

    /// Every frame of four and a half hours, at every rate a DCP runs at and
    /// the fractional ones video does.
    func testAFramesOwnSecondsAreThatFrame() {
        for rate in FrameRate.allCases {
            var wrong = 0
            var first: Int64 = -1
            for n in stride(from: Int64(0), to: 400_000, by: 1) {
                let seconds = Timecode(totalFrames: n, frameRate: rate).seconds
                if Timecode.fromSeconds(seconds, frameRate: rate).totalFrames != n {
                    wrong += 1
                    if first < 0 { first = n }
                }
            }
            XCTAssertEqual(wrong, 0, "\(rate.rawValue) fps: \(wrong) frames read as the one before, first \(first)")
        }
    }

    /// The case the report gave: 29/25 s × 25 computes to 28.999999999999996.
    func testFrame29At25() {
        XCTAssertEqual(Timecode.fromSeconds(29.0 / 25.0, frameRate: .fps25).totalFrames, 29)
        XCTAssertEqual(Timecode.fromSeconds(1.16, frameRate: .fps25).totalFrames, 29)
    }

    /// The floor is still a floor: a time genuinely inside a frame is that
    /// frame, right up to the next boundary.
    func testATimeInsideAFrameIsStillThatFrame() {
        XCTAssertEqual(Timecode.fromSeconds(0.99, frameRate: .fps24).totalFrames, 23)
        for rate in [FrameRate.fps24, .fps25, .fps48] {
            for n in [Int64(0), 1, 29, 86_399, 250_000] {
                for inside in [0.001, 0.5, 0.999] {
                    let seconds = (Double(n) + inside) / rate.value
                    XCTAssertEqual(Timecode.fromSeconds(seconds, frameRate: rate).totalFrames, n,
                                   "\(inside) into frame \(n) at \(rate.rawValue)")
                }
            }
        }
    }

    /// Negative times still truncate toward zero, with the same give.
    func testNegativeTimesTruncateTowardZero() {
        XCTAssertEqual(Timecode.fromSeconds(-0.5 / 24, frameRate: .fps24).totalFrames, 0)
        XCTAssertEqual(Timecode.fromSeconds(-29.0 / 25.0, frameRate: .fps25).totalFrames, -29)
        XCTAssertEqual(Timecode.fromSeconds(-1.5 / 24, frameRate: .fps24).totalFrames, -1)
    }

    // MARK: Cues

    /// AlphaDCP, 2026-11-23: reel 2 starts at frame 1597 of a 24 fps
    /// composition. Cues #6 (reel 00:01:15:12) and #7 (00:01:17:15) were not
    /// drawn on the frame a double-click sent the playhead to; #5 and #8 were.
    func testACueIsOnAtItsFirstFrameWhateverTheSumsLost() {
        let reelOffset = 1597.0 / 24
        for (cueFrame, name) in [(75 * 24 + 12, "#6"), (77 * 24 + 15, "#7"),
                                 (72 * 24 + 19, "#5"), (86 * 24 + 14, "#8")] {
            let start = Double(cueFrame) / 24 + reelOffset
            let end = start + 2
            let shown = Double(1597 + cueFrame) / 24            // the picture parked on it
            XCTAssertTrue(PlayerMath.isCueOn(start: start, end: end, at: shown), name)
            XCTAssertFalse(PlayerMath.isCueOn(start: start, end: end, at: shown - 1.0 / 24),
                           "\(name) a frame early")
        }
    }

    /// Every frame of a reel that starts anywhere: on at the first frame, off
    /// the frame before, off on the frame it ends on, on the frame before that.
    func testEdgesAtEveryFrameOfALaterReel() {
        for rate in [24.0, 25.0, 48.0] {
            for reelStart in [1597, 2880, 43_211] {
                let offset = Double(reelStart) / rate
                for cueFrame in stride(from: 0, to: 6000, by: 7) {
                    let start = Double(cueFrame) / rate + offset
                    let end = Double(cueFrame + 40) / rate + offset
                    func clock(_ frame: Int) -> Double { Double(reelStart + frame) / rate }
                    XCTAssertTrue(PlayerMath.isCueOn(start: start, end: end, at: clock(cueFrame)))
                    XCTAssertFalse(PlayerMath.isCueOn(start: start, end: end, at: clock(cueFrame - 1)))
                    XCTAssertTrue(PlayerMath.isCueOn(start: start, end: end, at: clock(cueFrame + 39)))
                    XCTAssertFalse(PlayerMath.isCueOn(start: start, end: end, at: clock(cueFrame + 40)))
                }
            }
        }
    }

    /// AlphaSUB's lookup: a seek target plus the timecode offset is the cue's
    /// start again, give or take the same noise.
    func testSubtitleIndexFindsACueAHairAboveTheClock() {
        let offset = 3600.0
        let start = offset + 9000.0 + 1813.0 / 24           // 2 h 30 in, on a frame
        let intervals = [(start: start, end: start + 2)]
        let seek = start - offset                           // what a double-click seeks to
        XCTAssertEqual(PlayerMath.subtitleIndex(at: seek, timecodeOffset: offset, intervals: intervals), 0)
        XCTAssertEqual(PlayerMath.subtitleIndex(at: seek.nextDown, timecodeOffset: offset, intervals: intervals), 0)
        XCTAssertNil(PlayerMath.subtitleIndex(at: seek - 1.0 / 24, timecodeOffset: offset, intervals: intervals))
    }
}
