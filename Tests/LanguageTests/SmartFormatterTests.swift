import XCTest
@testable import AlphaSubLanguage

final class SmartFormatterTests: XCTestCase {

    let settings = SmartFormatterSettings.default

    /// Curly quotes in the language's style: the straight rules (the default
    /// since #76) turned off, `smartQuotes` on.
    let curly: SmartFormatterSettings = {
        var s = SmartFormatterSettings.default
        s.straightApostrophes = false
        s.straightDoubleQuotes = false
        return s
    }()

    // MARK: - Whitespace

    func testTrimLeadingTrailingWhitespace() {
        let result = SmartFormatter.format("  hello world  ", settings: settings)
        XCTAssertEqual(result, "hello world")
    }

    func testTrimLeadingTrailingNewlines() {
        let result = SmartFormatter.format("\n\nhello\n\n", settings: settings)
        XCTAssertEqual(result, "hello")
    }

    func testCollapseMultipleSpaces() {
        let result = SmartFormatter.format("hello    world", settings: settings)
        XCTAssertEqual(result, "hello world")
    }

    func testPreserveNewlines() {
        let result = SmartFormatter.format("line one\nline two", settings: settings)
        XCTAssertEqual(result, "line one\nline two")
    }

    /// A no-break space is there to keep two things on one line ("Quoi ?",
    /// "50 %"). The pass used to turn it into an ordinary space.
    func testANoBreakSpaceIsKept() {
        XCTAssertEqual(SmartFormatter.format("Quoi\u{00A0}? 50\u{00A0}%", settings: settings), "Quoi\u{00A0}? 50\u{00A0}%")
        XCTAssertEqual(SmartFormatter.format("Quoi\u{202F}?", settings: settings), "Quoi\u{202F}?")
    }

    // MARK: - Ellipsis

    func testNormalizeEllipsis() {
        let result = SmartFormatter.format("wait...", settings: settings)
        XCTAssertEqual(result, "wait\u{2026}")
    }

    func testNormalizeLongerEllipsis() {
        let result = SmartFormatter.format("wait.....", settings: settings)
        XCTAssertEqual(result, "wait\u{2026}")
    }

    func testPreserveUnicodeEllipsis() {
        let result = SmartFormatter.format("wait\u{2026}", settings: settings)
        XCTAssertEqual(result, "wait\u{2026}")
    }

    // MARK: - Dashes

    func testSmartDashEnDash() {
        let result = SmartFormatter.format("yes -- no", settings: settings)
        XCTAssertEqual(result, "yes \u{2013} no")
    }

    func testSmartDashEmDash() {
        let result = SmartFormatter.format("yes --- no", settings: settings)
        XCTAssertEqual(result, "yes \u{2014} no")
    }

    // MARK: - Smart quotes

    func testSmartQuotes() {
        let result = SmartFormatter.format("She said \"hi\" to me", settings: curly)
        XCTAssertEqual(result, "She said \u{201C}hi\u{201D} to me")
    }

    func testSmartApostrophes() {
        let result = SmartFormatter.format("don't go", settings: curly)
        XCTAssertEqual(result, "don\u{2019}t go")
    }

    // MARK: - Double punctuation

    func testNormalizeDoubleBang() {
        let result = SmartFormatter.format("Really!!", settings: settings)
        XCTAssertEqual(result, "Really!")
    }

    func testNormalizeTripleQuestion() {
        let result = SmartFormatter.format("Why???", settings: settings)
        XCTAssertEqual(result, "Why?")
    }

    // MARK: - Max lines

    func testMaxLinesCapping() {
        // With max=2, the first line is kept and the rest are joined with spaces
        let result = SmartFormatter.format("a\nb\nc\nd", settings: settings)
        XCTAssertEqual(result, "a\nb c d")
    }

    // MARK: - RTL/CJK passthrough

    func testArabicSkipsSmartPunctuation() {
        let lang = DetectedLanguage(bcp47: "ar", script: .arabic, confidence: 0.9)
        let result = SmartFormatter.format("\"مرحبا\" -- ...",
                                          settings: settings, language: lang)
        // Punctuation not transformed for Arabic
        XCTAssertTrue(result.contains("\""))
        XCTAssertTrue(result.contains("--"))
    }

