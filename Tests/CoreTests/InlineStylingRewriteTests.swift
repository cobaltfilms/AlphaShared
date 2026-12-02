import XCTest
import AlphaSubCore

/// What a *tool* does to a cue, as opposed to what typing does.
///
/// Typing changes one place at a time, which `applyPlainText` recovers from the
/// common prefix and suffix. A re-wrap moves every line break at once, and a
/// typography or spelling pass edits wherever it finds something — the prefix
/// and suffix then bracket most of the cue and its styling was thrown away.
/// These tests pin the contract every Format and Assistant command relies on:
/// the text changes, and nothing else about the cue does.
final class InlineStylingRewriteTests: XCTestCase {

    private func block(_ parts: (String, TextStyle)...,
                       language: LanguageCode? = nil,
                       v: Double? = nil) -> TextBlock {
        TextBlock(segments: parts.map { TextSegment(text: $0.0, style: $0.1) },
                  language: language,
                  verticalPosition: v.map { .percentage($0) })
    }

    /// (text, style) per segment, per line — the whole shape in one value.
    private func shape(_ blocks: [TextBlock]) -> [[String]] {
        blocks.map { $0.segments.map { seg in
            seg.style.contains(.italic) ? "<i>\(seg.text)</i>" : seg.text
        } }
    }

    private func percents(_ blocks: [TextBlock]) -> [Double?] {
        blocks.map { if case .percentage(let v) = $0.verticalPosition { return v }; return nil }
    }

    // MARK: - Re-wrapping

    /// The reported case: a re-wrap must not cost the cue its italics.
    func testRewrapKeepsItalicsAcrossTheNewBreak() {
        let cue = [block(("Je ne voulais pas ", []), ("lui prendre", .italic), (" sa voiture.", []))]
        let out = InlineStyling.applyRewrittenText("Je ne voulais pas\nlui prendre sa voiture.", to: cue)

        XCTAssertEqual(shape(out), [["Je ne voulais pas"], ["<i>lui prendre</i>", " sa voiture."]])
    }

    /// Three lines folded into two: both breaks move, and the styled word in
    /// the middle — outside any common prefix or suffix — keeps its style.
    func testFoldingThreeLinesIntoTwoKeepsTheMiddleRun() {
        let cue = [block(("Elle a dit", [])),
                   block(("que ", []), ("Casablanca", .italic)),
                   block(("passait ce soir.", []))]
        let out = InlineStyling.applyRewrittenText("Elle a dit que Casablanca\npassait ce soir.", to: cue)

        XCTAssertEqual(shape(out), [["Elle a dit que ", "<i>Casablanca</i>"], ["passait ce soir."]])
    }

    /// A wholly italic cue stays wholly italic, including the space that
    /// replaces the old line break.
    func testFullyItalicCueStaysOneRunPerLine() {
        let cue = [block(("La voix off parle", .italic)), block(("depuis le début.", .italic))]
        let out = InlineStyling.applyRewrittenText("La voix off parle depuis le début.", to: cue)

        XCTAssertEqual(shape(out), [["<i>La voix off parle depuis le début.</i>"]])
    }

    /// Whitespace that lands between a styled and an unstyled word belongs to
    /// neither: it must not drag the italic run across the gap.
    func testSpaceBetweenDifferentStylesIsUnstyled() {
        let cue = [block(("Casablanca", .italic)), block(("passe ce soir.", []))]
        let out = InlineStyling.applyRewrittenText("Casablanca passe ce soir.", to: cue)

        XCTAssertEqual(shape(out), [["<i>Casablanca</i>", " passe ce soir."]])
    }

    /// The invariant every exporter relies on.
    func testNoBlockEverContainsANewline() {
        let cue = [block(("un deux trois quatre cinq six", []))]
        let out = InlineStyling.applyRewrittenText("un deux\ntrois quatre\ncinq six", to: cue)

        XCTAssertEqual(out.count, 3)
        XCTAssertFalse(out.contains { $0.plainText.contains("\n") })
        XCTAssertEqual(InlineStyling.plainText(out), "un deux\ntrois quatre\ncinq six")
    }

