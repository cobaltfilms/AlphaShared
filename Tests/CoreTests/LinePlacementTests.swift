import XCTest
import AlphaSubCore

/// AlphaSUB #81. A cue that came from a DCP carries a position on each of its
/// lines. Pressing Return in one left the new line with none, beside a line
/// that kept its own: both were then drawn — and written to the next DCP — on
/// the same baseline.
///
/// Typing now places the lines again when their number changes, a cue already
/// saved in that state can be completed, and a merge joins lines rather than
/// stuffing a line break into one.
final class LinePlacementTests: XCTestCase {

    private func line(_ text: String, v: Double? = nil, style: TextStyle = [],
                      language: LanguageCode? = nil) -> TextBlock {
        TextBlock(segments: [TextSegment(text: text, style: style)],
                  language: language,
                  verticalPosition: v.map { .percentage($0) },
                  horizontalPosition: v == nil ? nil : .centered)
    }

    private func percents(_ blocks: [TextBlock]) -> [Double?] {
        blocks.map { if case .percentage(let v) = $0.verticalPosition { return v }; return nil }
    }

    // MARK: Typing

    /// The report: one line at 8 %, Return, a second line. The cue stands on
    /// its last line and the first moves up by the track's spacing.
    func testReturnInAPlacedLinePlacesBothLines() {
        let out = InlineStyling.applyPlainText("Une ligne\nPuis une autre",
                                               to: [line("Une ligne", v: 8)], lineSpacing: 6)
        XCTAssertEqual(out.map(\.plainText), ["Une ligne", "Puis une autre"])
        XCTAssertEqual(percents(out), [14, 8])
        XCTAssertEqual(out.map(\.horizontalPosition), [.centered, .centered])
    }

    /// Return alone, before anything is typed on the new line: already placed.
    func testTheEmptyLineReturnOpensIsPlacedToo() {
        let out = InlineStyling.applyPlainText("Une ligne\n", to: [line("Une ligne", v: 8)], lineSpacing: 6)
        XCTAssertEqual(percents(out), [14, 8])
    }

    func testAThirdLineStepsByTheCuesOwnSpacing() {
        let cue = [line("un", v: 15), line("deux", v: 9)]
        let out = InlineStyling.applyPlainText("un\ndeux\ntrois", to: cue, lineSpacing: 7)
        XCTAssertEqual(percents(out), [21, 15, 9], "the cue's own 6, not the 7 it was handed")
    }

    func testJoiningTwoLinesLeavesTheOneOnTheBottomLine() {
        let cue = [line("un", v: 14), line("deux", v: 8)]
        XCTAssertEqual(percents(InlineStyling.applyPlainText("un deux", to: cue, lineSpacing: 6)), [8])
    }

    /// Nothing to step by: no line keeps a position, so none sits on another.
    func testWithNoSpacingToGoByNoLineKeepsAPosition() {
        let out = InlineStyling.applyPlainText("Une ligne\nPuis une autre", to: [line("Une ligne", v: 8)])
        XCTAssertEqual(percents(out), [nil, nil])
        XCTAssertEqual(out.map(\.horizontalPosition), [nil, nil])
        XCTAssertFalse(InlineStyling.linesArePartlyPlaced(out))
    }

    /// Every other format: no line has a position, and typing a line gives
    /// none. Each line keeps the language it had.
    func testUnplacedLinesStayUnplacedAndKeepTheirLanguages() {
        let cue = [line("Bonjour", language: "fr"), line("Goedendag", language: "nl")]
        let out = InlineStyling.applyPlainText("Bonjour\nGoedendag\nHallo", to: cue, lineSpacing: 6)
        XCTAssertEqual(percents(out), [nil, nil, nil])
        XCTAssertEqual(out.map(\.language), ["fr", "nl", nil])
    }

    func testAnEditThatKeepsTheLineCountMovesNothing() {
        let cue = [line("un", v: 14), line("deux", v: 8)]
        XCTAssertEqual(percents(InlineStyling.applyPlainText("un\ndeux !", to: cue, lineSpacing: 6)), [14, 8])
    }

    // MARK: A cue already saved with a line on another

