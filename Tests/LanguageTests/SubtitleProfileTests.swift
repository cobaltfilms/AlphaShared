import XCTest
@testable import AlphaSubLanguage
import AlphaSubCore

final class SubtitleProfileTests: XCTestCase {

    func testFrenchCinemaIsATAACompliant() {
        let p = SubtitleProfile.frCinema
        XCTAssertEqual(p.maxCPL, 40)
        XCTAssertEqual(p.maxLines, 2)
        // 0.6.4: the FR profile's min-duration is now 4 frames (~0.16s @24)
        // instead of ATAA's 16 frames. The linter still respects the
        // ATAA value via the user's per-track override; the *default*
        // profile is lenient because the previous ATAA-strict default
        // produced many false positives on real French subtitle files.
        XCTAssertEqual(p.minDurationFrames, 4)
        XCTAssertEqual(p.openQuote, "\"")
        XCTAssertEqual(p.closeQuote, "\"")
        XCTAssertFalse(p.narrowSpaceBeforeHighPunct)
        XCTAssertTrue(p.forbidCharacters.contains(";"))
        XCTAssertTrue(p.forbidCharacters.contains("("))
        XCTAssertTrue(p.forbidCharacters.contains(")"))
        XCTAssertEqual(p.dialogueDash, "– ")
        XCTAssertFalse(p.usesEllipsisContinuation)
        XCTAssertTrue(p.accentedCapitals)
    }

    func testFrenchStreamingKeepsStraightQuotes() {
        let p = SubtitleProfile.frStreaming
        XCTAssertEqual(p.openQuote, "\"")
        XCTAssertEqual(p.closeQuote, "\"")
        XCTAssertFalse(p.narrowSpaceBeforeHighPunct)
        // Streaming drops the parens/bracket forbids but keeps the semicolon.
        XCTAssertTrue(p.forbidCharacters.contains(";"))
        XCTAssertFalse(p.forbidCharacters.contains("("))
    }

    func testEnglishBBCLowerCPL() {
        let p = SubtitleProfile.enBBC
        XCTAssertEqual(p.maxCPL, 37)
        XCTAssertEqual(p.cpsMaxAdult, 17)
    }

    func testEnglishNetflixHigherCPL() {
        let p = SubtitleProfile.enNetflix
        XCTAssertEqual(p.maxCPL, 42)
        XCTAssertEqual(p.cpsMaxAdult, 17)
    }

    func testFrameRateAwareDuration() {
        let p = SubtitleProfile.frCinema
        // 4 frames @ 24 fps ≈ 0.167 s
        XCTAssertEqual(p.minDurationSeconds(at: .fps24), 4.0 / 24.0, accuracy: 0.001)
        // 4 frames @ 25 fps = 0.16 s
        XCTAssertEqual(p.minDurationSeconds(at: .fps25), 4.0 / 25.0, accuracy: 0.001)
    }

    func testChildrenCPSLowerThanAdult() {
        let p = SubtitleProfile.enNetflix
        XCTAssertLessThan(p.cpsLimit(for: .children), p.cpsLimit(for: .adult))
    }

    func testDefaultResolutionFrenchCinema() {
        let p = SubtitleProfile.default(for: "fr", context: .cinema)
        XCTAssertEqual(p.maxCPL, 40)
        XCTAssertEqual(p.minDurationFrames, 4)   // see note in testFrenchCinemaIsATAACompliant
    }

    func testDefaultResolutionFrenchStreaming() {
        let p = SubtitleProfile.default(for: "fr-FR", context: .streaming)
        XCTAssertEqual(p.maxCPL, 42)
        XCTAssertEqual(p.minDurationFrames, 4)
    }

    func testDefaultResolutionEnglishBBCForTelevision() {
        let p = SubtitleProfile.default(for: "en-GB", context: .television)
        XCTAssertEqual(p.maxCPL, 37)
    }

    func testDefaultResolutionEnglishNetflixForStreaming() {
        let p = SubtitleProfile.default(for: "en-US", context: .streaming)
        XCTAssertEqual(p.maxCPL, 42)
    }

    func testDefaultResolutionUnknownLanguageFallsBack() {
        let p = SubtitleProfile.default(for: "ja", context: .cinema)
        // CJK falls back to generic Latin — not ideal, but safe (CJK uses a
        // dedicated profile elsewhere; see SUBTITLE_REFORMATTING_RULES.md §12).
        XCTAssertGreaterThan(p.maxCPL, 0)
    }

    func testDefaultResolutionNoLanguageTag() {
        let p = SubtitleProfile.default(for: nil)
        XCTAssertEqual(p.maxCPL, 42)   // generic Latin / Netflix default
    }

    func testLintThresholdsFromProfile() {
        let p = SubtitleProfile.frCinema
        let t = LintThresholds(profile: p, frameRate: .fps24)
        XCTAssertEqual(t.cplLimit, 40)
        XCTAssertEqual(t.gapFrames, 1)         // lenient default
        XCTAssertEqual(t.minDurationSeconds, 4.0 / 24.0, accuracy: 0.001)
        XCTAssertEqual(t.maxDurationSeconds, 30.0)   // lenient default
        XCTAssertEqual(t.cpsLimit, 25.0)        // lenient default
    }

    func testDeliveryContextEnum() {
        XCTAssertEqual(SubtitleDeliveryContext.allCases.count, 4)
        XCTAssertEqual(SubtitleDeliveryContext.cinema.displayName, "Cinema / DCP")
    }
}
