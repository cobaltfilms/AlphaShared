import XCTest
@testable import AlphaSubCore

/// Seconds read from a file never trap the timecode conversion (security
/// review 2026-12-01, L6): `Int64(_:)` crashes on NaN, infinities and values
/// past its range, and a subtitle file can state any of them.
final class TimecodeNonFiniteTests: XCTestCase {

    func testNaNInfinityAndHugeSecondsDoNotTrap() {
        for seconds in [Double.nan, .infinity, -.infinity, 1e300, -1e300, .greatestFiniteMagnitude] {
            for rounding in [Timecode.FrameRounding.floor, .nearest] {
                let tc = Timecode.fromSeconds(seconds, frameRate: .fps25, rounding: rounding)
                XCTAssertLessThanOrEqual(abs(Double(tc.totalFrames)), Timecode.frameLimit, "\(seconds)")
                _ = tc.milliseconds
                _ = tc.smpteString
            }
            _ = Timecode.framesCovering(seconds, frameRate: .fps24)
            _ = Timecode.framesWithin(seconds, frameRate: .fps24)
        }
        XCTAssertEqual(Timecode.fromSeconds(.nan, frameRate: .fps25).totalFrames, 0)
        XCTAssertEqual(Timecode.fromSeconds(2, frameRate: .fps25).totalFrames, 50, "ordinary times unchanged")
    }
}
