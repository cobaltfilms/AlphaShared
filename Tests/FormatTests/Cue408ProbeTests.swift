import XCTest
@testable import AlphaSubCore
@testable import AlphaSubLanguage
@testable import AlphaSubFormats

/// Deep dive on a French cue with the genuine "unbalanced lines" issue that
/// remains after 0.6.4 (cue 408 of the file it was found in). Goal: understand why the
/// fix is a no-op and what we can do about it.
final class Cue408ProbeTests: XCTestCase {

    func testCue408LineWrapperBehavior() {
        let fnWords = SubtitleLinter.functionWords(for: "fr")
        let text = "Le facteur pressé\nqui croise la fille de Jean Durand ?"
        let cpl = 42
        let maxLines = 2

        // 1) The linter's view: line 1 is 17 chars, line 2 is 36 chars.
        // Ratio 17/36 = 0.47, below the 0.5 threshold → flagged.
        let lines = text.split(separator: "\n").map(String.init)
        let a = lines[0], b = lines[1]
        XCTAssertEqual(a.count, 17)
        XCTAssertEqual(b.count, 36)
        let ratio = Double(a.count) / Double(b.count)
        XCTAssertLessThan(ratio, 0.5, "this is what fires the balance flag")

        // 2) The rewrap's job: find a split that fits CPL AND is more
        // balanced than 17/36. The words of the joined cue are:
        //   Le facteur pressé qui croise la fille de Jean Durand ?
        // That's 10 words. With cpl=42 and maxLines=2, can it produce
        // a better split? Let's enumerate.

        let words = ["Le", "facteur", "pressé", "qui", "croise", "la",
                     "fille", "de", "Jean", "Durand", "?"]
        print("words: \(words.count)")

        // Try all 2-line splits
        for cut in 1..<words.count {
            let l1 = words[0..<cut].joined(separator: " ")
            let l2 = words[cut..<words.count].joined(separator: " ")
            let fits = l1.count <= cpl && l2.count <= cpl
            let r = Double(l1.count) / Double(l2.count)
            let balanced = r >= 0.5
            print("""
            cut=\(cut): [\(l1.count) | \(l2.count)] \
            fits=\(fits) ratio=\(String(format: "%.2f", r)) \
            \(balanced ? "BALANCED" : "still unbalanced")
              → "\(l1)" / "\(l2)"
            """)
        }

        // 3) Run the actual rewrap and see what it returns.
        let result = LineWrapper.rewrap(text, cplLimit: cpl, maxLines: maxLines,
                                        functionCategories: fnWords)
        print("rewrap result: '\(result)'")
        XCTAssertEqual(result, text, "rewrap is a no-op on this cue")
    }
}