    func testChineseSkipsSmartPunctuation() {
        let lang = DetectedLanguage(bcp47: "zh-Hans", script: .hanSimplified, confidence: 0.9)
        let result = SmartFormatter.format("\"你好\" -- ...",
                                          settings: settings, language: lang)
        XCTAssertTrue(result.contains("\""))
        XCTAssertTrue(result.contains("--"))
    }

    // MARK: - willChange

    func testWillChangeReturnsNilIfNoChange() {
        let result = SmartFormatter.willChange(input: "Hello, world.", settings: settings)
        XCTAssertNil(result)
    }

    func testWillChangeReturnsCleanedIfChanged() {
        let result = SmartFormatter.willChange(input: "  Hello...  ", settings: settings)
        XCTAssertEqual(result, "Hello\u{2026}")
    }

    // MARK: - End-to-end

    func testOCRDumpScenario() {
        let raw = "  HELLO...  i can't believe it's  WORKING!!  "
        let result = SmartFormatter.format(raw, settings: settings)
        // collapseSpaces reduces double-spaces; trim strips outer whitespace
        XCTAssertEqual(result, "HELLO\u{2026} i can't believe it's WORKING!")
    }

    // MARK: - Straight quotes and apostrophes (#76)

    /// The pass's default: curly apostrophes and quotes become straight, in
    /// every language, as subtitle deliveries want.
    func testCurlyQuotesAndApostrophesBecomeStraight() {
        let text = "\u{201C}L\u{2019}ami d\u{2019}Anne\u{201D}, it\u{2019}s \u{2018}fine\u{2019} \u{201E}ja\u{201C}"
        for tag in ["fr", "en", "de", "it"] {
            XCTAssertEqual(SmartFormatter.format(text, settings: settings, language: lang(tag)),
                           "\"L'ami d'Anne\", it's 'fine' \"ja\"", tag)
        }
        XCTAssertEqual(SmartFormatter.format("\u{00AB}\u{202F}Bonjour\u{202F}\u{00BB}", settings: settings,
                                             language: lang("fr")), "\"Bonjour\"",
                       "guillemets go, with the spaces inside them")
    }

    /// Each rule on its own: apostrophes only, or double quotes only.
    func testApostrophesAndQuotesAreSeparateRules() {
        var apostrophesOnly = settings
        apostrophesOnly.straightDoubleQuotes = false
        apostrophesOnly.smartQuotes = false
        XCTAssertEqual(SmartFormatter.format("\u{201C}It\u{2019}s\u{201D}", settings: apostrophesOnly),
                       "\u{201C}It's\u{201D}")
        var quotesOnly = settings
        quotesOnly.straightApostrophes = false
        XCTAssertEqual(SmartFormatter.format("\u{201C}It\u{2019}s\u{201D}", settings: quotesOnly),
                       "\"It\u{2019}s\"")
    }

    /// French print typography is a request for guillemets: it keeps them.
    func testFrenchPrintTypographyKeepsItsGuillemets() {
        var s = settings
        s.frenchTypography = true
        XCTAssertEqual(SmartFormatter.format("\"L'ami\"", settings: s, language: lang("fr")),
                       "\u{00AB}\u{202F}L'ami\u{202F}\u{00BB}")
    }

    /// The rules as the sheet shows them map onto the settings both ways.
    func testTypographyRulesReadAndWriteTheSettings() {
        for rule in TypographyRule.allCases {
            XCTAssertTrue(rule.isOn(in: settings), "\(rule) is on by default")
            let off = rule.applied(false, to: settings)
            XCTAssertFalse(rule.isOn(in: off), "\(rule)")
            XCTAssertTrue(rule.isOn(in: rule.applied(true, to: off)), "\(rule)")
        }
        XCTAssertEqual(SmartFormatter.format("d\u{2019}accord", settings: TypographyRule.straightApostrophes.applied(false, to: curly)),
                       "d\u{2019}accord")
    }

