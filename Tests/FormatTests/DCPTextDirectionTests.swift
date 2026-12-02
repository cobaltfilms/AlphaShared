import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

// MARK: - ST 428-7 Direction
//
// `Direction="ltr"` was hardcoded in the SMPTE subtitle writer, which is
// silently wrong for Arabic and Hebrew — and this project ships Arabic dialect
// support, so those are real deliveries. Wrong here does not fail validation;
// it just renders the line the wrong way round in the cinema.
//
// Both apps compile this writer, so this covers AlphaSUB and AlphaDCP alike.

final class DCPTextDirectionTests: XCTestCase {

    // MARK: The default is derived from the language

    func testLatinLanguagesAreLeftToRight() {
        for language in ["en", "fr", "de", "nl", "pt", "it", "es", "ja", "zh"] {
            XCTAssertEqual(DCPSMPTEExporter.smpteDirection(for: language, options: ExportOptions?.none), "ltr",
                           "\(language) must be ltr")
        }
    }

    func testArabicAndHebrewAreRightToLeft() {
        for language in ["ar", "he", "fa", "ur", "ps", "ckb", "dv", "sd", "ug", "yi"] {
            XCTAssertEqual(DCPSMPTEExporter.smpteDirection(for: language, options: ExportOptions?.none), "rtl",
                           "\(language) must be rtl")
        }
    }

    /// The ISDCF registry keys Arabic dialects by ISO 639-3 — arq, ary, arz,
    /// aeb — rather than ar-XX, so those tags reach the writer verbatim and
    /// must be recognised on their own, not only via an "ar" prefix.
    func testISO639_3ArabicDialectsAreRightToLeft() {
        for dialect in ["arq", "ary", "arz", "aeb"] {
            XCTAssertEqual(DCPSMPTEExporter.smpteDirection(for: dialect, options: ExportOptions?.none), "rtl",
                           "\(dialect) is an Arabic dialect and must be rtl")
        }
    }

    func testRegionSubtagsDoNotDefeatTheMatch() {
        XCTAssertEqual(DCPSMPTEExporter.smpteDirection(for: "ar-EG", options: ExportOptions?.none), "rtl")
        XCTAssertEqual(DCPSMPTEExporter.smpteDirection(for: "he_IL", options: ExportOptions?.none), "rtl")
        XCTAssertEqual(DCPSMPTEExporter.smpteDirection(for: "en-GB", options: ExportOptions?.none), "ltr")
    }

    func testCaseIsIgnored() {
        XCTAssertEqual(DCPSMPTEExporter.smpteDirection(for: "AR", options: ExportOptions?.none), "rtl")
        XCTAssertEqual(DCPSMPTEExporter.smpteDirection(for: "He-IL", options: ExportOptions?.none), "rtl")
    }

    /// An unknown or empty tag must not guess rtl — ltr is the safe default and
    /// what every existing export already contains.
    func testUnknownLanguageFallsBackToLTR() {
        XCTAssertEqual(DCPSMPTEExporter.smpteDirection(for: "", options: ExportOptions?.none), "ltr")
        XCTAssertEqual(DCPSMPTEExporter.smpteDirection(for: "zxx", options: ExportOptions?.none), "ltr")
    }

    // MARK: An explicit setting wins

    func testExplicitOptionOverridesTheLanguage() {
        var options = ExportOptions()
        options.extra["dcp_text_direction"] = "rtl"
        XCTAssertEqual(DCPSMPTEExporter.smpteDirection(for: "en", options: options), "rtl")

        options.extra["dcp_text_direction"] = "ltr"
        XCTAssertEqual(DCPSMPTEExporter.smpteDirection(for: "ar", options: options), "ltr",
                       "an explicit choice must beat the derivation, not merely tie with it")
    }

    /// A nonsense value must not reach the XML — ST 428-7 has a closed
    /// vocabulary and an invalid Direction is a malformed asset.
    func testGarbageInTheOptionIsIgnored() {
        var options = ExportOptions()
        options.extra["dcp_text_direction"] = "sideways"
        XCTAssertEqual(DCPSMPTEExporter.smpteDirection(for: "ar", options: options), "rtl",
                       "an unusable override falls back to the derivation")
        XCTAssertEqual(DCPSMPTEExporter.smpteDirection(for: "en", options: options), "ltr")
    }

    // MARK: It actually reaches the XML

    func testTheWrittenXMLCarriesTheDirection() throws {
        let cue = Subtitle(startTime: Timecode(totalFrames: 24, frameRate: .fps24),
                           endTime: Timecode(totalFrames: 48, frameRate: .fps24),
                           textBlocks: [TextBlock(segments: [TextSegment(text: "مرحبا")])])
        let track = Track(id: UUID(), name: "AR", language: LanguageCode("ar"), subtitles: [cue])

        let data = try DCPSMPTEExporter.export([track], options: ExportOptions?.none)
        let xml = String(data: data, encoding: .utf8) ?? ""

        XCTAssertTrue(xml.contains("Direction=\"rtl\""),
                      "an Arabic track must be written rtl")
        XCTAssertFalse(xml.contains("Direction=\"ltr\""))
    }

    /// The other half, and the one that protects every existing package: a
    /// Latin track must still be written exactly as before.
    func testALatinTrackIsStillWrittenLTR() throws {
        let cue = Subtitle(startTime: Timecode(totalFrames: 24, frameRate: .fps24),
                           endTime: Timecode(totalFrames: 48, frameRate: .fps24),
                           textBlocks: [TextBlock(segments: [TextSegment(text: "Hello")])])
        let track = Track(id: UUID(), name: "EN", language: LanguageCode("en"), subtitles: [cue])

        let data = try DCPSMPTEExporter.export([track], options: ExportOptions?.none)
        let xml = String(data: data, encoding: .utf8) ?? ""

        XCTAssertTrue(xml.contains("Direction=\"ltr\""))
        XCTAssertFalse(xml.contains("Direction=\"rtl\""))
    }
}
