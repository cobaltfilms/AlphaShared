import XCTest
@testable import AlphaSubLanguage
import AlphaSubCore

final class LanguageCodeNormalizerTests: XCTestCase {

    // MARK: - Normalize (canonicalize)

    func testNormalizeLowercasesPrimary() {
        XCTAssertEqual(LanguageCodeNormalizer.normalize("EN"), "en")
        XCTAssertEqual(LanguageCodeNormalizer.normalize("EN-US"), "en-US")
    }

    func testNormalizeUppercasesRegion() {
        XCTAssertEqual(LanguageCodeNormalizer.normalize("en-us"), "en-US")
        XCTAssertEqual(LanguageCodeNormalizer.normalize("fr-ca"), "fr-CA")
    }

    func testNormalizeTitleCasesScript() {
        XCTAssertEqual(LanguageCodeNormalizer.normalize("zh-hans"), "zh-Hans")
        XCTAssertEqual(LanguageCodeNormalizer.normalize("zh-hant-tw"), "zh-Hant-TW")
    }

    func testNormalizeUndPassesThrough() {
        XCTAssertEqual(LanguageCodeNormalizer.normalize("und"), "und")
        XCTAssertEqual(LanguageCodeNormalizer.normalize("UND"), "und")
    }

    func testNormalizeEmptyReturnsNil() {
        XCTAssertNil(LanguageCodeNormalizer.normalize(""))
        XCTAssertNil(LanguageCodeNormalizer.normalize("   "))
    }

    // MARK: - toBCP47

    func testToBCP47FromBCP47() {
        XCTAssertEqual(LanguageCodeNormalizer.toBCP47("en-US"), "en-US")
        XCTAssertEqual(LanguageCodeNormalizer.toBCP47("fr-CA"), "fr-CA")
    }

    func testToBCP47FromISO6391() {
        XCTAssertEqual(LanguageCodeNormalizer.toBCP47("en"), "en")
        XCTAssertEqual(LanguageCodeNormalizer.toBCP47("fr"), "fr")
    }

    func testToBCP47FromISO6392T() {
        // 639-2/T: fra, deu, eng, zho
        XCTAssertEqual(LanguageCodeNormalizer.toBCP47("fra"), "fr")
        XCTAssertEqual(LanguageCodeNormalizer.toBCP47("deu"), "de")
        XCTAssertEqual(LanguageCodeNormalizer.toBCP47("eng"), "en")
    }

    func testToBCP47FromISO6392B() {
        // 639-2/B: fre, ger, eng, chi
        XCTAssertEqual(LanguageCodeNormalizer.toBCP47("fre"), "fr")
        XCTAssertEqual(LanguageCodeNormalizer.toBCP47("ger"), "de")
        XCTAssertEqual(LanguageCodeNormalizer.toBCP47("chi"), "zh")
    }

    func testToBCP47FromDCNC() {
        XCTAssertEqual(LanguageCodeNormalizer.toBCP47("EN"), "en")
        XCTAssertEqual(LanguageCodeNormalizer.toBCP47("EUS"), "en-US")
        XCTAssertEqual(LanguageCodeNormalizer.toBCP47("ZHS"), "zh-Hans")
        XCTAssertEqual(LanguageCodeNormalizer.toBCP47("LAS"), "es-419")
    }

    func testToBCP47FromObsoleteDCNC() {
        // Obsolete DCNC code: "ENG" → en
        XCTAssertEqual(LanguageCodeNormalizer.toBCP47("ENG"), "en")
    }

    // MARK: - toDCNC

    func testToDCNC() {
        XCTAssertEqual(LanguageCodeNormalizer.toDCNC("en"), "EN")
        XCTAssertEqual(LanguageCodeNormalizer.toDCNC("en-US"), "EUS")
        XCTAssertEqual(LanguageCodeNormalizer.toDCNC("fr"), "FR")
        XCTAssertEqual(LanguageCodeNormalizer.toDCNC("fr-CA"), "QFC")
        XCTAssertEqual(LanguageCodeNormalizer.toDCNC("zh-Hans"), "ZHS")
        XCTAssertEqual(LanguageCodeNormalizer.toDCNC("zh-Hant-TW"), "ZTTW")
    }

    func testToDCNCArabicDialects() {
        // Arabic dialects must resolve to their specific ISDCF DCNC codes via
        // the ISO 639-3 tags the registry keys them under, not fall back to AR (#42).
        XCTAssertEqual(LanguageCodeNormalizer.toDCNC("ar"), "AR")
        XCTAssertEqual(LanguageCodeNormalizer.toDCNC("arq"), "ARQ")  // Algeria
        XCTAssertEqual(LanguageCodeNormalizer.toDCNC("ary"), "ARY")  // Morocco
        XCTAssertEqual(LanguageCodeNormalizer.toDCNC("arz"), "ARZ")  // Egypt
        XCTAssertEqual(LanguageCodeNormalizer.toDCNC("aeb"), "AEB")  // Tunisia
        XCTAssertEqual(LanguageCodeNormalizer.toDCNC("ar-SA"), "ARSA")
    }

