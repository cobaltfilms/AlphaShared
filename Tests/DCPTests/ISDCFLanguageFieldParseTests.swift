import XCTest
@testable import AlphaSubDCPNaming
@testable import AlphaSubDCPRead

// MARK: - The language field, in every form the convention allows
//
// The parser took any digit-free field of two 2–4 letter halves as the
// language field, and only that form. A name whose language field was in
// another valid form (`EN-EN-CCAP`, `FR-EN-NL`, `EN-FR+NL`) or absent had its
// territory-rating field (`US-PG`, `BE-AL`) read as the language, and the
// territory was lost.
//
// Language and territory are now read by position: with two candidates
// between the aspect field and the audio configuration, the first is the
// language (unknown codes kept as written) and the second the territory. The
// registry only decides a lone candidate.

final class ISDCFLanguageFieldParseTests: XCTestCase {

    private struct Case {
        var middle: String
        var languageField: String?
        var audio: String?
        var subtitle: String?
        var field: String?
        var codes: [String]
        var captions: String? = nil
        var territory: String?
        var rating: String? = nil
    }

    private static let tail = "51_2K_XYZ_20260726_DEMO_SMPTE_VF"
    private static func name(_ middle: String) -> String { "AQuietSea_FTR_F_\(middle)_\(tail)" }

    private static let cases: [Case] = [
        // Classic forms.
        Case(middle: "EN-FR_BE-AL", languageField: "EN-FR", audio: "EN", subtitle: "FR", field: "FR",
             codes: ["FR"], territory: "BE", rating: "AL"),
        Case(middle: "EN-XX_INT", languageField: "EN-XX", audio: "EN", subtitle: "XX", field: "XX",
             codes: ["XX"], territory: "INT"),
        Case(middle: "XX-XX_INT", languageField: "XX-XX", audio: "XX", subtitle: "XX", field: "XX",
             codes: ["XX"], territory: "INT"),
        Case(middle: "EN-FR_US-13", languageField: "EN-FR", audio: "EN", subtitle: "FR", field: "FR",
             codes: ["FR"], territory: "US", rating: "13"),
        // Lower case = burned in: compared upper-cased, written back as written.
        Case(middle: "EN-fr_FR", languageField: "EN-fr", audio: "EN", subtitle: "FR", field: "fr",
             codes: ["FR"], territory: "FR"),
        Case(middle: "en-fr_FR", languageField: "en-fr", audio: "EN", subtitle: "FR", field: "fr",
             codes: ["FR"], territory: "FR"),
        // Three-letter and four-letter registry codes.
        Case(middle: "EN-QMS_CN", languageField: "EN-QMS", audio: "EN", subtitle: "QMS", field: "QMS",
             codes: ["QMS"], territory: "CN"),
        Case(middle: "EN-LAS_MX", languageField: "EN-LAS", audio: "EN", subtitle: "LAS", field: "LAS",
             codes: ["LAS"], territory: "MX"),
        // Captions.
        Case(middle: "EN-EN-CCAP_US-PG", languageField: "EN-EN-CCAP", audio: "EN", subtitle: "EN",
             field: "EN", codes: ["EN"], captions: "CCAP", territory: "US", rating: "PG"),
        Case(middle: "EN-FR-OCAP_FR", languageField: "EN-FR-OCAP", audio: "EN", subtitle: "FR",
             field: "FR", codes: ["FR"], captions: "OCAP", territory: "FR"),
        Case(middle: "EN-EN-ccap_US", languageField: "EN-EN-ccap", audio: "EN", subtitle: "EN",
             field: "EN", codes: ["EN"], captions: "CCAP", territory: "US"),
        Case(middle: "EN-CCAP_US", languageField: "EN-CCAP", audio: "EN", subtitle: nil, field: nil,
             codes: [], captions: "CCAP", territory: "US"),
        // Several subtitle languages.
        Case(middle: "FR-EN-NL_BE-AL", languageField: "FR-EN-NL", audio: "FR", subtitle: "EN",
             field: "EN-NL", codes: ["EN", "NL"], territory: "BE", rating: "AL"),
        Case(middle: "EN-FR+NL_BE-AL", languageField: "EN-FR+NL", audio: "EN", subtitle: "FR",
             field: "FR+NL", codes: ["FR", "NL"], territory: "BE", rating: "AL"),
        Case(middle: "GSW-FR-IT_CH", languageField: "GSW-FR-IT", audio: "GSW", subtitle: "FR",
             field: "FR-IT", codes: ["FR", "IT"], territory: "CH"),
        Case(middle: "EN-FR-NL-DE_BE", languageField: "EN-FR-NL-DE", audio: "EN", subtitle: "FR",
             field: "FR-NL-DE", codes: ["FR", "NL", "DE"], territory: "BE"),
        Case(middle: "EN-XX-NL_BE", languageField: "EN-XX-NL", audio: "EN", subtitle: "XX",
             field: "XX-NL", codes: ["XX", "NL"], territory: "BE"),
        // SL in a language field is Slovenian, not sign language.
        Case(middle: "EN-SL_SI", languageField: "EN-SL", audio: "EN", subtitle: "SL", field: "SL",
             codes: ["SL"], territory: "SI"),
        // Codes outside the registry, followed by the real territory: the
        // position says which is which, and the territory is not lost.
        Case(middle: "EN-CZ_CZ-15", languageField: "EN-CZ", audio: "EN", subtitle: "CZ", field: "CZ",
             codes: ["CZ"], territory: "CZ", rating: "15"),
        Case(middle: "JP-EN_JP", languageField: "JP-EN", audio: "JP", subtitle: "EN", field: "EN",
             codes: ["EN"], territory: "JP"),
        Case(middle: "EN-DK_DK", languageField: "EN-DK", audio: "EN", subtitle: "DK", field: "DK",
             codes: ["DK"], territory: "DK"),
        Case(middle: "EN-GR_GR", languageField: "EN-GR", audio: "EN", subtitle: "GR", field: "GR",
             codes: ["GR"], territory: "GR"),
        Case(middle: "EN-SP_ES", languageField: "EN-SP", audio: "EN", subtitle: "SP", field: "SP",
             codes: ["SP"], territory: "ES"),
        Case(middle: "EN-UA_UA", languageField: "EN-UA", audio: "EN", subtitle: "UA", field: "UA",
             codes: ["UA"], territory: "UA"),
        Case(middle: "CN-EN_CN", languageField: "CN-EN", audio: "CN", subtitle: "EN", field: "EN",
             codes: ["EN"], territory: "CN"),
        Case(middle: "EN-GB_UK-15", languageField: "EN-GB", audio: "EN", subtitle: "GB", field: "GB",
             codes: ["GB"], territory: "UK", rating: "15"),
        // A lone candidate: the registry decides.
        Case(middle: "US-PG", languageField: nil, audio: nil, subtitle: nil, field: nil, codes: [],
             territory: "US", rating: "PG"),
        Case(middle: "BE-AL", languageField: nil, audio: nil, subtitle: nil, field: nil, codes: [],
             territory: "BE", rating: "AL"),
        Case(middle: "US-13", languageField: nil, audio: nil, subtitle: nil, field: nil, codes: [],
             territory: "US", rating: "13"),
        Case(middle: "EN-FR", languageField: "EN-FR", audio: "EN", subtitle: "FR", field: "FR",
             codes: ["FR"], territory: nil),
        // Territory written before the language: the registry says so.
        Case(middle: "BE-AL_EN-FR", languageField: "EN-FR", audio: "EN", subtitle: "FR", field: "FR",
             codes: ["FR"], territory: "BE", rating: "AL"),
        Case(middle: "UK-PG_EN-FR", languageField: "EN-FR", audio: "EN", subtitle: "FR", field: "FR",
             codes: ["FR"], territory: "UK", rating: "PG"),
    ]

