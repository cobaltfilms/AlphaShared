import XCTest
@testable import AlphaSubLanguage

/// Where a re-wrap puts the break. `LineWrapperIntegrityTests` pins that no
/// word is lost; these pin that the break lands where a subtitler would put
/// it (ATAA, Karamitroglou, Netflix TTSG line-treatment rules).
final class LineWrapperQualityTests: XCTestCase {

    private func wrap(_ text: String, _ language: String, cpl: Int = 42, maxLines: Int = 2) -> [String] {
        LineWrapper.rewrap(text, cplLimit: cpl, maxLines: maxLines,
                           functionCategories: SubtitleLinter.functionWords(for: language))
            .components(separatedBy: "\n")
    }

    // MARK: - Pauses

    /// A comma is a pause, not a sentence end: it does not buy a one-word line.
    func testACommaDoesNotOutweighALopsidedSplit() {
        let fr = wrap("Non, je ne veux pas partir maintenant avec toi", "fr", cpl: 40)
        XCTAssertNotEqual(fr.first, "Non,", "\(fr)")
        XCTAssertEqual(fr.count, 2)
        let en = wrap("Well, I don't think that's a good idea at all.", "en", cpl: 40)
        XCTAssertNotEqual(en.first, "Well,", "\(en)")
        XCTAssertEqual(en.count, 2)
    }

    /// A sentence end still does: two sentences go one per line.
    func testASentenceEndWinsOverBalance() {
        XCTAssertEqual(wrap("Non. Je ne veux pas partir maintenant avec toi.", "fr", cpl: 42),
                       ["Non.", "Je ne veux pas partir maintenant avec toi."])
    }

    /// A sentence that ends inside a quotation has still ended.
    func testASentenceEndInsideAClosingQuoteIsASentenceEnd() {
        XCTAssertEqual(wrap("\"I know exactly who you are.\" Then he left the room", "en", cpl: 40),
                       ["\"I know exactly who you are.\"", "Then he left the room"])
        XCTAssertEqual(wrap("« Je sais très bien qui tu es. » Puis il est sorti", "fr", cpl: 40),
                       ["« Je sais très bien qui tu es. »", "Puis il est sorti"])
    }

    // MARK: - Titles and abbreviations

    func testATitleStaysWithItsName() {
        for (text, language, title) in [
            ("Je vous présente M. Dupont qui arrive de Paris", "fr", "M."),
            ("Yesterday we met Mr. John Smith at the station", "en", "Mr."),
            ("Hier j'ai déjeuné avec Mme Lefèvre et son mari", "fr", "Mme"),
            ("Gestern habe ich Dr. Müller im Krankenhaus gesehen", "de", "Dr."),
        ] {
            for cpl in 22...34 {
                let lines = wrap(text, language, cpl: cpl)
                XCTAssertFalse(lines.dropLast().contains { $0.hasSuffix(title) },
                               "title split from name at \(cpl): \(lines)")
            }
        }
    }

    /// The same letters ending a sentence are not a title.
    func testAFullStopAfterAnOrdinaryWordStillEndsTheSentence() {
        XCTAssertEqual(LineEnd.pause(after: "à 300 m.", before: "Dupont"), .sentence)
        XCTAssertEqual(LineEnd.pause(after: "présente M.", before: "Dupont"), .none)
        XCTAssertEqual(LineEnd.pause(after: "des pommes, etc.", before: "et"), .comma)
        XCTAssertEqual(LineEnd.pause(after: "No.", before: "Never"), .sentence)
        XCTAssertEqual(LineEnd.pause(after: "No.", before: "5"), .none)
    }

    // MARK: - Conjunctions in several words

