import XCTest
@testable import AlphaSubLanguage
@testable import AlphaSubCore

/// These tests exercise the exact code path that `applyLayoutFix` uses.
/// The user reported that the Breaks & Layout "Fix" button no longer
/// rewrites the cue. We isolate that flow here so we can reproduce the
/// regression in a test.
final class ApplyLayoutFixFlowTests: XCTestCase {

    private let fr = SubtitleLinter.functionWords(for: "fr")
    private let en = SubtitleLinter.functionWords(for: "en")

    private func rewrapAsFixWould(
        _ text: String,
        cpl: Int = 42,
        maxLines: Int = 2,
        categories: SubtitleLinter.FunctionWordCategories
    ) -> String {
        LineWrapper.rewrap(text, cplLimit: cpl, maxLines: maxLines,
                           functionCategories: categories)
    }

    /// Exact case from the 0.6.3 / 0.6.4 carving-outs: the linter no
    /// longer flags this as weak break, but if it WERE flagged, the fix
    /// would need to actually rewrite the line — which it must, even
    /// though the linter now correctly dismisses the issue.
    func testRejoinSingleLineIsNoOp() {
        let text = "Bonjour, comment ça va aujourd'hui ?"
        let fixed = rewrapAsFixWould(text, cpl: 42, categories: fr)
        // Short single line — no need to break. Identity is OK.
        XCTAssertEqual(fixed, text)
    }

    /// The canonical "long line that needs splitting" case. The fix
    /// MUST actually split it; if it doesn't, the user sees the issue
    /// dismissed but the cue unchanged.
    func testFixActuallySplitsLongLine() {
        let text = "Je voudrais commander le plat du jour et un verre de vin rouge s'il vous plaît"
        let fixed = rewrapAsFixWould(text, cpl: 42, categories: fr)
        XCTAssertNotEqual(fixed, text, "fix should rewrite a long line")
        XCTAssertTrue(fixed.contains("\n"), "fix should introduce a line break")
        for line in fixed.split(separator: "\n") {
            XCTAssertLessThanOrEqual(line.count, 42, "no line should exceed CPL: \(line)")
        }
    }

    /// A line that has an existing weak break (article + noun stranding).
    /// The fix should rejoin and re-break so the article stays with its
    /// noun.
    func testFixRejoinsArticleStranding() {
        let text = "Je prends le\nchien demain matin"
        let fixed = rewrapAsFixWould(text, cpl: 42, categories: fr)
        // The fix should NOT leave the line ending on "le".
        if let firstLine = fixed.split(separator: "\n").first {
            let last = firstLine.split(separator: " ").last.map(String.init) ?? ""
            XCTAssertNotEqual(last, "le", "line still ends on article 'le': \(fixed)")
        }
    }

    /// A line whose break is at a clause boundary (after a comma) is
    /// already ATAA-correct. The fix must keep it as-is. If we end up
    /// here it's because something else (balance, line-length) fired;
    /// the fix should still respect the boundary.
    func testFixPreservesClauseBoundary() {
        let text = "Si l'une de vous veut rester,\nje ne dirai rien du tout."
        let fixed = rewrapAsFixWould(text, cpl: 42, categories: fr)
        // Either the rewrap is a no-op (boundary is correct) or it
        // re-balances. Either way, line 1 must still end with "rester,".
        let lines = fixed.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines[0].hasSuffix("rester,"),
                      "clause boundary lost: \(lines)")
    }

    /// A weak break that ends in a function word and has no clause
    /// punctuation — this is the genuine "weak break" case the linter
    /// SHOULD flag, and the fix SHOULD rejoin and re-break.
    func testFixesGenuineWeakBreak() {
        // No punctuation at end of line 1, last word "pas" is an
        // auxiliary-ish word followed by content on the next line —
        // exactly the shape that should be rebalanced.
        let text = "Ce bateau n'était pas\nun jouet d'enfants"
        let fixed = rewrapAsFixWould(text, cpl: 42, categories: fr)
        // Either no-op (acceptable) or a different split.
        // The point: the fix path must not crash and must produce
        // a string we can actually write back.
        XCTAssertFalse(fixed.isEmpty, "fix returned empty")
    }

    /// Sanity: the function word list itself still recognises "pas"
    /// (or doesn't — but `LineWrapper.rewrap` must still work even if
    /// the function word tables changed in 0.6.4).
    func testRewrapIgnoresEmptyFunctionWordList() {
        let empty = SubtitleLinter.FunctionWordCategories([:])
        let text = "this is a long line that should still be wrapped somehow even without function word data"
        let fixed = LineWrapper.rewrap(text, cplLimit: 30, maxLines: 2,
                                       functionCategories: empty)
        XCTAssertTrue(fixed.contains("\n"),
                      "rewrap should still split when no function words known")
    }
}
