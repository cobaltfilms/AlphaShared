import XCTest
@testable import AlphaSubLanguage

/// Invariants the wrapper must hold whatever it is given: it re-breaks text,
/// it never edits it. Every word that goes in comes out, once, in order.
final class LineWrapperIntegrityTests: XCTestCase {

    private let en = SubtitleLinter.functionWords(for: "en")
    private let fr = SubtitleLinter.functionWords(for: "fr")

    private func words(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init)
    }

    /// A cue past the exhaustive-search limit (30 words) takes the greedy
    /// path. It must still return every word.
    func testLongCueKeepsEveryWord() {
        let text = (1...40).map { "word\($0)" }.joined(separator: " ")
        for maxLines in 1...4 {
            let out = LineWrapper.rewrap(text, cplLimit: 42, maxLines: maxLines, functionCategories: en)
            XCTAssertEqual(words(out), words(text), "maxLines \(maxLines): \(out)")
        }
    }

    func testLongFrenchCueKeepsEveryWord() {
        let text = "Je ne sais pas ce que tu veux que je te dise parce que franchement "
            + "il n'y a rien à dire de plus sur cette histoire et tu le sais très bien "
            + "depuis le début de toute cette affaire qui nous occupe"
        XCTAssertGreaterThan(words(text).count, 30)
        let out = LineWrapper.rewrap(text, cplLimit: 40, maxLines: 2, functionCategories: fr)
        XCTAssertEqual(words(out), words(text), out)
    }

    /// A long cue whose first word alone is wider than the line.
    func testLongCueStartingWithAnOverlongWordDoesNotCrash() {
        let text = "https://example.com/a/very/long/path/that/is/wider/than/a/line "
            + (1...35).map { "w\($0)" }.joined(separator: " ")
        let out = LineWrapper.rewrap(text, cplLimit: 20, maxLines: 2, functionCategories: en)
        XCTAssertEqual(words(out), words(text), out)
    }

    /// Short cues, every width: nothing lost on the exhaustive path either.
    func testShortCuesKeepEveryWordAtEveryWidth() {
        let samples = [
            "Elle lui a dit qu'il devait sortir.",
            "I gave the dog and the cat some food",
            "- Tu viens ? - Non, je reste ici ce soir.",
            "<i>Je ne voulais pas lui prendre sa voiture.</i>",
        ]
        for text in samples {
            for cpl in [5, 12, 20, 37, 42] {
                for maxLines in 1...3 {
                    let out = LineWrapper.rewrap(text, cplLimit: cpl, maxLines: maxLines,
                                                 functionCategories: fr)
                    XCTAssertEqual(words(out), words(text), "cpl \(cpl) maxLines \(maxLines): \(out)")
                    XCTAssertLessThanOrEqual(out.components(separatedBy: "\n").count, maxLines)
                }
            }
        }
    }

    /// A word that sits in two categories ("le" is an article and a pronoun,
    /// "que" a conjunction and a relative) resolves in the declared order, not
    /// in whichever order the dictionary yields this launch — the two carry
    /// different costs, so the wrap itself would differ from run to run.
    func testAWordInTwoCategoriesResolvesInDeclaredOrder() {
        let cats = SubtitleLinter.functionWords(for: "fr")
        XCTAssertEqual(cats.category(of: "le"), .article)
        XCTAssertEqual(cats.category(of: "la"), .article)
        XCTAssertEqual(cats.category(of: "les"), .article)
        XCTAssertEqual(cats.category(of: "que"), .conjunction)
        XCTAssertEqual(cats.category(of: "lui"), .pronoun)
        XCTAssertNil(cats.category(of: "voiture"))
    }
}