    /// The audio configuration written before the language and territory.
    func testFieldsAfterTheAudioConfiguration() {
        let p = ISDCFNameParser.parse("AQuietSea_FTR_F_51_EN-NL_BE_2K_XYZ_20260726_DEMO_SMPTE_VF")
        XCTAssertEqual(p.languageField, "EN-NL")
        XCTAssertEqual(p.territory, "BE")
        XCTAssertEqual(p.audioConfig, "51")
        XCTAssertEqual(p.resolution, "2K")
    }

    /// Names with a field missing that cannot be read without guessing —
    /// documented on `ISDCFNameParser`. Pinned so a change is deliberate.
    func testKnownLimits() {
        // A lone language field with codes outside the registry.
        var p = ISDCFNameParser.parse(Self.name("JP-EN"))
        XCTAssertNil(p.languageField)
        XCTAssertEqual(p.territory, "JP")
        XCTAssertEqual(p.rating, "EN")
        // A lone territory-rating whose halves are both registry languages.
        p = ISDCFNameParser.parse(Self.name("HU-KN"))
        XCTAssertEqual(p.languageField, "HU-KN")
        XCTAssertNil(p.territory)
        // A rating with no territory.
        p = ISDCFNameParser.parse(Self.name("EN-FR_PG"))
        XCTAssertEqual(p.languageField, "EN-FR")
        XCTAssertEqual(p.territory, "PG")
        XCTAssertNil(p.rating)
        // An unknown-code language before a territory-rating of two
        // language codes: swapped.
        p = ISDCFNameParser.parse(Self.name("EN-CZ_BE-NL"))
        XCTAssertEqual(p.languageField, "BE-NL")
        XCTAssertEqual(p.territory, "EN")
        XCTAssertEqual(p.rating, "CZ")
    }

