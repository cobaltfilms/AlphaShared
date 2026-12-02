import XCTest
@testable import AlphaSubCore

/// The exact spelling of every DCP timestamp we write. A server refused
/// `2026-08-12T10:08:28Z` and a lab refused `…+02:00`; `+00:00` is the form
/// that answers both, and these tests are what keep it from drifting back.
final class DCPIssueDateTests: XCTestCase {

    private func utc(_ y: Int, _ mo: Int, _ d: Int,
                     _ h: Int, _ mi: Int, _ s: Int) -> Date {
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour, c.minute, c.second) = (y, mo, d, h, mi, s)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: c)!
    }

    // MARK: Writing

    func testTheFormIsUTCWithANumericZeroZone() {
        XCTAssertEqual(DCPIssueDate.string(from: utc(2026, 8, 17, 10, 20, 11)),
                       "2026-08-17T10:20:11+00:00")
    }

    func testNeverTheZDesignator() {
        let s = DCPIssueDate.string(from: utc(2026, 1, 1, 0, 0, 0))
        XCTAssertFalse(s.hasSuffix("Z"), "the Z designator is what the server refused")
        XCTAssertTrue(s.hasSuffix("+00:00"))
    }

    func testNeverFractionalSeconds() {
        // A date carrying sub-second precision must still be written whole:
        // six-digit fractions are what break parsers that cap at three.
        let s = DCPIssueDate.string(from: utc(2026, 8, 17, 10, 20, 11).addingTimeInterval(0.389278))
        XCTAssertEqual(s, "2026-08-17T10:20:11+00:00")
        XCTAssertFalse(s.contains("."))
    }

    /// SMPTE 430-1 packs this string into a fixed-width cipher block and
    /// `ASDCPSigning.mm` hard-checks the length before copying. If the width
    /// drifts, KDM generation fails at the bridge.
    func testTheStringIsAlwaysTwentyFiveCharacters() {
        for date in [utc(2026, 1, 1, 0, 0, 0),
                     utc(2026, 12, 31, 23, 59, 59),
                     utc(999, 1, 2, 3, 4, 5)] {
            XCTAssertEqual(DCPIssueDate.string(from: date).count, 25,
                           "\(DCPIssueDate.string(from: date))")
        }
    }

    func testZeroPaddingOnSingleDigitFields() {
        XCTAssertEqual(DCPIssueDate.string(from: utc(2026, 2, 3, 4, 5, 6)),
                       "2026-02-03T04:05:06+00:00")
    }

    func testTheFormIsIndependentOfTheMachineTimezone() {
        // Built from a fixed UTC calendar, so a workstation in Brussels and
        // one in Los Angeles must stamp the same instant identically.
        let date = utc(2026, 8, 17, 10, 20, 11)
        XCTAssertEqual(DCPIssueDate.string(from: date), "2026-08-17T10:20:11+00:00")
    }

    // MARK: Reading

    func testRoundTrip() {
        let date = utc(2026, 8, 17, 10, 20, 11)
        XCTAssertEqual(DCPIssueDate.parse(DCPIssueDate.string(from: date)), date)
    }

    /// Every shape another tool in the chain writes must read back as the
    /// same instant — this is why the parser is deliberately lenient.
    func testEveryZoneSpellingParsesToTheSameInstant() {
        let expected = utc(2026, 8, 17, 10, 20, 11)
        for value in ["2026-08-17T10:20:11+00:00",   // ours
                      "2026-08-17T10:20:11Z",        // Foundation's default
                      "2026-08-17T12:20:11+02:00",   // Annotation Edit
                      "2026-08-17T12:20:11+0200",    // colon-less offset
                      "2026-08-17T10:20:11"] {       // naive, read as UTC
            XCTAssertEqual(DCPIssueDate.parse(value), expected, value)
        }
    }

    /// The Rouge-gorge shape: six fractional digits and no zone. The old
    /// `ISO8601DateFormatter` path returned nil for exactly this. The fraction
    /// is kept once parsed — we simply never write one back out.
    func testFractionalSecondsParse() throws {
        let whole = utc(2026, 8, 17, 10, 20, 11).timeIntervalSince1970
        for value in ["2026-08-17T10:20:11.389278",
                      "2026-08-17T10:20:11.389Z",
                      "2026-08-17T12:20:11.389278+02:00"] {
            let parsed = try XCTUnwrap(DCPIssueDate.parse(value), value)
            XCTAssertEqual(parsed.timeIntervalSince1970, whole + 0.389, accuracy: 0.001, value)
        }
    }

    /// Whatever the input precision, the value we hand back to a DCP is whole
    /// seconds — the round trip is what normalises a foreign timestamp.
    func testAFractionalTimestampIsRewrittenWithoutItsFraction() throws {
        let parsed = try XCTUnwrap(DCPIssueDate.parse("2026-08-17T12:16:24.389278+02:00"))
        XCTAssertEqual(DCPIssueDate.string(from: parsed), "2026-08-17T10:16:24+00:00")
    }

    func testSurroundingWhitespaceIsTolerated() {
        XCTAssertEqual(DCPIssueDate.parse("\n  2026-08-17T10:20:11+00:00  \n"),
                       utc(2026, 8, 17, 10, 20, 11))
    }

    func testGarbageReturnsNil() {
        for value in ["", "   ", "not a date", "2026-08-17", "17/08/2026 10:20"] {
            XCTAssertNil(DCPIssueDate.parse(value), value)
        }
    }
}