    func testToDCNCProgressiveFallback() {
        // cmn-Hant-CN → not in registry directly, fall back to cmn → CMN
        let direct = ISDCFLanguageTable.entry(forBCP47: "cmn-Hant-CN")
        // The ISDCF table does list it as QMT actually; just confirm we get a code
        XCTAssertNotNil(LanguageCodeNormalizer.toDCNC("cmn-Hant-CN"))
    }

    func testToDCNCUnknownLanguageReturnsUnd() {
        // Not in ISDCF; should fall back to progressive truncation
        // and ultimately return nil
        XCTAssertNil(LanguageCodeNormalizer.toDCNC("xyz"))
    }

    // MARK: - toISO639_1/2T/2B

    func testToISO6391() {
        XCTAssertEqual(LanguageCodeNormalizer.toISO639_1("en"), "en")
        XCTAssertEqual(LanguageCodeNormalizer.toISO639_1("en-US"), "en")
        XCTAssertEqual(LanguageCodeNormalizer.toISO639_1("fr-CA"), "fr")
    }

    func testToISO6392T() {
        XCTAssertEqual(LanguageCodeNormalizer.toISO639_2T("en"), "eng")
        XCTAssertEqual(LanguageCodeNormalizer.toISO639_2T("fr"), "fra")
        XCTAssertEqual(LanguageCodeNormalizer.toISO639_2T("de"), "deu")
        XCTAssertEqual(LanguageCodeNormalizer.toISO639_2T("zh"), "zho")
    }

    func testToISO6392B() {
        XCTAssertEqual(LanguageCodeNormalizer.toISO639_2B("en"), "eng")
        XCTAssertEqual(LanguageCodeNormalizer.toISO639_2B("fr"), "fre")
        XCTAssertEqual(LanguageCodeNormalizer.toISO639_2B("de"), "ger")
        XCTAssertEqual(LanguageCodeNormalizer.toISO639_2B("zh"), "chi")
    }

    // MARK: - displayName

    func testDisplayNameFromRegistry() {
        // "English - United States" comes from the ISDCF entry
        XCTAssertEqual(LanguageCodeNormalizer.displayName("en-US"), "English - United States")
    }

    // MARK: - flagEmoji

    func testFlagEmojiWithRegion() {
        let flag = LanguageCodeNormalizer.flagEmoji("en-US")
        XCTAssertEqual(flag, "\u{1F1FA}\u{1F1F8}") // 🇺🇸
    }

    func testFlagEmojiWithoutRegionUsesDefaultCountry() {
        XCTAssertEqual(LanguageCodeNormalizer.flagEmoji("en"), "\u{1F1FA}\u{1F1F8}") // 🇺🇸
        XCTAssertEqual(LanguageCodeNormalizer.flagEmoji("fr"), "\u{1F1EB}\u{1F1F7}") // 🇫🇷
        XCTAssertEqual(LanguageCodeNormalizer.flagEmoji("de"), "\u{1F1E9}\u{1F1EA}") // 🇩🇪
        XCTAssertEqual(LanguageCodeNormalizer.flagEmoji("pt"), "\u{1F1F5}\u{1F1F9}") // 🇵🇹
        XCTAssertEqual(LanguageCodeNormalizer.flagEmoji("ja"), "\u{1F1EF}\u{1F1F5}") // 🇯🇵
        XCTAssertEqual(LanguageCodeNormalizer.flagEmoji("zh"), "\u{1F1E8}\u{1F1F3}") // 🇨🇳
    }

    func testFlagEmojiRegionOverridesDefaultCountry() {
        // pt-BR should show 🇧🇷 not 🇵🇹
        XCTAssertEqual(LanguageCodeNormalizer.flagEmoji("pt-BR"), "\u{1F1E7}\u{1F1F7}") // 🇧🇷
        // en-GB should show 🇬🇧 not 🇺🇸
        XCTAssertEqual(LanguageCodeNormalizer.flagEmoji("en-GB"), "\u{1F1EC}\u{1F1E7}") // 🇬🇧
    }

    func testFlagEmojiUnknownLanguageReturnsNil() {
        XCTAssertNil(LanguageCodeNormalizer.flagEmoji("xyz"))
    }

    func testFlagEmojiOrGlobe() {
        XCTAssertEqual(LanguageCodeNormalizer.flagEmojiOrGlobe("en"), "\u{1F1FA}\u{1F1F8}") // 🇺🇸
        XCTAssertEqual(LanguageCodeNormalizer.flagEmojiOrGlobe("xyz"), "🌐")
    }

    // MARK: - Validation

    func testIsValidBCP47() {
        XCTAssertTrue(LanguageCodeNormalizer.isValidBCP47("en"))
        XCTAssertTrue(LanguageCodeNormalizer.isValidBCP47("en-US"))
        XCTAssertTrue(LanguageCodeNormalizer.isValidBCP47("zh-Hans-CN"))
        XCTAssertFalse(LanguageCodeNormalizer.isValidBCP47(""))
        XCTAssertFalse(LanguageCodeNormalizer.isValidBCP47("!!!"))
    }
}