    func testEveryForm() {
        for c in Self.cases {
            let name = Self.name(c.middle)
            let p = ISDCFNameParser.parse(name)
            XCTAssertEqual(p.languageField, c.languageField, name)
            XCTAssertEqual(p.audioLanguage, c.audio, name)
            XCTAssertEqual(p.subtitleLanguage, c.subtitle, name)
            XCTAssertEqual(p.subtitleField, c.field, name)
            XCTAssertEqual(p.subtitleLanguages, c.codes, name)
            XCTAssertEqual(p.captions, c.captions, name)
            XCTAssertEqual(p.territory, c.territory, name)
            XCTAssertEqual(p.rating, c.rating, name)
            XCTAssertEqual(p.audioConfig, "51", name)
            XCTAssertEqual(p.resolution, "2K", name)
        }
    }

    /// Fields before the content type are the rest of a title that had an
    /// underscore in it, not a language field.
    func testTitlesWithHyphensAndUnderscores() {
        let names: [(String, String)] = [
            ("En-Fr_FTR_F_EN-NL_BE_\(Self.tail)", "En-Fr"),
            ("Le_Fr-En_FTR_F_EN-NL_BE_\(Self.tail)", "Le"),
            ("No_Way-Out_FTR_F_EN-FR_BE_\(Self.tail)", "No"),
        ]
        for (name, title) in names {
            let p = ISDCFNameParser.parse(name)
            XCTAssertEqual(p.title, title, name)
            XCTAssertEqual(p.audioLanguage, "EN", name)
            XCTAssertEqual(p.territory, "BE", name)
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

    private func rebuilt(_ name: String) throws -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let p = ISDCFNameParser.parse(name)
        var b = ISDCFNameBuilder(title: try XCTUnwrap(p.title))
        b.contentType = try XCTUnwrap(p.contentType)
        b.aspect = try XCTUnwrap(p.aspect)
        b.audioLanguage = try XCTUnwrap(p.audioLanguage)
        b.subtitleLanguage = p.subtitleField ?? ""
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
        let dateField = try XCTUnwrap(name.split(separator: "_")
            .first { $0.count == 8 && $0.allSatisfy(\.isNumber) })
        b.date = try XCTUnwrap(formatter.date(from: String(dateField)))
        return b.build()
    }

    /// Parse → build gives the name back, for every name that has every
    /// field (the builder always writes all of them, as the convention asks)
    /// and writes its audio code and caption suffix upper-case.
    func testRoundTripThroughTheBuilder() throws {
        // Rebuilt normalised (see the next test), or in the convention's
        // order (language, then territory).
        let normalised = ["en-fr_FR", "EN-EN-ccap_US", "BE-AL_EN-FR", "UK-PG_EN-FR"]
        for c in Self.cases where c.languageField != nil && c.territory != nil && c.field != nil
            && !normalised.contains(c.middle) {
            let name = Self.name(c.middle)
            XCTAssertEqual(try rebuilt(name), name)
        }
    }

    /// The builder normalises what has no meaning in lower case: the audio
    /// code and the caption suffix. The subtitle part keeps its case.
    func testTheBuilderNormalisesAudioAndCaptions() throws {
        XCTAssertEqual(try rebuilt(Self.name("en-fr_FR")), Self.name("EN-fr_FR"))
        XCTAssertEqual(try rebuilt(Self.name("EN-EN-ccap_US")), Self.name("EN-EN-CCAP_US"))
        XCTAssertEqual(try rebuilt(Self.name("BE-AL_EN-FR")), Self.name("EN-FR_BE-AL"))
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

/// What a package's name tells the readers that compare it: one upper-case
/// code, never the case or the shape of the field as written.
final class TitleLanguageForReadersTests: XCTestCase {
    func testSubtitleDCNCIsOneUpperCaseCode() {
        let tail = "BE_51_2K_XYZ_20260726_DEMO_SMPTE_VF"
        for (field, expected) in [("EN-fr", "FR"), ("en-xx", "XX"), ("EN-FR-NL", "FR"),
                                  ("EN-FR+NL", "FR"), ("EN-EN-CCAP", "EN")] {
            let title = "AQuietSea_FTR_F_\(field)_\(tail)"
            var c = DCPComposition(standard: .smpte, title: title, editRateNum: 24, editRateDen: 1)
            c.titleLanguage = ISDCFNameParser.parse(title).subtitleLanguage
            XCTAssertEqual(c.subtitleDCNC { _ in nil }, expected, field)
            XCTAssertEqual(c.audioDCNC, "EN", field)
        }
    }

    /// The label carries every subtitle language the name claimed.
    func testTheLabelCarriesEveryCode() {
        let title = "AQuietSea_FTR_F_EN-FR-NL_BE_51_2K_XYZ_20260726_DEMO_SMPTE_VF"
        var c = DCPComposition(standard: .smpte, title: title, editRateNum: 24, editRateDen: 1)
        let parsed = ISDCFNameParser.parse(title)
        c.titleLanguage = parsed.subtitleLanguage
        c.titleSubtitleLanguages = parsed.subtitleLanguages
        XCTAssertEqual(c.languageLabel { _ in nil }, "EN-FR-NL")
        XCTAssertEqual(c.subtitleDCNC { _ in nil }, "FR")
        // An explicit choice is labelled as chosen.
        c.language = "FR"
        XCTAssertEqual(c.languageLabel { _ in nil }, "EN-FR")
    }
}