    func testACompoundConjunctionIsNeverSplit() {
        let cases: [(String, String, String, String)] = [
            ("Je ne suis pas venu parce que j'étais malade", "fr", "parce", "que"),
            ("Il est resté dehors alors qu'il pleuvait fort", "fr", "alors", "qu'il"),
            ("Estaba cansado así que me fui a casa", "es", "así", "que"),
            ("Er tat so als ob er nichts gehört hätte", "de", "als", "ob"),
            ("I would not go there even if you paid me", "en", "even", "if"),
            ("Ci vado anche se non ne ho voglia", "it", "anche", "se"),
        ]
        for (text, language, first, second) in cases {
            for cpl in 22...36 {
                let lines = wrap(text, language, cpl: cpl)
                for (a, b) in zip(lines, lines.dropFirst()) {
                    XCTAssertFalse(a.hasSuffix(" " + first) && b.hasPrefix(second),
                                   "split at \(cpl): \(lines)")
                }
            }
        }
        // …and the break goes before it when there is one to make.
        XCTAssertEqual(wrap("Je ne suis pas venu parce que j'étais malade", "fr", cpl: 30),
                       ["Je ne suis pas venu", "parce que j'étais malade"])
    }

    // MARK: - Function words that close their unit

    /// "him" completes "seen him"; it is not waiting for anything.
    func testAnObjectPronounMayEndALine() {
        XCTAssertEqual(wrap("I haven't seen him since he left town", "en", cpl: 22),
                       ["I haven't seen him", "since he left town"])
    }

    /// …and does not start one, away from its verb.
    func testAnObjectPronounStaysWithItsVerb() {
        XCTAssertEqual(wrap("Do you really think we can trust him after everything that happened?", "en", cpl: 37),
                       ["Do you really think we can trust him", "after everything that happened?"])
    }

    /// A relative keeps its antecedent: "lo que", "quello che", "o que".
    func testARelativeKeepsItsAntecedent() {
        for (text, language, first) in [
            ("No sé si de verdad entendiste lo que quería decirte ayer por la tarde.", "es", "lo"),
            ("Non so se hai capito davvero quello che volevo dirti ieri sera.", "it", "quello"),
            ("Não sei se você entendeu mesmo o que eu queria dizer ontem à noite.", "pt", "o"),
        ] {
            let lines = wrap(text, language, cpl: 42)
            XCTAssertFalse(lines[0].hasSuffix(" " + first), "\(lines)")
            XCTAssertTrue(lines.allSatisfy { $0.count <= 42 }, "\(lines)")
        }
        XCTAssertEqual(wrap("Ik weet niet of je echt begrepen hebt wat ik gisteren bedoelde.", "nl", cpl: 37),
                       ["Ik weet niet of je echt begrepen hebt", "wat ik gisteren bedoelde."])
    }

    /// A preposition or separable prefix before a conjunction has no
    /// complement to be separated from.
    func testAFunctionWordBeforeAConjunctionClosesItsUnit() {
        XCTAssertEqual(wrap("What I was looking for when you called me", "en", cpl: 24),
                       ["What I was looking for", "when you called me"])
        XCTAssertEqual(wrap("Wir fangen morgen früh an und hören abends auf", "de", cpl: 26),
                       ["Wir fangen morgen früh an", "und hören abends auf"])
    }

    // MARK: - Elision

    /// "qu'il" opens on "que": ATAA's own example.
    func testAnElidedConjunctionOpensALine() {
        XCTAssertLessThan(
            LineWrapper.breakCost(before: "dit", after: "qu'il",
                                  functionCategories: SubtitleLinter.functionWords(for: "fr")), 0)
        XCTAssertEqual(wrap("Elle lui a dit qu\u{2019}il devait sortir tout de suite", "fr", cpl: 34),
                       ["Elle lui a dit", "qu\u{2019}il devait sortir tout de suite"])
    }

    /// "n'" and "l'" belong to the next word and never end a line by
    /// themselves, but a line ending on "qu'il" ends on a pronoun.
    func testAnElidedWordClosesOnItsSecondHalf() {
        let fr = SubtitleLinter.functionWords(for: "fr")
        XCTAssertGreaterThan(LineWrapper.breakCost(before: "qu'il", after: "devait", functionCategories: fr), 0)
        XCTAssertGreaterThan(LineWrapper.breakCost(before: "ne", after: "veux", functionCategories: fr), 0)
    }

