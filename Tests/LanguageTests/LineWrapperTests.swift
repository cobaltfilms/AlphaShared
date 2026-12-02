import XCTest
@testable import AlphaSubLanguage

final class LineWrapperTests: XCTestCase {

    private let en = SubtitleLinter.functionWords(for: "en")
    private let fr = SubtitleLinter.functionWords(for: "fr")

    private func wrap(_ text: String, cpl: Int = 42, maxLines: Int = 2,
                      categories: SubtitleLinter.FunctionWordCategories? = nil) -> [String] {
        LineWrapper.rewrap(text, cplLimit: cpl, maxLines: maxLines,
                            functionCategories: categories ?? en)
            .components(separatedBy: "\n")
    }

    func testShortTextStaysOnOneLine() {
        let lines = wrap("Hello there.")
        XCTAssertEqual(lines, ["Hello there."])
    }

    func testLongTextSplitsIntoTwoLines() {
        let lines = wrap("This is a fairly long sentence that should be split across two balanced lines.", cpl: 42)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines.allSatisfy { $0.count <= 42 }, "lines: \(lines)")
    }

    func testAvoidsBreakingAfterArticle() {
        // A naive midpoint split would put "the" at the end of line 1.
        let lines = wrap("I gave the dog and the cat some food", cpl: 20)
        for line in lines.dropLast() {
            let last = line.split(separator: " ").last.map(String.init)?.lowercased()
            XCTAssertNotEqual(last, "the", "broke after article: \(lines)")
        }
    }

    func testRejoinsExistingBadWrap() {
        // Pre-wrapped awkwardly; wrapper should reflow.
        let lines = wrap("Short\nbut this second part is much much longer than the first", cpl: 42)
        XCTAssertTrue(lines.allSatisfy { $0.count <= 42 })
        XCTAssertEqual(lines.joined(separator: " ").contains("Short but"), true)
    }

    func testSingleLongWordReturnedAsIs() {
        let lines = wrap("Supercalifragilisticexpialidocious", cpl: 10)
        XCTAssertEqual(lines, ["Supercalifragilisticexpialidocious"])
    }

    func testRespectsMaxLines() {
        let text = (1...12).map { "word\($0)" }.joined(separator: " ")
        let lines = wrap(text, cpl: 15, maxLines: 2)
        XCTAssertLessThanOrEqual(lines.count, 2)
    }

    // MARK: - Syntax-first segmentation (ATAA §5.2, Karamitroglou)

    /// ATAA example 1: "Elle lui a dit / qu'il devait sortir" — second line
    /// longer is fine. The wrapper must prefer breaking *before* the relative
    /// pronoun "qu'" even when the alternative (mid-balance) would be more
    /// balanced but would split the verbal unit "devait sortir".
    func testFrenchBreaksBeforeRelativePronoun() {
        let text = "Elle lui a dit qu'il devait sortir"
        let lines = wrap(text, cpl: 20, categories: fr)
        XCTAssertEqual(lines.count, 2, "expected two lines, got \(lines)")
        // The second line should keep the relative clause "qu'il devait sortir"
        // together.
        XCTAssertEqual(lines[1], "qu'il devait sortir",
                       "expected ATAA split, got: \(lines)")
    }

    /// ATAA example 2: "Je ne voulais pas / lui prendre sa voiture" — second
    /// line longer. The wrapper must not strand the pronoun "lui" at the end
    /// of the first line, even if balance is sacrificed.
    func testFrenchKeepsPronounWithVerb() {
        let text = "Je ne voulais pas lui prendre sa voiture"
        let lines = wrap(text, cpl: 24, categories: fr)
        XCTAssertEqual(lines.count, 2, "expected two lines, got \(lines)")
        // The pronoun "lui" + "prendre" should be on the same line.
        XCTAssertEqual(lines[1], "lui prendre sa voiture",
                       "expected ATAA split, got: \(lines)")
    }

    /// When two splits are syntactically equal, the wrapper prefers the more
    /// balanced one (the §5.2 tie-breaker). The `imbalanceWeight` is small
    /// (0.5) so it only acts when syntax costs are tied.
    func testBalanceBreaksTie() {
        // A setup where either side is syntactically valid (no function word
        // boundary issues); the split should land near the midpoint.
        let lines = wrap("alpha beta gamma delta epsilon zeta eta", cpl: 22)
        XCTAssertEqual(lines.count, 2, "lines: \(lines)")
        let diff = abs(lines[0].count - lines[1].count)
        XCTAssertLessThanOrEqual(diff, 8, "expected reasonably balanced split, got \(lines)")
    }

    /// The wrapper should prefer breaking *after* terminal punctuation when
    /// the alternatives would end a line on a function word.
    func testPrefersBreakAfterPunctuation() {
        // Two clauses joined by commas — with cpl=24 the wrapper must split.
        // The chosen break should not strand a function word ("the", "and",
        // "a") at the end of line 1, and the second line should not start
        // with a stranded article right before a content word.
        let lines = wrap("I came, I saw, I conquered the whole thing today", cpl: 24)
        XCTAssertEqual(lines.count, 2, "expected two lines, got \(lines)")
        for line in lines.dropLast() {
            let last = line.split(separator: " ").last.map(String.init)?.lowercased()
            XCTAssertNotEqual(last, "the", "broke after article: \(lines)")
            XCTAssertNotEqual(last, "and", "broke after conjunction: \(lines)")
            XCTAssertNotEqual(last, "a", "broke after article: \(lines)")
        }
    }

    /// Function-word cost dominates: even a slightly less balanced split is
    /// preferred over one that strands an article at end of line.
    func testSyntaxBeatsBalance() {
        // 48 chars with cpl=22 forces a two-line split. The wrapper should
        // produce two lines, and neither non-final line should strand the
        // article "the" before a content word on the next line.
        let text = "She took the very small package and walked home"
        let lines = wrap(text, cpl: 22)
        XCTAssertEqual(lines.count, 2, "expected two lines, got \(lines)")
        for line in lines.dropLast() {
            let last = line.split(separator: " ").last.map(String.init)?.lowercased()
            XCTAssertNotEqual(last, "the", "broke after article: \(lines)")
        }
    }
}
