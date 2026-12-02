import XCTest
@testable import AlphaSubLanguage

final class WritingScriptTests: XCTestCase {

    func testLatin() {
        XCTAssertEqual(WritingScript.detect(in: "Hello world"), .latin)
    }

    func testCyrillic() {
        XCTAssertEqual(WritingScript.detect(in: "Привет мир"), .cyrillic)
    }

    func testArabic() {
        XCTAssertEqual(WritingScript.detect(in: "مرحبا بالعالم"), .arabic)
    }

    func testHebrew() {
        XCTAssertEqual(WritingScript.detect(in: "שלום עולם"), .hebrew)
    }

    func testHiragana() {
        XCTAssertEqual(WritingScript.detect(in: "こんにちは世界"), .kana)
    }

    func testKatakana() {
        XCTAssertEqual(WritingScript.detect(in: "カタカナ"), .kana)
    }

    func testKoreanHangul() {
        XCTAssertEqual(WritingScript.detect(in: "안녕하세요 세계"), .hangul)
    }

    func testHanChinese() {
        // Pure CJK ideographs: detected as hanSimplified
        XCTAssertEqual(WritingScript.detect(in: "你好世界"), .hanSimplified)
    }

    func testGreek() {
        XCTAssertEqual(WritingScript.detect(in: "Γειά σου Κόσμε"), .greek)
    }

    func testThai() {
        XCTAssertEqual(WritingScript.detect(in: "สวัสดีชาวโลก"), .thai)
    }

    func testDevanagari() {
        XCTAssertEqual(WritingScript.detect(in: "नमस्ते दुनिया"), .devanagari)
    }

    func testIsRTL() {
        XCTAssertTrue(WritingScript.arabic.isRTL)
        XCTAssertTrue(WritingScript.hebrew.isRTL)
        XCTAssertFalse(WritingScript.latin.isRTL)
        XCTAssertFalse(WritingScript.cyrillic.isRTL)
    }

    func testLocaleScriptCode() {
        XCTAssertEqual(WritingScript.latin.localeScriptCode, "Latn")
        XCTAssertEqual(WritingScript.cyrillic.localeScriptCode, "Cyrl")
        XCTAssertEqual(WritingScript.arabic.localeScriptCode, "Arab")
        XCTAssertEqual(WritingScript.hanSimplified.localeScriptCode, "Hans")
        XCTAssertEqual(WritingScript.hanTraditional.localeScriptCode, "Hant")
    }

    func testEmptyString() {
        XCTAssertEqual(WritingScript.detect(in: ""), .latin)
    }
}