    func testUnchangedTextReturnsTheSameBlocks() {
        let cue = [block(("Bonjour ", []), ("monde", .italic))]
        XCTAssertEqual(InlineStyling.applyRewrittenText("Bonjour monde", to: cue), cue)
    }

    // MARK: - Edits in several places

    /// Straightening quotes touches four characters spread over the cue.
    func testEditsScatteredThroughTheCueKeepStyling() {
        let cue = [block(("\u{201C}Bonjour\u{201D} ", []), ("dit", .italic), (" \u{2018}il\u{2019}.", []))]
        let out = InlineStyling.applyRewrittenText("\"Bonjour\" dit 'il'.", to: cue)

        XCTAssertEqual(shape(out), [["\"Bonjour\" ", "<i>dit</i>", " 'il'."]])
    }

    /// A spelling correction replaces a word with one that shares no letters
    /// with it. The replacement takes the style of the word it replaces, not
    /// of the space before it.
    func testReplacedWordInheritsTheStyleOfTheWordItReplaces() {
        let cue = [block(("Il regarde ", []), ("xyz", .italic), (" ce soir.", []))]
        let out = InlineStyling.applyRewrittenText("Il regarde ABBA ce soir.", to: cue)

        XCTAssertEqual(shape(out), [["Il regarde ", "<i>ABBA</i>", " ce soir."]])
    }

    func testCorrectionInsideAStyledWordStaysStyled() {
        let cue = [block(("Voici ", []), ("Casablnaca", .italic), (".", []))]
        let out = InlineStyling.applyRewrittenText("Voici Casablanca.", to: cue)

        XCTAssertEqual(shape(out), [["Voici ", "<i>Casablanca</i>", "."]])
    }

    // MARK: - Per-line attributes

    func testSameLineCountKeepsEachLinesLanguageAndPosition() {
        let cue = [block(("Bonjour tout le monde", []), language: "fr", v: 15),
                   block(("Goedendag allemaal", []), language: "nl", v: 9)]
        let out = InlineStyling.applyRewrittenText("Bonjour à tous\nGoedendag allemaal", to: cue)

        XCTAssertEqual(out.map(\.language), ["fr", "nl"])
        XCTAssertEqual(percents(out), [15, 9])
    }

    /// DCP lines are positioned one by one. Growing the stack keeps the last
    /// line where it was and steps the others away by the cue's own spacing.
    func testAddingALineRestacksFromTheLastLine() {
        let cue = [block(("un deux trois quatre", []), v: 27), block(("cinq six sept huit", []), v: 20)]
        let out = InlineStyling.applyRewrittenText("un deux trois\nquatre cinq six\nsept huit", to: cue)

        XCTAssertEqual(percents(out), [34, 27, 20])
    }

    func testRemovingALineKeepsTheLastLinesPosition() {
        let cue = [block(("un deux", []), v: 27), block(("trois", []), v: 20)]
        let out = InlineStyling.applyRewrittenText("un deux trois", to: cue)

        XCTAssertEqual(percents(out), [20])
    }

    /// One positioned line says nothing about spacing; the caller supplies the
    /// track's (`LayoutConsensus.lineSpacing`).
    func testSingleLineGrowsByTheSuppliedSpacing() {
        let cue = [block(("un deux trois quatre", []), v: 9)]
        let out = InlineStyling.applyRewrittenText("un deux\ntrois quatre", to: cue, lineSpacing: 6)

        XCTAssertEqual(percents(out), [15, 9])
    }

    /// With no spacing to go by, a half-positioned stack is worse than none:
    /// the lines hang together from the cue's position instead.
    func testUnknownSpacingDropsPerLinePositionsRatherThanOverlap() {
        let cue = [block(("un deux trois quatre", []), v: 9)]
        let out = InlineStyling.applyRewrittenText("un deux\ntrois quatre", to: cue)

        XCTAssertEqual(percents(out), [nil, nil])
    }

