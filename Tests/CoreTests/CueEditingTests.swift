import XCTest
import AlphaSubCore

/// Cue text surgery: the rules behind every split and merge a subtitler
/// performs. They ran untested for the life of the project because they lived
/// on the view model, in an app target no test could import.
final class CueEditingTests: XCTestCase {

    private func blocks(_ lines: String...) -> [TextBlock] {
        lines.map { TextBlock(plainText: $0) }
    }

    // MARK: splitTextBlocks

    /// The ordinary two-line cue cut at the line break.
    func testSplitAtLineBreakSeparatesTheLines() {
        let (a, b) = CueEditing.splitTextBlocks(blocks("Bonjour Anne,", "comment vas-tu ?"),
                                                atPlainTextIndex: "Bonjour Anne,".count)
        XCTAssertEqual(a.map(\.plainText), ["Bonjour Anne,"])
        XCTAssertEqual(b.map(\.plainText), ["comment vas-tu ?"])
    }

    /// A cut inside a line splits that line and carries the rest over whole.
    func testSplitInsideALineKeepsTrailingLinesOnTheSecondHalf() {
        let (a, b) = CueEditing.splitTextBlocks(blocks("Bonjour Anne", "comment vas-tu ?"),
                                                atPlainTextIndex: 7)
        XCTAssertEqual(a.map(\.plainText), ["Bonjour"])
        XCTAssertEqual(b.map(\.plainText), [" Anne", "comment vas-tu ?"])
    }

    /// Styling must survive a cut that lands inside a styled run — losing the
    /// italics on half a cue is a silent corruption on export.
    func testSplitPreservesStylingOnBothSides() {
        let styled = TextBlock(segments: [TextSegment(text: "Hello world", style: .italic)])
        let (a, b) = CueEditing.splitTextBlocks([styled], atPlainTextIndex: 5)
        XCTAssertEqual(a.first?.segments.first?.style, .italic)
        XCTAssertEqual(b.first?.segments.first?.style, .italic)
        XCTAssertEqual(a.first?.plainText, "Hello")
        XCTAssertEqual(b.first?.plainText, " world")
    }

    /// A cut at a segment boundary keeps each run's own style.
    func testSplitAtSegmentBoundaryKeepsEachRunsStyle() {
        let mixed = TextBlock(segments: [TextSegment(text: "plain ", style: []),
                                         TextSegment(text: "italic", style: .italic)])
        let (a, b) = CueEditing.splitTextBlocks([mixed], atPlainTextIndex: 6)
        XCTAssertEqual(a.first?.segments.map(\.style), [[]])
        XCTAssertEqual(b.first?.segments.map(\.style), [.italic])
    }

    /// Out-of-range cuts are refused rather than producing an empty cue.
    func testSplitOutOfRangeReturnsInputUntouched() {
        let input = blocks("only line")
        for index in [0, "only line".count, 999, -5] {
            let (a, b) = CueEditing.splitTextBlocks(input, atPlainTextIndex: index)
            XCTAssertEqual(a.map(\.plainText), ["only line"], "index \(index)")
            XCTAssertTrue(b.isEmpty, "index \(index)")
        }
    }

    func testSplitOfEmptyInputIsEmpty() {
        let (a, b) = CueEditing.splitTextBlocks([], atPlainTextIndex: 3)
        XCTAssertTrue(a.isEmpty)
        XCTAssertTrue(b.isEmpty)
    }

    /// Three lines, cut on the second break — the separator accounting between
    /// blocks is where an off-by-one would show.
    func testSplitAcrossThreeLinesCountsSeparatorsCorrectly() {
        let (a, b) = CueEditing.splitTextBlocks(blocks("one", "two", "three"),
                                                atPlainTextIndex: "one\ntwo".count)
        XCTAssertEqual(a.map(\.plainText), ["one", "two"])
        XCTAssertEqual(b.map(\.plainText), ["three"])
    }

    // MARK: splitSegments

    func testSplitSegmentsAtBoundary() {
        let segs = [TextSegment(text: "abc", style: []), TextSegment(text: "def", style: .bold)]
        let (l, r) = CueEditing.splitSegments(segs, at: 3)
        XCTAssertEqual(l.map(\.text), ["abc"])
        XCTAssertEqual(r.map(\.text), ["def"])
    }

    func testSplitSegmentsInsideARun() {
        let (l, r) = CueEditing.splitSegments([TextSegment(text: "abcdef", style: .bold)], at: 2)
        XCTAssertEqual(l.map(\.text), ["ab"])
        XCTAssertEqual(r.map(\.text), ["cdef"])
        XCTAssertEqual(l.first?.style, .bold)
        XCTAssertEqual(r.first?.style, .bold)
    }

    func testSplitSegmentsAtZeroPutsEverythingRight() {
        let (l, r) = CueEditing.splitSegments([TextSegment(text: "abc", style: [])], at: 0)
        XCTAssertTrue(l.isEmpty)
        XCTAssertEqual(r.map(\.text), ["abc"])
    }

    // MARK: trimmingOuterWhitespace

    /// The space the cut landed on belongs to neither half.
    func testTrimsLeadingAndTrailingWhitespaceOnly() {
        let out = CueEditing.trimmingOuterWhitespace(blocks("  Bonjour Anne  "))
        XCTAssertEqual(out.map(\.plainText), ["Bonjour Anne"])
    }

    /// Inner spacing — including the line break between blocks — is the
    /// author's, and must survive.
    func testKeepsInnerSpacingBetweenLines() {
        let out = CueEditing.trimmingOuterWhitespace(blocks(" first line", "second line "))
        XCTAssertEqual(out.map(\.plainText), ["first line", "second line"])
    }

