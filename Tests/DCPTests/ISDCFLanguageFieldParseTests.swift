import XCTest
@testable import AlphaSubDCPNaming

// MARK: - The language field, in every form the convention allows
//
// The parser took any digit-free field of two 2–4 letter halves as the
// language field, and only that form. A name whose language field was in
// another valid form (`EN-EN-CCAP`, `FR-EN-NL`, `EN-FR+NL`) or absent had its
// territory-rating field (`US-PG`, `BE-AL`) read as the language, and the
// territory was lost. Every code must now be a registry language code.

final class ISDCFLanguageFieldParseTests: XCTestCase {

    private struct Case {
        let name: String
        let languageField: String?
        let audio: String?
        let subtitle: String?
        let codes: [String]
        let captions: String?
        let territory: String?
        let rating: String?
    }

    private static let cases: [Case] = [
        Case(name: "AQuietSea_FTR_F_EN-FR_BE-AL_51_2K_XYZ_20260726_DEMO_SMPTE_VF",
             languageField: "EN-FR", audio: "EN", subtitle: "FR", codes: ["FR"],
             captions: nil, territory: "BE", rating: "AL"),
        Case(name: "AQuietSea_FTR_F_EN-XX_INT_51_2K_XYZ_20260726_DEMO_SMPTE_OV",
             languageField: "EN-XX", audio: "EN", subtitle: "XX", codes: ["XX"],
             captions: nil, territory: "INT", rating: nil),
        // Lower case = burned in. The case is the claim, so it is kept.
        Case(name: "AQuietSea_FTR_F_EN-fr_FR_51_2K_XYZ_20260726_DEMO_SMPTE_VF",
             languageField: "EN-fr", audio: "EN", subtitle: "fr", codes: ["fr"],
             captions: nil, territory: "FR", rating: nil),
        Case(name: "AQuietSea_FTR_F_EN-EN-CCAP_US-PG_51_2K_XYZ_20260726_DEMO_SMPTE_VF",
             languageField: "EN-EN-CCAP", audio: "EN", subtitle: "EN", codes: ["EN"],
             captions: "CCAP", territory: "US", rating: "PG"),
        Case(name: "AQuietSea_FTR_F_EN-FR-OCAP_FR_51_2K_XYZ_20260726_DEMO_SMPTE_VF",
             languageField: "EN-FR-OCAP", audio: "EN", subtitle: "FR", codes: ["FR"],
             captions: "OCAP", territory: "FR", rating: nil),
        Case(name: "AQuietSea_FTR_F_FR-EN-NL_BE-AL_51_2K_XYZ_20260726_DEMO_SMPTE_VF",
             languageField: "FR-EN-NL", audio: "FR", subtitle: "EN-NL", codes: ["EN", "NL"],
             captions: nil, territory: "BE", rating: "AL"),
        Case(name: "AQuietSea_FTR_F_EN-FR+NL_BE-AL_51_2K_XYZ_20260726_DEMO_SMPTE_VF",
             languageField: "EN-FR+NL", audio: "EN", subtitle: "FR+NL", codes: ["FR", "NL"],
             captions: nil, territory: "BE", rating: "AL"),
        // The convention's own example: Swiss German, French and Italian subtitles.
        Case(name: "AQuietSea_FTR_F_GSW-FR-IT_CH_51_2K_XYZ_20260726_DEMO_SMPTE_VF",
             languageField: "GSW-FR-IT", audio: "GSW", subtitle: "FR-IT", codes: ["FR", "IT"],
             captions: nil, territory: "CH", rating: nil),
        // SL in a language field is Slovenian, not sign language.
        Case(name: "AQuietSea_FTR_F_EN-SL_SI_51_2K_XYZ_20260726_DEMO_SMPTE_VF",
             languageField: "EN-SL", audio: "EN", subtitle: "SL", codes: ["SL"],
             captions: nil, territory: "SI", rating: nil),
        // No language field, and a lettered rating: the rating field is the
        // territory, not the language.
        Case(name: "ExampleFilm_FTR_F_US-PG_51_2K_XYZ_20260726_DEMO_SMPTE_OV",
             languageField: nil, audio: nil, subtitle: nil, codes: [],
             captions: nil, territory: "US", rating: "PG"),
        Case(name: "ExampleFilm_FTR_F_BE-AL_51_2K_XYZ_20260726_DEMO_SMPTE_OV",
             languageField: nil, audio: nil, subtitle: nil, codes: [],
             captions: nil, territory: "BE", rating: "AL"),
        // No territory field: the language field is still the language.
        Case(name: "ExampleFilm_SHR_S-239_EN-XX_51_2K_XYZ_20260726_DEMO_IOP_OV",
             languageField: "EN-XX", audio: "EN", subtitle: "XX", codes: ["XX"],
             captions: nil, territory: nil, rating: nil),
    ]