    /// Older saved settings, without the new keys, get the straight rules.
    func testSavedSettingsWithoutTheStraightKeysTurnThemOn() throws {
        let legacy = Data("{\"smartQuotes\":true}".utf8)
        let decoded = try JSONDecoder().decode(SmartFormatterSettings.self, from: legacy)
        XCTAssertTrue(decoded.straightApostrophes)
        XCTAssertTrue(decoded.straightDoubleQuotes)
    }

    // MARK: - Language-aware punctuation

    private func lang(_ tag: String) -> DetectedLanguage {
        DetectedLanguage(bcp47: tag, script: .latin, confidence: 1)
    }

    // ATAA / Netflix subtitling French: straight quotes, NO narrow space
    // before ; : ! ? (see docs/SUBTITLE_REFORMATTING_RULES.md §6.1).
    func testFrenchKeepsStraightQuotes() {
        let result = SmartFormatter.format("\"Bonjour\"", settings: settings, language: lang("fr"))
        XCTAssertEqual(result, "\"Bonjour\"")
    }

    /// Owner decision 2026-11-10: French subtitling takes a no-break space
    /// before ? ! : ; — U+00A0, which every delivery format can carry — and
    /// keeps its straight quotes.
    func testFrenchInsertsANoBreakSpaceBeforeHighPunctuation() {
        XCTAssertEqual(SmartFormatter.format("Vraiment? Oui! Voilà: non; si.", settings: settings, language: lang("fr")),
                       "Vraiment\u{00A0}? Oui\u{00A0}! Voilà\u{00A0}: non\u{00A0}; si.")
        XCTAssertEqual(SmartFormatter.format("\"Vraiment?\"", settings: settings, language: lang("fr")),
                       "\"Vraiment\u{00A0}?\"")
    }

    func testFrenchMakesAnExistingSpaceNoBreak() {
        XCTAssertEqual(SmartFormatter.format("Bonjour : ça va ?", settings: settings, language: lang("fr")),
                       "Bonjour\u{00A0}: \u{00E7}a va\u{00A0}?")
        XCTAssertEqual(SmartFormatter.format("Quoi\u{202F}?", settings: settings, language: lang("fr")), "Quoi\u{00A0}?")
    }

    func testFrenchLeavesTimesURLsAndStackedMarksAlone() {
        XCTAssertEqual(SmartFormatter.format("À 12:30, voir http://exemple.fr. Quoi?!", settings: settings, language: lang("fr")),
                       "À 12:30, voir http://exemple.fr. Quoi\u{00A0}?!")
    }

    func testFrenchKeepsASignWithItsNumber() {
        XCTAssertEqual(SmartFormatter.format("50% de 10 € et 3 $", settings: settings, language: lang("fr")),
                       "50\u{00A0}% de 10\u{00A0}\u{20AC} et 3\u{00A0}$")
        XCTAssertEqual(SmartFormatter.format("$10 ou 10€", settings: settings, language: lang("fr")), "$10 ou 10€")
    }

    /// Canadian French spaces the colon only.
    func testCanadianFrenchSpacesTheColonOnly() {
        XCTAssertEqual(SmartFormatter.format("Vraiment? Voilà: non!", settings: settings, language: lang("fr-CA")),
                       "Vraiment? Voilà\u{00A0}: non!")
    }

    /// Other languages are untouched.
    func testOtherLanguagesGetNoFrenchSpacing() {
        for tag in ["en", "de", "es", "it", "nl", "pt"] {
            XCTAssertEqual(SmartFormatter.format("Really? 50% yes: no!", settings: settings, language: lang(tag)),
                           "Really? 50% yes: no!", tag)
        }
    }

    func testFrenchTypographyIsIdempotent() {
        let once = SmartFormatter.format("Quoi !", settings: settings, language: lang("fr"))
        let twice = SmartFormatter.format(once, settings: settings, language: lang("fr"))
        XCTAssertEqual(once, twice)
    }

    // The opt-in "French typography" profile (general typography, not ATAA).
    // Verifies the original behaviour survives behind a settings flag.
    func testFrenchTypographyProfileStillUsesGuillemetsAndNarrowSpace() {
        var s = settings
        s.frenchTypography = true
        let quoted = SmartFormatter.format("\"Bonjour\"", settings: s, language: lang("fr"))
        XCTAssertEqual(quoted, "\u{00AB}\u{202F}Bonjour\u{202F}\u{00BB}")
        let punct = SmartFormatter.format("Vraiment?", settings: s, language: lang("fr"))
        XCTAssertEqual(punct, "Vraiment\u{202F}?")
    }

