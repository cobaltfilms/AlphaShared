import XCTest
import AlphaSubCore

/// Styling one word rather than a whole cue.
///
/// The model could always hold it — a line is a list of styled segments — but
/// nothing could address part of a cue, and the editor rebuilt every line from
/// plain text on each keystroke, which flattened imported styling to nothing.
/// These are the rules that make a selection-scoped toggle behave.
final class InlineStylingTests: XCTestCase {

    private func segs(_ parts: (String, TextStyle)...) -> [TextSegment] {
        parts.map { TextSegment(text: $0.0, style: $0.1) }
    }

    // MARK: - Toggling a range

    /// The headline case: italicise one word out of a line.
    func testItalicisingOneWordSplitsTheLine() {
        let line = [TextBlock(plainText: "Il a dit non hier.")]
        let range = 9..<12   // "non"
        let out = InlineStyling.toggleStyle(.italic, in: range, of: line)

        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].segments.map(\.text), ["Il a dit ", "non", " hier."])
        XCTAssertEqual(out[0].segments.map(\.style), [[], .italic, []])
        XCTAssertEqual(out[0].plainText, "Il a dit non hier.", "the text itself must not change")
    }

    /// Toggling the same range again takes it off, and the line coalesces back
    /// to a single segment rather than leaving three identical ones behind.
    func testTogglingBackRemovesTheStyleAndMergesTheRuns() {
        let line = [TextBlock(plainText: "Il a dit non hier.")]
        let italic = InlineStyling.toggleStyle(.italic, in: 9..<12, of: line)
        let plain = InlineStyling.toggleStyle(.italic, in: 9..<12, of: italic)

        XCTAssertEqual(plain[0].segments.count, 1)
        XCTAssertEqual(plain[0].segments[0].style, [])
        XCTAssertEqual(plain[0].plainText, "Il a dit non hier.")
    }

    /// A partly-styled selection turns the whole selection on — the rule every
    /// text editor uses, and the one that makes a second press feel like "make
    /// it all italic" rather than "invert".
    func testPartlyStyledSelectionTurnsTheWholeSelectionOn() {
        let line = [TextBlock(segments: segs(("Il a dit ", []), ("non", .italic), (" hier.", [])))]
        let out = InlineStyling.toggleStyle(.italic, in: 0..<18, of: line)

        XCTAssertEqual(out[0].segments.count, 1)
        XCTAssertEqual(out[0].segments[0].style, .italic)
    }

    /// Bold and italic are separate bits: styling a word bold must not disturb
    /// an italic that overlaps it.
    func testStylesCompose() {
        let line = [TextBlock(segments: segs(("Il a dit ", []), ("non", .italic), (" hier.", [])))]
        let out = InlineStyling.toggleStyle(.bold, in: 9..<12, of: line)

        XCTAssertEqual(out[0].segments.map(\.text), ["Il a dit ", "non", " hier."])
        XCTAssertEqual(out[0].segments[1].style, [.italic, .bold])
    }

    /// A selection spanning the line break styles both lines and keeps them two
    /// blocks — one `TextBlock` per display line is the invariant every
    /// exporter relies on.
    func testSelectionAcrossTheLineBreakKeepsOneBlockPerLine() {
        let cue = [TextBlock(plainText: "Bonjour Anne,"), TextBlock(plainText: "comment vas-tu ?")]
        // "Anne," + newline + "comment"
        let out = InlineStyling.toggleStyle(.italic, in: 8..<21, of: cue)

        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out[0].segments.map(\.text), ["Bonjour ", "Anne,"])
        XCTAssertEqual(out[0].segments[1].style, .italic)
        XCTAssertEqual(out[1].segments.map(\.text), ["comment", " vas-tu ?"])
        XCTAssertEqual(out[1].segments[0].style, .italic)
    }

    /// An empty selection is the caret sitting somewhere, not a request to
    /// style the character next to it.
    func testEmptySelectionChangesNothing() {
        let line = [TextBlock(plainText: "Il a dit non hier.")]
        XCTAssertEqual(InlineStyling.toggleStyle(.italic, in: 5..<5, of: line), line)
    }

    /// A range past the end is clamped rather than trapped — selections arrive
    /// from AppKit, one SwiftUI update behind the model.
    func testOutOfRangeSelectionIsClamped() {
        let line = [TextBlock(plainText: "Non.")]
        let out = InlineStyling.toggleStyle(.italic, in: 2..<99, of: line)
        XCTAssertEqual(out[0].segments.map(\.text), ["No", "n."])
        XCTAssertEqual(out[0].segments[1].style, .italic)
    }

    /// Colour is scoped the same way as weight and slant.
    func testColorAppliesToJustTheSelection() {
        let line = [TextBlock(plainText: "JOHN: Enfin.")]
        let out = InlineStyling.setColor(.cyan, in: 0..<5, of: line)
        XCTAssertEqual(out[0].segments.map(\.text), ["JOHN:", " Enfin."])
        XCTAssertEqual(out[0].segments[0].color, .cyan)
        XCTAssertNil(out[0].segments[1].color)
    }

    // MARK: - Runs

    func testRunsTileThePlainTextInOrder() {
        let cue = [TextBlock(segments: segs(("Il a dit ", []), ("non", .italic), (" hier.", [])))]
        let runs = InlineStyling.runs(of: cue)

        XCTAssertEqual(runs.map(\.range), [0..<9, 9..<12, 12..<18])
        XCTAssertEqual(runs.map(\.style), [[], .italic, []])
        XCTAssertEqual(InlineStyling.plainText(cue).count, 18)
    }

    /// The newline between two lines is part of the coordinate space, so a run
    /// on the second line is offset by it.
    func testRunOffsetsCountTheLineBreak() {
        let cue = [TextBlock(plainText: "Oui."),
                   TextBlock(segments: segs(("Non", .italic), (".", [])))]
        let runs = InlineStyling.runs(of: cue)
        XCTAssertEqual(runs.first(where: { $0.style == .italic })?.range, 5..<8)
    }

    // MARK: - Editing the text underneath the styling

    /// Typing at the end of a cue must not flatten an italic earlier in it.
    /// This is the regression the whole feature turns on: the editor hands back
    /// a whole `String`, and rebuilding lines from it dropped every style.
    func testTypingPreservesExistingStyling() {
        let cue = [TextBlock(segments: segs(("Il a dit ", []), ("non", .italic), (" hier", [])))]
        let out = InlineStyling.applyPlainText("Il a dit non hier.", to: cue)

        XCTAssertEqual(out[0].segments.map(\.text), ["Il a dit ", "non", " hier."])
        XCTAssertEqual(out[0].segments[1].style, .italic)
    }

    /// Text typed immediately after a styled run joins it — the same rule a
    /// text view uses for its own typing attributes, so what the editor draws
    /// and what the model stores agree.
    func testInsertionInheritsThePrecedingCharacter() {
        let cue = [TextBlock(segments: segs(("Il a dit ", []), ("non", .italic)))]
        let out = InlineStyling.applyPlainText("Il a dit nonon", to: cue)

        XCTAssertEqual(out[0].segments.map(\.text), ["Il a dit ", "nonon"])
        XCTAssertEqual(out[0].segments[1].style, .italic)
    }

    /// Inserting at the very start has nothing before it, so it takes the style
    /// of what follows.
    func testInsertionAtTheStartInheritsWhatFollows() {
        let cue = [TextBlock(segments: segs(("non", .italic)))]
        let out = InlineStyling.applyPlainText("Anon", to: cue)
        XCTAssertEqual(out[0].segments.count, 1)
        XCTAssertEqual(out[0].segments[0].style, .italic)
    }

    /// Deleting inside an unstyled run leaves the styled one alone.
    func testDeletionKeepsTheStyledRun() {
        let cue = [TextBlock(segments: segs(("Il a dit ", []), ("non", .italic), (" hier.", [])))]
        let out = InlineStyling.applyPlainText("Il a dit non.", to: cue)

        XCTAssertEqual(out[0].segments.map(\.text), ["Il a dit ", "non", "."])
        XCTAssertEqual(out[0].segments[1].style, .italic)
    }

    /// Pressing Return splits the cue into two blocks, and the styling follows
    /// the text onto the second line.
    func testPressingReturnSplitsIntoTwoBlocksKeepingStyle() {
        let cue = [TextBlock(segments: segs(("Oui. ", []), ("Non.", .italic)))]
        let out = InlineStyling.applyPlainText("Oui.\nNon.", to: cue)

        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out[0].plainText, "Oui.")
        XCTAssertEqual(out[1].plainText, "Non.")
        XCTAssertEqual(out[1].segments[0].style, .italic)
    }

    /// A line's language and per-line position belong to the line, not to its
    /// text: editing the words must not strip a bilingual tag or the Vposition
    /// an imported DCP line carries.
    func testLineLanguageAndPositionSurviveAnEdit() {
        let cue = [TextBlock(segments: segs(("Bonjour", [])),
                             language: LanguageCode("fr"),
                             verticalPosition: VerticalPosition.percentage(14),
                             horizontalPosition: HorizontalPosition.centered)]
        let out = InlineStyling.applyPlainText("Bonjour !", to: cue)

        XCTAssertEqual(out[0].language?.rawValue, "fr")
        XCTAssertEqual(out[0].verticalPosition, VerticalPosition.percentage(14))
        XCTAssertEqual(out[0].horizontalPosition, HorizontalPosition.centered)
    }

    /// Accented and non-ASCII text: character offsets, not UTF-16 units, and
    /// not byte counts. A cue full of accents is the normal case in French.
    func testAccentedTextUsesCharacterOffsets() {
        let line = [TextBlock(plainText: "Élève, où es-tu ?")]
        let out = InlineStyling.toggleStyle(.italic, in: 0..<5, of: line)
        XCTAssertEqual(out[0].segments.map(\.text), ["Élève", ", où es-tu ?"])
        XCTAssertEqual(out[0].segments[0].style, .italic)
    }

    func testEmojiIsNotSplitMidCharacter() {
        let line = [TextBlock(plainText: "Bravo 👏 !")]
        let out = InlineStyling.toggleStyle(.bold, in: 6..<7, of: line)
        XCTAssertEqual(out[0].segments.map(\.text), ["Bravo ", "👏", " !"])
        XCTAssertEqual(out[0].plainText, "Bravo 👏 !")
    }

    // MARK: - Uniformity

    func testStyleIsUniformOnlyWhenEveryCharacterHasIt() {
        let cue = [TextBlock(segments: segs(("Il a dit ", []), ("non", .italic)))]
        XCTAssertTrue(InlineStyling.styleIsUniform(.italic, in: 9..<12, of: cue))
        XCTAssertFalse(InlineStyling.styleIsUniform(.italic, in: 0..<12, of: cue))
        XCTAssertFalse(InlineStyling.styleIsUniform(.italic, in: 5..<5, of: cue))
    }

    // MARK: - What the caret is sitting in

    /// The formatting bar used to report "any segment in the cue is italic",
    /// which cannot tell one italicised word from a wholly italic cue and lit
    /// the Italic button while the caret sat in roman text.
    func testCaretReadsTheCharacterBeforeIt() {
        // "Il a dit |non| hier." — italic run at 9..<12.
        let cue = [TextBlock(segments: segs(("Il a dit ", []), ("non", .italic), (" hier.", [])))]

        // Caret just after the "n" of "non" — inside the italic run.
        XCTAssertTrue(InlineStyling.styleIsUniform(
            .italic, in: InlineStyling.probeRange(for: 12..<12, in: cue), of: cue))
        // Caret in the roman text that follows.
        XCTAssertFalse(InlineStyling.styleIsUniform(
            .italic, in: InlineStyling.probeRange(for: 15..<15, in: cue), of: cue))
        // Caret at the very start reads forward — there is nothing behind it.
        XCTAssertFalse(InlineStyling.styleIsUniform(
            .italic, in: InlineStyling.probeRange(for: 0..<0, in: cue), of: cue))
    }

    /// A selection reads as itself: lit only when the whole selection is
    /// styled, so a press reliably means "make all of this italic".
    func testSelectionReadsAsItself() {
        let cue = [TextBlock(segments: segs(("Il a dit ", []), ("non", .italic), (" hier.", [])))]
        XCTAssertTrue(InlineStyling.styleIsUniform(
            .italic, in: InlineStyling.probeRange(for: 9..<12, in: cue), of: cue))
        XCTAssertFalse(InlineStyling.styleIsUniform(
            .italic, in: InlineStyling.probeRange(for: 0..<12, in: cue), of: cue))
    }

    /// No selection at all means the whole cue — the same scope a toggle then
    /// applies to, so the button still predicts what a press does.
    func testNoSelectionReadsTheWholeCue() {
        let allItalic = [TextBlock(segments: segs(("Tout en italique", .italic)))]
        let partly = [TextBlock(segments: segs(("Il a dit ", []), ("non", .italic)))]
        XCTAssertEqual(InlineStyling.probeRange(for: nil, in: allItalic), 0..<16)
        XCTAssertTrue(InlineStyling.styleIsUniform(
            .italic, in: InlineStyling.probeRange(for: nil, in: allItalic), of: allItalic))
        XCTAssertFalse(InlineStyling.styleIsUniform(
            .italic, in: InlineStyling.probeRange(for: nil, in: partly), of: partly))
    }

    func testUniformColorFollowsTheProbe() {
        let cue = [TextBlock(segments: [
            TextSegment(text: "JOHN:", style: [], color: .cyan),
            TextSegment(text: " Enfin.", style: []),
        ])]
        XCTAssertEqual(InlineStyling.uniformColor(in: 0..<5, of: cue), .cyan)
        XCTAssertNil(InlineStyling.uniformColor(in: 5..<12, of: cue))
        XCTAssertNil(InlineStyling.uniformColor(in: 0..<12, of: cue), "mixed colours report none")
    }

    /// A cue with no text at all must not trap on an empty probe.
    func testProbeOnAnEmptyCueIsEmpty() {
        let empty = [TextBlock(plainText: "")]
        XCTAssertTrue(InlineStyling.probeRange(for: 0..<0, in: empty).isEmpty)
        XCTAssertFalse(InlineStyling.styleIsUniform(
            .italic, in: InlineStyling.probeRange(for: 0..<0, in: empty), of: empty))
    }

    // MARK: - Markup

    func testMarkupShowsTagsPerRun() {
        let cue = [TextBlock(segments: segs(("Il a dit ", []), ("non", .italic), (" hier.", [])))]
        XCTAssertEqual(InlineStyling.markup(of: cue), "Il a dit <i>non</i> hier.")
    }

    func testMarkupNestsCombinedStyles() {
        let cue = [TextBlock(segments: segs(("a", [.italic, .bold])))]
        XCTAssertEqual(InlineStyling.markup(of: cue), "<i><b>a</b></i>")
    }

    /// Unstyled text is untouched — the list shows the cue, not a tag soup.
    func testMarkupOfPlainTextIsPlainText() {
        let cue = [TextBlock(plainText: "Bonjour Anne,"), TextBlock(plainText: "comment vas-tu ?")]
        XCTAssertEqual(InlineStyling.markup(of: cue), "Bonjour Anne,\ncomment vas-tu ?")
    }
}
