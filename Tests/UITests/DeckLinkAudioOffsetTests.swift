import XCTest
@testable import AlphaSubUI

final class DeckLinkAudioOffsetTests: XCTestCase {

    func testReadsWhatAnOperatorTypes() {
        XCTAssertEqual(DeckLinkAudioOffset.parse("37"), 37)
        XCTAssertEqual(DeckLinkAudioOffset.parse(" +37 "), 37)
        XCTAssertEqual(DeckLinkAudioOffset.parse("-20"), -20)
        XCTAssertEqual(DeckLinkAudioOffset.parse("\u{2212}20"), -20)
        XCTAssertEqual(DeckLinkAudioOffset.parse("37 ms"), 37)
        XCTAssertEqual(DeckLinkAudioOffset.parse("37ms"), 37)
        XCTAssertEqual(DeckLinkAudioOffset.parse("0"), 0)
    }

    func testRefusesWhatIsNotAWholeNumberOfMilliseconds() {
        XCTAssertNil(DeckLinkAudioOffset.parse(""))
        XCTAssertNil(DeckLinkAudioOffset.parse("ms"))
        XCTAssertNil(DeckLinkAudioOffset.parse("37.5"))
        XCTAssertNil(DeckLinkAudioOffset.parse("abc"))
        XCTAssertNil(DeckLinkAudioOffset.parse("+-3"))
    }

    /// The card's trim and the Mac's delay line are both one second long.
    func testBoundsAreTheSharedEnginesOneSecond() {
        XCTAssertEqual(DeckLinkAudioOffset.clamped(1500, embedded: true), 1000)
        XCTAssertEqual(DeckLinkAudioOffset.clamped(-1500, embedded: true), -1000)
        XCTAssertEqual(DeckLinkAudioOffset.clamped(-37, embedded: true), -37)
        XCTAssertEqual(DeckLinkAudioOffset.clamped(1500, embedded: false), 1000)
    }

    /// The Mac's own output can be held back, never brought forward.
    func testTheMacsOutputIsNeverAdvanced() {
        XCTAssertEqual(DeckLinkAudioOffset.clamped(-37, embedded: false), 0)
        XCTAssertEqual(DeckLinkAudioOffset.clamped(37, embedded: false), 37)
    }
}

extension DeckLinkAudioOffsetTests {
    /// The menu's round values never ask for what the path cannot do.
    func testTheListedValuesAreWithinTheirPath() {
        for embedded in [true, false] {
            for ms in DeckLinkAudioOffset.choices(embedded: embedded) {
                XCTAssertTrue(DeckLinkAudioOffset.range(embedded: embedded).contains(ms), "\(ms) embedded=\(embedded)")
            }
        }
        XCTAssertFalse(DeckLinkAudioOffset.choices(embedded: false).contains { $0 < 0 })
    }
}