    // MARK: - Units

    func testANumberKeepsItsGroupsAndItsUnit() {
        XCTAssertEqual(LineWrapper.units(of: "Il reste 300 m avant la sortie"),
                       ["Il", "reste", "300 m", "avant", "la", "sortie"])
        XCTAssertEqual(LineWrapper.units(of: "Il me doit 10 000 euros."),
                       ["Il", "me", "doit", "10 000", "euros."])
        XCTAssertEqual(LineWrapper.units(of: "à 5 km."), ["à", "5 km."])
        // A year followed by a three-digit number is two numbers.
        XCTAssertEqual(LineWrapper.units(of: "En 1945 300 soldats"), ["En", "1945", "300", "soldats"])
        for cpl in 14...24 {
            let lines = wrap("Il me doit encore 10 000 euros depuis mars", "fr", cpl: cpl, maxLines: 3)
            XCTAssertFalse(lines.dropLast().contains { $0.hasSuffix("10 000") }, "\(lines)")
        }
    }

    func testADashNeverEndsALine() {
        XCTAssertEqual(LineWrapper.units(of: "Le train Paris - Marseille est parti"),
                       ["Le", "train", "Paris - Marseille", "est", "parti"])
        XCTAssertEqual(LineWrapper.units(of: "Il est parti \u{2013} enfin, je crois."),
                       ["Il", "est", "parti", "\u{2013} enfin,", "je", "crois."])
        XCTAssertEqual(LineWrapper.units(of: "- Oui. - Non."), ["- Oui.", "- Non."])
    }

    /// An opening guillemet does not hide the article before it.
    func testAnArticleBeforeAnOpeningQuoteIsStillAnArticle() {
        let fr = SubtitleLinter.functionWords(for: "fr")
        XCTAssertGreaterThan(LineWrapper.breakCost(before: "le", after: "« Titanic »", functionCategories: fr), 0)
        // …and a spaced question mark does not hide the word before it.
        XCTAssertLessThan(LineWrapper.breakCost(before: "Tu viens ?", after: "Non", functionCategories: fr), 0)
    }

    func testCRLFIsALineBreak() {
        XCTAssertEqual(LineWrapper.units(of: "un deux\r\ntrois"), ["un", "deux", "trois"])
    }

    // MARK: - Search

    /// Any length, any line count, at once: the search is exact and no longer
    /// falls back to a greedy fill past a size limit.
    func testALongCueAllowedManyLinesIsLaidOutQuickly() {
        let text = (1...120).map { "mot\($0)" }.joined(separator: " ")
        let started = Date()
        let lines = wrap(text, "fr", cpl: 37, maxLines: 24)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.2)
        XCTAssertTrue(lines.allSatisfy { $0.count <= 37 }, "\(lines)")
        XCTAssertEqual(lines.joined(separator: " "), text)
    }

    // MARK: - Languages

    /// A language with no list gets no rules, not English's.
    func testAnUnlistedLanguageHasNoFunctionWords() {
        XCTAssertTrue(SubtitleLinter.functionWords(for: "sv").allWords.isEmpty)
        XCTAssertFalse(SubtitleLinter.functionWords(for: nil).allWords.isEmpty)
        XCTAssertFalse(SubtitleLinter.functionWords(for: "en-GB").allWords.isEmpty)
    }

    func testContractedPrepositionsAreListed() {
        for (language, word) in [("de", "zum"), ("it", "nella"), ("pt", "pelo"), ("es", "del"), ("nl", "te")] {
            XCTAssertEqual(SubtitleLinter.functionWords(for: language).category(of: word), .preposition,
                           "\(language) \(word)")
        }
        XCTAssertEqual(SubtitleLinter.functionWords(for: "fr").category(of: "ne"), .negation)
        XCTAssertNil(SubtitleLinter.functionWords(for: "de").category(of: "nicht"))
    }
}
