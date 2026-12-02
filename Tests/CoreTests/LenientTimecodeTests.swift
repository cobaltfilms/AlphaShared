import XCTest
@testable import AlphaSubCore

/// Issue #53: timecode fields should take what people actually type, the way
/// Resolve and Annotation Edit do — digits with no colons, a minus buried
/// inside the string, a trailing dot for "and zeroes after that".
final class LenientTimecodeTests: XCTestCase {

    private func frames(_ s: String, _ rate: FrameRate = .fps25) -> Int64? {
        Timecode.parseLenient(s, frameRate: rate)?.totalFrames
    }

    // MARK: Well-formed input is untouched

    func testStrictFormsKeepTheirMeaning() {
        XCTAssertEqual(frames("00:00:01:06"), 31)
        XCTAssertEqual(frames("00:00:01,240"), 31)
        XCTAssertEqual(frames("1:00:00:00"), 25 * 3600)
    }

    func testDropFrameLabelsStillParse() {
        XCTAssertEqual(Timecode.parseLenient("00:01:00;02", frameRate: .fps29_97_df)?.totalFrames, 1800)
    }

    // MARK: Bare digits fill from the right

    func testBareDigitsAreFrames() {
        XCTAssertEqual(frames("5"), 5)
        XCTAssertEqual(frames("12"), 12)
    }

    func testThreeDigitsAreSecondsAndFrames() {
        XCTAssertEqual(frames("123"), 25 + 23)
    }

    func testFourDigitsAreTenSeconds() {
        XCTAssertEqual(frames("1000"), 25 * 10)
    }

    func testSixDigitsReachMinutes() {
        // 01:23:45 → 1 min 23 s 45 fr, with the 45 frames carrying at 25 fps.
        XCTAssertEqual(frames("012345"), Int64(60 + 23) * 25 + 45)
    }

    func testEightDigitsAreAFullTimecode() {
        XCTAssertEqual(frames("10000000"), Int64(10 * 3600) * 25)
    }

    // MARK: Partial separators

    func testPartialSeparatorsFillFromTheRight() {
        XCTAssertEqual(frames("1:00"), 25)          // one second
        XCTAssertEqual(frames("10:00:00"), 25 * 600) // ten minutes
    }

    func testSingleDigitFieldsAreAccepted() {
        XCTAssertEqual(frames("1:2:3:4"), Int64(3600 + 2 * 60 + 3) * 25 + 4)
    }

    func testSemicolonAndCommaWorkAsSeparators() {
        XCTAssertEqual(frames("00;00;01;06"), 31)
    }

    // MARK: Trailing-dot shorthand

    func testTrailingDotPromotesToSeconds() {
        XCTAssertEqual(frames("1."), 25)
    }

    func testTwoTrailingDotsPromoteToMinutes() {
        XCTAssertEqual(frames("1.."), 25 * 60)
    }

    func testThreeTrailingDotsPromoteToHours() {
        XCTAssertEqual(frames("1..."), 25 * 3600)
    }

    // MARK: Signs

    func testLeadingMinusIsNegative() {
        XCTAssertEqual(frames("-00:00:01:00"), -25)
    }

    func testMinusInsideTheStringIsNegative() {
        // The form the issue asks for: 00:00:-1:00 means minus one second.
        XCTAssertEqual(frames("00:00:-1:00"), -25)
    }

    func testMinusInsideShorthandIsNegative() {
        XCTAssertEqual(frames("-100"), -25)
    }

    func testLeadingPlusIsPositive() {
        XCTAssertEqual(frames("+100"), 25)
    }

    // MARK: Overflow carries

    func testOverflowingFramesCarryIntoSeconds() {
        XCTAssertEqual(frames("00:00:00:30"), 30)          // 30 frames @25 = 1 s 5 fr
        XCTAssertEqual(frames("00:00:00:30")! / 25, 1)
    }

    func testOverflowingSecondsCarryIntoMinutes() {
        XCTAssertEqual(Timecode.parseLenient("00:00:90:00", frameRate: .fps25)?.smpteString,
                       "00:01:30:00")
    }

    // MARK: Rejection

    func testWhitespaceIsTolerated() {
        XCTAssertEqual(frames("  1000  "), 250)
    }

    func testGarbageIsRejected() {
        XCTAssertNil(frames(""))
        XCTAssertNil(frames("abc"))
        XCTAssertNil(frames("12:34:56:78:90"))
        XCTAssertNil(frames("123456789"))
        XCTAssertNil(frames("1:2:x"))
    }
}
