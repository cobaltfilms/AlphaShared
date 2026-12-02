import XCTest
@testable import AlphaSubLanguage
import AlphaSubCore

final class LanguageDetectorTests: XCTestCase {

    let detector = LanguageDetector()

    func testDetectFrench() {
        let result = detector.detect("Bonjour, je m'appelle Paul et je suis français.")
        XCTAssertTrue(result.bcp47.hasPrefix("fr"), "Expected fr*, got \(result.bcp47)")
        XCTAssertGreaterThan(result.confidence, 0.5)
    }

    func testDetectJapanese() {
        let result = detector.detect("こんにちは世界、これは日本語のテストです。")
        XCTAssertTrue(result.bcp47.hasPrefix("ja"), "Expected ja*, got \(result.bcp47)")
    }

    func testDetectEnglish() {
        let result = detector.detect("The quick brown fox jumps over the lazy dog. This is a sample of English text.")
        XCTAssertEqual(result.bcp47, "en")
        XCTAssertGreaterThan(result.confidence, 0.8)
    }

    func testDetectSpanish() {
        let result = detector.detect("Hola, ¿cómo estás? Esta es una prueba de detección de idioma en español.")
        XCTAssertTrue(result.bcp47.hasPrefix("es"), "Expected es*, got \(result.bcp47)")
    }

    func testDetectGerman() {
        let result = detector.detect("Guten Tag, das ist ein Test der Spracherkennung auf Deutsch.")
        XCTAssertTrue(result.bcp47.hasPrefix("de"), "Expected de*, got \(result.bcp47)")
    }

    func testDetectRussian() {
        let result = detector.detect("Привет, это тест распознавания русского языка.")
        XCTAssertTrue(result.bcp47.hasPrefix("ru"), "Expected ru*, got \(result.bcp47)")
    }

    func testDetectEmptyReturnsUndetermined() {
        let result = detector.detect("")
        XCTAssertTrue(result.isUndetermined)
    }

    func testDetectTrackLanguageFromSubtitles() {
        let sub1 = Subtitle(
            startTime: Timecode(totalFrames: 0, frameRate: .fps25),
            endTime: Timecode(totalFrames: 25, frameRate: .fps25),
            textBlocks: [TextBlock(plainText: "Bonjour à tous")]
        )
        let sub2 = Subtitle(
            startTime: Timecode(totalFrames: 25, frameRate: .fps25),
            endTime: Timecode(totalFrames: 50, frameRate: .fps25),
            textBlocks: [TextBlock(plainText: "Comment allez-vous aujourd'hui")]
        )
        let result = detector.detectTrackLanguage(in: [sub1, sub2])
        XCTAssertNotNil(result)
        XCTAssertTrue(result?.bcp47.hasPrefix("fr") == true, "Expected fr*, got \(result?.bcp47 ?? "nil")")
    }

    func testDetectTrackLanguageEmptyReturnsNil() {
        let empty = Subtitle(
            startTime: Timecode(totalFrames: 0, frameRate: .fps25),
            endTime: Timecode(totalFrames: 25, frameRate: .fps25),
            textBlocks: [TextBlock(plainText: "")]
        )
        let result = detector.detectTrackLanguage(in: [empty])
        XCTAssertNil(result)
    }

    func testDetectScript() {
        let script = detector.detectScript("Привет мир")
        XCTAssertEqual(script, .cyrillic)
    }
}
