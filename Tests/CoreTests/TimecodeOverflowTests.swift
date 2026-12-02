import XCTest
@testable import AlphaSubCore

/// Timecode components and frame counts read from a file never trap
/// (security review 2026-12-02, L-1). An hours field of Int.max overflowed
/// `h * 3600` in every text importer that builds a label, and a project file
/// can state any frame count.
final class TimecodeOverflowTests: XCTestCase {

    private let limit = Int64(Timecode.frameLimit)

    func testHugeLabelComponentsAreClampedNotTrapped() {
        let huge = [Int.max, Int.min, 9_223_372_036_854_775_807 / 3600 + 1, 1_000_000_000_001, -1_000_000_000_001]
        for rate in [FrameRate.fps24, .fps25, .fps29_97_df, .fps59_94_df] {
            for v in huge {
                for tc in [Timecode(h: v, m: 0, s: 0, f: 0, frameRate: rate),
                           Timecode(h: 0, m: v, s: 0, f: 0, frameRate: rate),
                           Timecode(h: 0, m: 0, s: v, f: 0, frameRate: rate),
                           Timecode(h: 0, m: 0, s: 0, f: v, frameRate: rate),
                           Timecode(h: v, m: v, s: v, f: v, frameRate: rate)] {
                    XCTAssertLessThanOrEqual(abs(tc.totalFrames), limit, "\(v) at \(rate)")
                    _ = tc.milliseconds
                    _ = tc.smpteString
                    _ = tc + tc
                }
            }
        }
    }

    func testRealLabelsAreUnchanged() {
        XCTAssertEqual(Timecode(h: 1, m: 0, s: 0, f: 0, frameRate: .fps25).totalFrames, 90_000)
        XCTAssertEqual(Timecode(h: 10, m: 0, s: 0, f: 12, frameRate: .fps24).totalFrames, 864_012)
        // Drop frame: ten minutes at 29.97 DF is 17 982 frames, and a label
        // that does not exist snaps forward.
        XCTAssertEqual(Timecode(h: 0, m: 10, s: 0, f: 0, frameRate: .fps29_97_df).totalFrames, 17_982)
        XCTAssertEqual(Timecode(h: 0, m: 1, s: 0, f: 0, frameRate: .fps29_97_df).totalFrames, 1_800)
        XCTAssertEqual(Timecode(h: 99, m: 59, s: 59, f: 24, frameRate: .fps25).smpteString, "99:59:59:24")
        XCTAssertEqual(Timecode.clockSeconds(h: 1, m: 2, s: 3), 3723)
    }

    /// The lenient parser takes what a person types; nineteen-digit fields
    /// are not a timecode.
    func testLenientParseRefusesFieldsThatWouldOverflow() {
        XCTAssertNil(Timecode.parseLenient("9223372036854775807:00:00:00", frameRate: .fps25))
        XCTAssertNil(Timecode.parseLenient("00:00:9999999999999999:00", frameRate: .fps25))
        XCTAssertEqual(Timecode.parseLenient("00:00:90:00", frameRate: .fps25)?.totalFrames, 2_250)
    }

    /// A project file states frame counts directly.
    func testDecodedFrameCountsAreClamped() throws {
        let json = Data(#"{"totalFrames": 9223372036854775807, "frameRate": "25"}"#.utf8)
        let tc = try JSONDecoder().decode(Timecode.self, from: json)
        XCTAssertEqual(tc.totalFrames, limit)
        _ = tc + tc
        _ = tc - Timecode(totalFrames: -limit, frameRate: .fps25)

        let ordinary = Timecode(totalFrames: 123_456, frameRate: .fps29_97_df)
        let roundTrip = try JSONDecoder().decode(Timecode.self, from: JSONEncoder().encode(ordinary))
        XCTAssertEqual(roundTrip, ordinary)
    }
}