    private let bottom = VerticalPosition.percentage(8)

    /// The report's cue as it was stored: the line from the DCP at 8 %, the
    /// typed one with no position — taking the cue's, 8 % too.
    func testALineThatLandsOnAnotherIsPlaced() {
        let saved = [line("Une ligne", v: 8), line("Puis une autre")]
        XCTAssertTrue(InlineStyling.linesCollide(saved, cueVertical: bottom))
        let out = InlineStyling.completingLinePositions(saved, cueVertical: bottom, lineSpacing: 6)
        XCTAssertEqual(percents(out), [14, 8])
        XCTAssertEqual(out.map(\.plainText), ["Une ligne", "Puis une autre"])
        XCTAssertEqual(out.map(\.horizontalPosition), [.centered, .centered])
        XCTAssertFalse(InlineStyling.linesCollide(out, cueVertical: bottom))
    }

    /// A line left to the cue's position is not a fault when that position is
    /// free: the cue places one line itself and the other falls where the cue
    /// says. Nothing is touched.
    func testALineLeftToTheCuesPositionIsRespectedWhenItIsFree() {
        let cue = [line("Placée", v: 14), line("Laissée au sous-titre")]
        XCTAssertTrue(InlineStyling.linesArePartlyPlaced(cue))
        XCTAssertFalse(InlineStyling.linesCollide(cue, cueVertical: bottom))
        XCTAssertEqual(InlineStyling.completingLinePositions(cue, cueVertical: bottom, lineSpacing: 6), cue)
    }

    func testCompletionStepsByTheSpacingThePlacedLinesShow() {
        let saved = [line("un", v: 15), line("deux", v: 9), line("trois")]
        let out = InlineStyling.completingLinePositions(saved, cueVertical: .percentage(9), lineSpacing: 7)
        XCTAssertEqual(percents(out), [21, 15, 9])
    }

    func testCompletionWithoutSpacingDropsThePositions() {
        let out = InlineStyling.completingLinePositions([line("Une ligne", v: 8), line("Puis une autre")],
                                                        cueVertical: bottom)
        XCTAssertEqual(percents(out), [nil, nil])
        XCTAssertFalse(InlineStyling.linesArePartlyPlaced(out))
    }

    func testCompletionKeepsStylingAndLanguage() {
        let saved = [line("Une ligne", v: 8, style: .italic, language: "fr"), line("Puis une autre", style: .bold)]
        let out = InlineStyling.completingLinePositions(saved, cueVertical: bottom, lineSpacing: 6)
        XCTAssertEqual(out.map { $0.segments[0].style }, [.italic, .bold])
        XCTAssertEqual(out.map(\.language), ["fr", nil])
    }

    func testCuesFullyPlacedOrNotAtAllAreLeftAlone() {
        let placed = [line("un", v: 14), line("deux", v: 8)]
        let unplaced = [line("un"), line("deux")]
        XCTAssertEqual(InlineStyling.completingLinePositions(placed, cueVertical: bottom, lineSpacing: 6), placed)
        XCTAssertEqual(InlineStyling.completingLinePositions(unplaced, cueVertical: bottom, lineSpacing: 6), unplaced)
        XCTAssertFalse(InlineStyling.linesArePartlyPlaced(placed))
        XCTAssertFalse(InlineStyling.linesArePartlyPlaced(unplaced))
    }

    /// An empty line draws nothing: Return pressed, nothing typed yet.
    func testAnEmptyLineCollidesWithNothing() {
        XCTAssertFalse(InlineStyling.linesCollide([line("Une ligne", v: 8), line("")], cueVertical: bottom))
    }

    /// Two percentages a rounding apart are one height.
    func testHeightsAreComparedAsTheFileWritesThem() {
        XCTAssertTrue(InlineStyling.linesCollide([line("a", v: 8.0), line("b")], cueVertical: .percentage(8.004)))
        XCTAssertFalse(InlineStyling.linesCollide([line("a", v: 8.0), line("b")], cueVertical: .safeArea(.bottom)))
    }

