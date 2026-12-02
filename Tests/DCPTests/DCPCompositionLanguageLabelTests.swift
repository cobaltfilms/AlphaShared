import XCTest
@testable import AlphaSubDCPRead

/// The badge a CPL wears in the reel editor. It reads as a claim about the
/// film, so what it may and may not say matters.
final class DCPCompositionLanguageLabelTests: XCTestCase {

    private func composition(title: String, subtitleLanguage: String?) -> DCPComposition {
        var subtitle: DCPAssetRef?
        if let subtitleLanguage {
            subtitle = DCPAssetRef(kind: .subtitle, editRateNum: 24,
                                   intrinsicDuration: 240, duration: 240,
                                   language: subtitleLanguage)
        }
        return DCPComposition(standard: .smpte, title: title,
                              editRateNum: 24, editRateDen: 1,
                              reels: [DCPReel(uuid: UUID(), subtitle: subtitle)])
    }

    /// The pair, when the package name states the audio language.
    func testItShowsBothHalvesWhenBothAreKnown() {
        let c = composition(title: "MyFilm_FTR_S_EN-FR_INT_51_2K_20260101_STU_SMPTE_OV",
                            subtitleLanguage: "fr")
        XCTAssertEqual(c.audioDCNC, "EN")
        XCTAssertEqual(c.languageLabel { _ in nil }, "EN-FR")
    }

    /// "EN-XX" is a real and different statement: English audio, no subtitles.
    func testNoSubtitlesReadsAsXXAgainstAKnownAudioLanguage() {
        let c = composition(title: "MyFilm_FTR_S_EN-XX_INT_51_2K_20260101_STU_SMPTE_OV",
                            subtitleLanguage: nil)
        XCTAssertEqual(c.languageLabel { _ in nil }, "EN-XX")
    }

    /// An unnamed composition must show the subtitle half ALONE rather than
    /// inventing an audio language. "XX" in the audio position means "no
    /// dialogue" — a claim — and not knowing is not that claim.
    func testAnUnnamedCompositionDoesNotInventAnAudioLanguage() {
        let c = composition(title: "", subtitleLanguage: "fr")
        XCTAssertNil(c.audioDCNC)
        XCTAssertEqual(c.languageLabel { _ in nil }, "FR")

        let untitled = composition(title: "Untitled CPL", subtitleLanguage: "nl")
        XCTAssertNil(untitled.audioDCNC)
        XCTAssertEqual(untitled.languageLabel { _ in nil }, "NL")
    }

    /// The subtitle half still comes from `subtitleDCNC`, so an explicit
    /// choice in the reel editor keeps beating what the reels carry.
    func testTheSubtitleHalfStillHonoursAnExplicitChoice() {
        var c = composition(title: "MyFilm_FTR_S_EN-FR_INT_51_2K_20260101_STU_SMPTE_OV",
                            subtitleLanguage: "fr")
        c.language = "DE"
        XCTAssertEqual(c.languageLabel { _ in nil }, "EN-DE")
    }
}
