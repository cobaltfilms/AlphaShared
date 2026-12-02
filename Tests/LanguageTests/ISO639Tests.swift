import XCTest
@testable import AlphaSubLanguage
import AlphaSubCore

final class ISO639Tests: XCTestCase {

    func testEnglishRoundTrip() {
        let entry = ISO639.entry(forISO6391: "en")
        XCTAssertEqual(entry?.iso639_2T, "eng")
        XCTAssertEqual(entry?.iso639_2B, "eng")
        XCTAssertEqual(entry?.bcp47, "en")
    }

    func testFrenchHasDifferent2Tand2B() {
        let entry = ISO639.entry(forISO6391: "fr")
        XCTAssertEqual(entry?.iso639_2T, "fra")
        XCTAssertEqual(entry?.iso639_2B, "fre")
    }

    func testGermanHasDifferent2Tand2B() {
        let entry = ISO639.entry(forISO6391: "de")
        XCTAssertEqual(entry?.iso639_2T, "deu")
        XCTAssertEqual(entry?.iso639_2B, "ger")
    }

    func testChineseHasDifferent2Tand2B() {
        let entry = ISO639.entry(forISO6391: "zh")
        XCTAssertEqual(entry?.iso639_2T, "zho")
        XCTAssertEqual(entry?.iso639_2B, "chi")
    }

    func testCzechSerbianSlovakBcp47Matches6391() {
        // Languages whose 639-2/B differs from 639-1
        XCTAssertEqual(ISO639.bcp47(forISO6392B: "cze"), "cs")
        XCTAssertEqual(ISO639.bcp47(forISO6392B: "scc"), "sr")
        XCTAssertEqual(ISO639.bcp47(forISO6392B: "slo"), "sk")
    }

    func testLookupBy2T() {
        XCTAssertEqual(ISO639.bcp47(forISO6392T: "deu"), "de")
        XCTAssertEqual(ISO639.bcp47(forISO6392T: "fra"), "fr")
    }
}