    /// Percentages run from the bottom. A stack near the top of the picture
    /// hangs from its first line and grows downward; one centred on the middle
    /// stays centred. Anchoring the last line of those pushed a top-positioned
    /// cue off the top edge.
    func testTopAndCentreStacksKeepTheirOwnAnchor() {
        let top = [block(("un deux trois quatre", []), v: 90)]
        XCTAssertEqual(percents(InlineStyling.applyRewrittenText("un deux\ntrois quatre", to: top, lineSpacing: 7)),
                       [90, 83])

        let topPair = [block(("un deux", []), v: 90), block(("trois", []), v: 83)]
        XCTAssertEqual(percents(InlineStyling.applyRewrittenText("un deux trois", to: topPair)), [90])

        let centre = [block(("un deux trois", []), v: 53.5), block(("quatre cinq six", []), v: 46.5)]
        XCTAssertEqual(percents(InlineStyling.applyRewrittenText("un deux\ntrois quatre\ncinq six", to: centre)),
                       [57, 50, 43])
    }

    func testALanguageSharedByEveryLineCarriesToNewLines() {
        let cue = [block(("un deux trois quatre", []), language: "fr")]
        let out = InlineStyling.applyRewrittenText("un deux\ntrois quatre", to: cue)

        XCTAssertEqual(out.map(\.language), ["fr", "fr"])
    }

    // MARK: - Find & Replace All

    /// Replacing a word must not cost the rest of the line its styling, nor
    /// the line its language and position.
    func testFindReplaceAllKeepsStylingAndPerLineAttributes() {
        let cue = Subtitle(
            startTime: Timecode(totalFrames: 0, frameRate: .fps24),
            endTime: Timecode(totalFrames: 48, frameRate: .fps24),
            textBlocks: [block(("Il regarde ", []), ("Casablanca", .italic), (" ce soir.", []),
                               language: "fr", v: 15),
                         block(("Hij kijkt vanavond.", []), language: "nl", v: 9)])
        var doc = SubtitleDocument(tracks: [Track(name: "T", language: "fr", subtitles: [cue])])

        XCTAssertEqual(doc.findReplaceAll(search: "ce soir", replacement: "demain", matchCase: true), 1)

        let out = doc.tracks[0].subtitles[0].textBlocks
        XCTAssertEqual(shape(out), [["Il regarde ", "<i>Casablanca</i>", " demain."], ["Hij kijkt vanavond."]])
        XCTAssertEqual(out.map(\.language), ["fr", "nl"])
        XCTAssertEqual(percents(out), [15, 9])
    }

    // MARK: - Wholesale replacement (translation)

    func testReplacingAUniformlyStyledCueKeepsItsStyle() {
        let cue = [block(("I never wanted", .italic)), block(("to take his car.", .italic))]
        let out = InlineStyling.applyReplacementText("Je ne voulais pas\nlui prendre sa voiture.", to: cue)

        XCTAssertEqual(shape(out), [["<i>Je ne voulais pas</i>"], ["<i>lui prendre sa voiture.</i>"]])
    }

    /// One italic line over one plain line: with the same number of lines each
    /// keeps its own.
    func testReplacingKeepsPerLineStyleWhenTheLineCountMatches() {
        let cue = [block(("On the radio:", .italic)), block(("Stay where you are.", []))]
        let out = InlineStyling.applyReplacementText("À la radio :\nRestez où vous êtes.", to: cue)

        XCTAssertEqual(shape(out), [["<i>À la radio :</i>"], ["Restez où vous êtes."]])
    }

    /// One italic word among plain ones cannot be mapped onto different words;
    /// guessing would italicise the wrong one.
    func testReplacingAMixedCueDropsStylingRatherThanGuess() {
        let cue = [block(("He watched ", []), ("Casablanca", .italic), (" again.", []))]
        let out = InlineStyling.applyReplacementText("Il a revu Casablanca.", to: cue)

        XCTAssertEqual(shape(out), [["Il a revu Casablanca."]])
    }

    func testReplacementIsOneBlockPerLine() {
        let cue = [block(("Hello.", []))]
        let out = InlineStyling.applyReplacementText("Bonjour.\nÇa va ?", to: cue)

        XCTAssertEqual(out.map(\.plainText), ["Bonjour.", "Ça va ?"])
    }
}