    func testEveryForm() {
        for c in Self.cases {
            let p = ISDCFNameParser.parse(c.name)
            XCTAssertEqual(p.languageField, c.languageField, c.name)
            XCTAssertEqual(p.audioLanguage, c.audio, c.name)
            XCTAssertEqual(p.subtitleLanguage, c.subtitle, c.name)
            XCTAssertEqual(p.subtitleLanguages, c.codes, c.name)
            XCTAssertEqual(p.captions, c.captions, c.name)
            XCTAssertEqual(p.territory, c.territory, c.name)
            XCTAssertEqual(p.rating, c.rating, c.name)
            XCTAssertEqual(p.audioConfig, "51", c.name)
            XCTAssertEqual(p.resolution, "2K", c.name)
        }
    }

    func testFieldGrammar() {
        let accepted = ["EN-FR", "en-FR", "EN-fr", "EN-XX", "XX-FR", "EN-FR-NL", "EN-FR+NL",
                        "EN-FR+nl-DE", "EN-EN-CCAP", "EN-FR-OPNCAP", "EN-FR-ccap",
                        "GSW-FR-IT", "EN-QMS"]
        for field in accepted {
            XCTAssertNotNil(ISDCFNameParser.languageField(field), field)
        }
        let rejected = ["EN", "US-PG", "BE-AL", "FR-12", "EN-FR-NL-DE", "EN-CCAP",
                        "EN-FR+", "EN-+FR", "EN--FR", "EN-FR-", "-FR", "EN-XX+FR",
                        "EN+FR-NL", "EN-VO", "E1-FR", "51-HI", "S-239", "EN-FR-SL-CCAP-X"]
        for field in rejected {
            XCTAssertNil(ISDCFNameParser.languageField(field), field)
        }
    }

    /// Parse → build gives the name back, for every name that has every
    /// field (the builder always writes all of them, as the convention asks).
    func testRoundTripThroughTheBuilder() throws {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for c in Self.cases where c.languageField != nil && c.territory != nil {
            let p = ISDCFNameParser.parse(c.name)
            var b = ISDCFNameBuilder(title: try XCTUnwrap(p.title))
            b.contentType = try XCTUnwrap(p.contentType)
            b.aspect = try XCTUnwrap(p.aspect)
            b.audioLanguage = try XCTUnwrap(p.audioLanguage)
            b.subtitleLanguage = try XCTUnwrap(p.subtitleLanguage)
            b.preservesSubtitleCase = true
            b.captions = p.captions ?? ""
            b.territory = try XCTUnwrap(p.territory)
            b.rating = p.rating ?? ""
            b.audioConfig = try XCTUnwrap(p.audioConfig)
            b.resolution = try XCTUnwrap(p.resolution)
            b.studio = try XCTUnwrap(p.studio)
            b.facility = try XCTUnwrap(p.facility)
            b.standard = try XCTUnwrap(p.standard)
            b.packageType = try XCTUnwrap(p.packageType)
            let dateField = try XCTUnwrap(c.name.split(separator: "_")
                .first { $0.count == 8 && $0.allSatisfy(\.isNumber) })
            b.date = try XCTUnwrap(formatter.date(from: String(dateField)))
            XCTAssertEqual(b.build(), c.name)
        }
    }

    /// The builder upper-cases the subtitle part unless told the case is
    /// meaningful, as it always did.
    func testBuilderKeepsSubtitleCaseOnlyWhenAsked() {
        var b = ISDCFNameBuilder(title: "AQuietSea")
        b.audioLanguage = "EN"
        b.subtitleLanguage = "fr+NL"
        XCTAssertEqual(b.segments().first { $0.field == .language }?.value, "EN-FR+NL")
        b.preservesSubtitleCase = true
        XCTAssertEqual(b.segments().first { $0.field == .language }?.value, "EN-fr+NL")
        b.captions = "ccap"
        XCTAssertEqual(b.segments().first { $0.field == .language }?.value, "EN-fr+NL-CCAP")
    }
}