    func testDropsBlocksThatBecomeEmpty() {
        let out = CueEditing.trimmingOuterWhitespace(blocks("   "))
        XCTAssertTrue(out.isEmpty)
    }

    func testTrimmingEmptyInputIsEmpty() {
        XCTAssertTrue(CueEditing.trimmingOuterWhitespace([]).isEmpty)
    }

    // MARK: wordBoundaryIndex

    /// A caret mid-word snaps out to the word edge rather than cutting it.
    func testSnapsOutOfTheMiddleOfAWord() {
        let text = "Bonjour Anne comment"
        XCTAssertEqual(CueEditing.wordBoundaryIndex(in: text, near: 10), 12,
                       "inside \"Anne\" — nearest boundary is after it")
    }

    /// An index already on a boundary is returned unchanged.
    func testExactBoundaryIsUnchanged() {
        let text = "Bonjour Anne"
        XCTAssertEqual(CueEditing.wordBoundaryIndex(in: text, near: 7), 7)
    }

    /// A genuine tie goes to the earlier boundary, so repeated splits of the
    /// same cue are deterministic rather than depending on scan order.
    func testTiesResolveToTheEarlierBoundary() {
        let text = "a bbb a"       // boundaries at 1 and 5, both 2 away from 3
        XCTAssertEqual(CueEditing.wordBoundaryIndex(in: text, near: 3), 1)
    }

    /// Not a tie: the nearer boundary wins even when it is the later one.
    func testNearerBoundaryWinsWhenNotATie() {
        let text = "ab cd ef"      // boundaries at 2 and 5; 4 is nearer to 5
        XCTAssertEqual(CueEditing.wordBoundaryIndex(in: text, near: 4), 5)
    }

    /// One long word has no better answer than the caller's index.
    func testTextWithNoWhitespaceReturnsIndexUnchanged() {
        XCTAssertEqual(CueEditing.wordBoundaryIndex(in: "Donaudampfschiff", near: 6), 6)
    }

    func testEmptyTextReturnsIndexUnchanged() {
        XCTAssertEqual(CueEditing.wordBoundaryIndex(in: "", near: 3), 3)
    }

    /// The boundary is *before* the space run, so the first half never ends on
    /// a space and the second half's leading space is dropped by the split.
    func testBoundarySitsBeforeARunOfSpaces() {
        let text = "one    two"
        XCTAssertEqual(CueEditing.wordBoundaryIndex(in: text, near: 5), 3)
    }

    // MARK: Round trip

    /// What the editor actually does: snap to a word boundary, split, then trim
    /// the cut whitespace off both halves. The text must survive intact.
    func testWordSnapSplitAndTrimRoundTrip() {
        let source = blocks("Bonjour Anne, comment vas-tu ?")
        let plain = source.map(\.plainText).joined(separator: "\n")
        let cut = CueEditing.wordBoundaryIndex(in: plain, near: plain.count / 2)
        let (a, b) = CueEditing.splitTextBlocks(source, atPlainTextIndex: cut)
        let first = CueEditing.trimmingOuterWhitespace(a).map(\.plainText).joined()
        let second = CueEditing.trimmingOuterWhitespace(b).map(\.plainText).joined()

        XCTAssertFalse(first.isEmpty)
        XCTAssertFalse(second.isEmpty)
        XCTAssertFalse(first.hasSuffix(" "), "the first half must not end on the cut space")
        XCTAssertFalse(second.hasPrefix(" "), "nor the second half begin on it")
        XCTAssertEqual(first + " " + second, "Bonjour Anne, comment vas-tu ?",
                       "no character may be lost or duplicated by a split")
    }
}

/// Position → slider percentage, where the two axes disagree by convention
/// (vertical measured from the bottom, horizontal from the left). A cue jumping
/// when custom positioning is switched on is this math disagreeing with itself.
final class CuePositionMathTests: XCTestCase {

    func testVerticalSafeAreaBottomUsesTheDocumentPercentNotZero() {
        XCTAssertEqual(CuePositionMath.verticalSliderPercent(for: .safeArea(.bottom),
                                                             safeAreaBottomPercent: 8), 8)
    }

    func testVerticalSafeAreaTopAndCentre() {
        XCTAssertEqual(CuePositionMath.verticalSliderPercent(for: .safeArea(.top),
                                                             safeAreaBottomPercent: 8), 100)
        XCTAssertEqual(CuePositionMath.verticalSliderPercent(for: .safeArea(.center),
                                                             safeAreaBottomPercent: 8), 50)
    }

    func testVerticalPercentageIsClampedToTheSlider() {
        XCTAssertEqual(CuePositionMath.verticalSliderPercent(for: .percentage(140),
                                                             safeAreaBottomPercent: 8), 100)
        XCTAssertEqual(CuePositionMath.verticalSliderPercent(for: .percentage(-20),
                                                             safeAreaBottomPercent: 8), 0)
    }

    /// An out-of-range document setting must not escape through the fallback.
    func testVerticalFallbackIsClampedToo() {
        XCTAssertEqual(CuePositionMath.verticalSliderPercent(for: .safeArea(.bottom),
                                                             safeAreaBottomPercent: 999), 100)
    }

    func testHorizontalAnchors() {
        XCTAssertEqual(CuePositionMath.horizontalSliderPercent(for: .leftAligned), 0)
        XCTAssertEqual(CuePositionMath.horizontalSliderPercent(for: .centered), 50)
        XCTAssertEqual(CuePositionMath.horizontalSliderPercent(for: .rightAligned), 100)
    }

    func testHorizontalPercentageIsClamped() {
        XCTAssertEqual(CuePositionMath.horizontalSliderPercent(for: .percentage(150)), 100)
        XCTAssertEqual(CuePositionMath.horizontalSliderPercent(for: .percentage(-3)), 0)
    }
}
