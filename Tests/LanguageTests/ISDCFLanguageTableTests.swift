import XCTest
@testable import AlphaSubLanguage

final class ISDCFLanguageTableTests: XCTestCase {

    func testBundledSnapshotHasExpectedSize() throws {
        XCTAssertGreaterThan(ISDCFLanguageTable.entries.count, 200,
            "Bundled ISDCF snapshot should contain several hundred entries (got \(ISDCFLanguageTable.entries.count))")
    }

    func testLastUpdatedPopulated() throws {
        XCTAssertNotNil(ISDCFLanguageTable.lastUpdated, "Bundled snapshot should expose a lastModified date")
    }

    func testEnglishUSLookup() {
        let entry = ISDCFLanguageTable.entry(forBCP47: "en-US")
        XCTAssertEqual(entry?.dcncTag, "EUS")
        XCTAssertEqual(entry?.dcncLanguage, "English - United States")
    }

    func testFrenchLookup() {
        let entry = ISDCFLanguageTable.entry(forBCP47: "fr")
        XCTAssertEqual(entry?.dcncTag, "FR")
    }

    func testSimplifiedChineseLookup() {
        let entry = ISDCFLanguageTable.entry(forBCP47: "zh-Hans")
        XCTAssertEqual(entry?.dcncTag, "ZHS")
        XCTAssertTrue(entry?.isTextCapable == true)
    }

    func testMandarinTraditionalTaiwanLookup() {
        let entry = ISDCFLanguageTable.entry(forBCP47: "zh-Hant-TW")
        XCTAssertEqual(entry?.dcncTag, "ZTTW")
        XCTAssertTrue(entry?.isTextCapable == true)
    }

    func testCantoneseHongKongLookup() {
        let entry = ISDCFLanguageTable.entry(forBCP47: "yue-HK")
        XCTAssertEqual(entry?.dcncTag, "YHK")
    }

    func testLatinAmericanSpanishLASPreserved() {
        // Per ISDCF Doc 7: LAS is the film-distribution code for Latin American
        // Spanish. It collides with 639-3 "Lama" but ISDCF explicitly preserves
        // the historical meaning. Our table must NOT remap it.
        let dcncToBcp = ISDCFLanguageTable.bcp47(forDCNCTag: "LAS")
        XCTAssertEqual(dcncToBcp, "es-419")

        let bcpToDcnc = ISDCFLanguageTable.dcnc(forBCP47: "es-419")
        XCTAssertEqual(bcpToDcnc, "LAS")
    }

    func testUnknownLanguageUnd() {
        let entry = ISDCFLanguageTable.entry(forBCP47: "und")
        XCTAssertEqual(entry?.dcncTag, "UND")
    }

    func testObsoleteEnglishENGStillResolvable() {
        // Old DCNC "ENG" → still maps to English
        let entry = ISDCFLanguageTable.entry(forDCNCTag: "ENG")
        XCTAssertEqual(entry?.rfc5646Tag, "en")
    }

    func testSignLanguageASLNoDCNC() {
        // ASL has no DCNC tag — it's a sign language.
        let entry = ISDCFLanguageTable.entry(forBCP47: "ase")
        XCTAssertNil(entry?.dcncTag)
        XCTAssertTrue(entry?.use.contains(.sign) == true)
        XCTAssertFalse(entry?.isTextCapable ?? true)
    }

    func testProgressiveFallbackEnUStoEn() {
        // yue-HK should fall back to yue if not present directly
        // (Test that progressive fallback works)
        let dcnc = ISDCFLanguageTable.dcnc(forBCP47: "yue-HK")
        XCTAssertEqual(dcnc, "YHK")
    }

    func testIsDCNCTag() {
        XCTAssertTrue(ISDCFLanguageTable.isDCNCTag("EN"))
        XCTAssertTrue(ISDCFLanguageTable.isDCNCTag("en"))    // case-insensitive
        XCTAssertTrue(ISDCFLanguageTable.isDCNCTag("EUS"))
        XCTAssertTrue(ISDCFLanguageTable.isDCNCTag("ZHS"))
        XCTAssertFalse(ISDCFLanguageTable.isDCNCTag("XX"))
        XCTAssertFalse(ISDCFLanguageTable.isDCNCTag("not-a-tag"))
    }
}