    func testGermanQuotesUseLowOpening() {
        let result = SmartFormatter.format("\"Hallo\"", settings: curly, language: lang("de"))
        XCTAssertEqual(result, "\u{201E}Hallo\u{201C}")
    }

    func testEnglishKeepsStandardQuotesAndNoFrenchSpacing() {
        let result = SmartFormatter.format("\"Hello\"?", settings: curly, language: lang("en"))
        XCTAssertEqual(result, "\u{201C}Hello\u{201D}?")
    }

    func testLocalizedPunctuationCanBeDisabled() {
        var s = settings
        s.localizedPunctuation = false
        let result = SmartFormatter.format("Vraiment?", settings: s, language: lang("fr"))
        XCTAssertEqual(result, "Vraiment?")
    }

    func testSettingsDecodesLegacyJSONWithoutLocalizedKey() throws {
        // Older persisted settings won't contain `localizedPunctuation` or
        // `frenchTypography`. Both should default — `frenchTypography` is
        // `false` (the ATAA profile is the default for `fr-…`).
        let legacy = "{\"smartQuotes\":true,\"smartDashes\":true,\"smartEllipsis\":true,\"trimWhitespace\":true,\"collapseSpaces\":true,\"maxLines\":2,\"removeTrailingPunctuation\":true,\"noLeadingNewline\":true,\"noTrailingNewline\":true,\"normalizeEllipsis\":true,\"normalizeDoublePunctuation\":true}"
        let decoded = try JSONDecoder().decode(SmartFormatterSettings.self, from: Data(legacy.utf8))
        XCTAssertTrue(decoded.localizedPunctuation)
        XCTAssertFalse(decoded.frenchTypography)
        XCTAssertEqual(decoded.maxLines, 2)
    }

    // MARK: - Straight quotes (#61)

    func testStraightQuotesConvertsCurlyDoubleQuotes() {
        XCTAssertEqual(SmartFormatter.straightQuotes("\u{201C}Hello\u{201D}"), "\"Hello\"")
    }

    func testStraightQuotesConvertsCurlyApostrophes() {
        XCTAssertEqual(SmartFormatter.straightQuotes("it\u{2019}s \u{2018}quoted\u{2019}"),
                       "it's 'quoted'")
    }

    func testStraightQuotesConvertsGuillemets() {
        XCTAssertEqual(SmartFormatter.straightQuotes("\u{00AB}Bonjour\u{00BB}"), "\"Bonjour\"")
    }

    func testStraightQuotesConvertsGermanLowQuotes() {
        XCTAssertEqual(SmartFormatter.straightQuotes("\u{201E}Hallo\u{201C}"), "\"Hallo\"")
        XCTAssertEqual(SmartFormatter.straightQuotes("\u{201A}Hallo\u{2018}"), "'Hallo'")
    }

    func testStraightQuotesLeavesOtherTextUntouched() {
        let text = "Plain \"quotes\" and 'apostrophes' — dash… unchanged"
        XCTAssertEqual(SmartFormatter.straightQuotes(text), text)
    }

    func testStraightQuotesIsIdempotent() {
        let once = SmartFormatter.straightQuotes("\u{00AB}l\u{2019}\u{00E9}t\u{00E9}\u{00BB}")
        XCTAssertEqual(once, "\"l'\u{00E9}t\u{00E9}\"")
        XCTAssertEqual(SmartFormatter.straightQuotes(once), once)
    }

    // MARK: - Register B2, B3, B4, N9

    private func fr(typographic: Bool = false) -> SmartFormatterSettings {
        var s = SmartFormatterSettings.default
        s.frenchTypography = typographic
        return s
    }