    /// On load: every cue of a document with a line on another, each track by
    /// the spacing its own cues use.
    func testADocumentSavedWithHalfPlacedCuesIsPutRight() {
        func cue(_ blocks: [TextBlock]) -> Subtitle {
            Subtitle(startTime: Timecode(totalFrames: 100, frameRate: .fps25),
                     endTime: Timecode(totalFrames: 150, frameRate: .fps25), textBlocks: blocks)
        }
        var document = SubtitleDocument()
        var english = Track(name: "EN", language: "en", subtitles: [
            cue([line("un", v: 14), line("deux", v: 8)]),
            cue([line("Une ligne", v: 8), line("Puis une autre")]),
            cue([line("seule", v: 8)]),
            cue([line("Placée", v: 14), line("Laissée au sous-titre")])])
        english.defaultVerticalPosition = .percentage(8)      // what a DCP import sets
        document.tracks = [english,
                           Track(name: "FR", language: "fr", subtitles: [cue([line("un"), line("deux")])])]
        XCTAssertEqual(document.completeLinePositions(fallbackSpacing: 7), 1)
        XCTAssertEqual(percents(document.tracks[0].subtitles[1].textBlocks), [14, 8], "the track's own 6")
        XCTAssertEqual(percents(document.tracks[0].subtitles[0].textBlocks), [14, 8])
        XCTAssertEqual(percents(document.tracks[0].subtitles[3].textBlocks), [14, nil],
                       "a line left to a free position is not a fault")
        XCTAssertEqual(percents(document.tracks[1].subtitles[0].textBlocks), [nil, nil])
        XCTAssertEqual(document.completeLinePositions(fallbackSpacing: 7), 0, "nothing left to repair")
    }

    // MARK: Merging cues

    func testMergingTwoPlacedOneLinersStacksThem() {
        let out = InlineStyling.joiningLines(of: [[line("Tu viens ?", v: 8)], [line("J'arrive.", v: 8)]],
                                             lineSpacing: 6)
        XCTAssertEqual(out.map(\.plainText), ["Tu viens ?", "J'arrive."])
        XCTAssertEqual(percents(out), [14, 8])
    }

    /// One block per line is what every exporter relies on: a merge must not
    /// produce a single block with a line break inside it.
    func testMergeGivesOneBlockPerLineAndKeepsStyling() {
        let out = InlineStyling.joiningLines(of: [[line("Tu viens ?", style: .italic)], [line("J'arrive.")]])
        XCTAssertEqual(out.count, 2)
        XCTAssertFalse(out.contains { $0.plainText.contains("\n") })
        XCTAssertEqual(out.map { $0.segments[0].style }, [.italic, []])
        XCTAssertEqual(percents(out), [nil, nil])
    }

    func testMergeSplitsABlockThatHeldALineBreak() {
        let out = InlineStyling.joiningLines(of: [[TextBlock(plainText: "un\ndeux")], [line("trois")]])
        XCTAssertEqual(out.map(\.plainText), ["un", "deux", "trois"])
    }

    func testMergeLeavesOutEmptyCuesAndEmptyLines() {
        let out = InlineStyling.joiningLines(of: [[line("")], [line("un", v: 8), line(" ", v: 2)], [line("deux", v: 8)]],
                                             lineSpacing: 6)
        XCTAssertEqual(out.map(\.plainText), ["un", "deux"])
        XCTAssertEqual(percents(out), [14, 8])
    }

    /// The first cue says how the lines are placed. Hung from the cue's
    /// position, they all are — a later cue's own positions would leave the
    /// stack half placed.
    func testMergeIntoAnUnplacedCueDropsTheOthersPositions() {
        let out = InlineStyling.joiningLines(of: [[line("un")], [line("deux", v: 8)]], lineSpacing: 6)
        XCTAssertEqual(percents(out), [nil, nil])
        XCTAssertFalse(InlineStyling.linesArePartlyPlaced(out))
    }

    func testMergeOfOneCueIsThatCue() {
        let cue = [line("un", v: 14), line("deux", v: 8)]
        XCTAssertEqual(InlineStyling.joiningLines(of: [cue], lineSpacing: 6), cue)
        XCTAssertEqual(InlineStyling.joiningLines(of: []), [])
    }
}