    /// A quote closes after punctuation as well as after a letter.
    func testAQuoteClosesAfterPunctuation() {
        XCTAssertEqual(SmartFormatter.format("\"Stop!\"", settings: curly, language: lang("es")),
                       "\u{201C}Stop!\u{201D}")
        XCTAssertEqual(SmartFormatter.format("He said \"no.\" Then \"yes\".", settings: curly, language: lang("it")),
                       "He said \u{201C}no.\u{201D} Then \u{201C}yes\u{201D}.")
        XCTAssertEqual(SmartFormatter.format("(\"Oui\")", settings: curly, language: lang("it")),
                       "(\u{201C}Oui\u{201D})")
    }

    func testSingleQuotesOpenCloseAndApostrophise() {
        XCTAssertEqual(SmartFormatter.format("She said 'no' twice.", settings: curly, language: lang("it")),
                       "She said \u{2018}no\u{2019} twice.")
        XCTAssertEqual(SmartFormatter.format("Tell 'em I don't care.", settings: curly, language: lang("it")),
                       "Tell \u{2019}em I don\u{2019}t care.")
        XCTAssertEqual(SmartFormatter.format("L'ami d'Anne", settings: curly, language: lang("fr")),
                       "L\u{2019}ami d\u{2019}Anne")
    }

    /// The two ellipsis switches each do what they say.
    func testTheEllipsisSwitchesAreIndependent() {
        var s = SmartFormatterSettings.default
        s.smartEllipsis = false; s.normalizeEllipsis = false
        XCTAssertEqual(SmartFormatter.format("Wait... what.....", settings: s), "Wait... what.....")
        s.smartEllipsis = true
        XCTAssertEqual(SmartFormatter.format("Wait... what.....", settings: s), "Wait\u{2026} what.....")
        s.smartEllipsis = false; s.normalizeEllipsis = true
        XCTAssertEqual(SmartFormatter.format("Wait... what.....", settings: s), "Wait... what...")
        s.smartEllipsis = true
        XCTAssertEqual(SmartFormatter.format("Wait... what..... no\u{2026}\u{2026}", settings: s),
                       "Wait\u{2026} what\u{2026} no\u{2026}")
    }

    /// Netflix English: two hyphens mark an interruption; no en or em dash.
    func testEnglishKeepsItsDoubleHyphen() {
        XCTAssertEqual(SmartFormatter.format("I was going to--", settings: settings, language: lang("en")),
                       "I was going to--")
        XCTAssertEqual(SmartFormatter.format("J'allais--", settings: settings, language: lang("fr")),
                       "J'allais\u{2013}")
    }

    /// French typographic spacing leaves times, URLs and stacked marks alone,
    /// and gives the colon a full no-break space.
    func testFrenchSpacingExceptions() {
        let s = fr(typographic: true)
        XCTAssertEqual(SmartFormatter.format("Rendez-vous à 12:30", settings: s, language: lang("fr")),
                       "Rendez-vous à 12:30")
        XCTAssertEqual(SmartFormatter.format("Voir http://exemple.fr", settings: s, language: lang("fr")),
                       "Voir http://exemple.fr")
        XCTAssertEqual(SmartFormatter.format("Quoi?!", settings: s, language: lang("fr")), "Quoi\u{202F}?!")
        XCTAssertEqual(SmartFormatter.format("Il a dit: non", settings: s, language: lang("fr")),
                       "Il a dit\u{00A0}: non")
        XCTAssertEqual(SmartFormatter.format("Bon.\n! dit-il", settings: s, language: lang("fr")), "Bon.\n! dit-il")
    }

    /// Running the pass twice changes nothing more, in any profile.
    func testThePassIsIdempotent() {
        let samples = ["\"Stop!\" dit-il... Quoi?! Il a dit: \"non\" -- 12:30, 50 %.",
                       "She said 'no'... \"Really?\" -- 'em",
                       "«Bonjour» ; ça va ?  Oui !!"]
        for text in samples {
            for (tag, typographic) in [("fr", false), ("fr", true), ("en", false), ("de", false), ("es", false)] {
                let s = fr(typographic: typographic)
                let once = SmartFormatter.format(text, settings: s, language: lang(tag))
                XCTAssertEqual(SmartFormatter.format(once, settings: s, language: lang(tag)), once, "\(tag) \(typographic): \(text)")
            }
        }
    }
}
