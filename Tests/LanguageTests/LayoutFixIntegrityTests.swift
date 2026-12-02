import XCTest
import AlphaSubCore
@testable import AlphaSubLanguage

/// A layout fix changes where lines break. It must not change who is
/// speaking, how the cue is styled, which language a line is in, or where a
/// DCP line sits — the text-integrity contract in
/// `docs/FORMAT_ASSISTANT_REFERENCE.md` §1.
final class LayoutFixIntegrityTests: XCTestCase {

    private let fps: FrameRate = .fps24
    private let fr = SubtitleLinter.functionWords(for: "fr")

    private func cue(_ blocks: [TextBlock]) -> Subtitle {
        Subtitle(startTime: Timecode(totalFrames: 0, frameRate: fps),
                 endTime: Timecode(totalFrames: 96, frameRate: fps),
                 textBlocks: blocks)
    }

    private func fix(_ subtitle: Subtitle, cpl: Int = 40, maxLines: Int = 2,
                     lineSpacing: Double? = nil) -> [Subtitle]? {
        IssueFixer.layoutFixedCues(for: subtitle, cplLimit: cpl, maxLines: maxLines,
                                   gapFrames: 2, functionCategories: fr,
                                   lineSpacing: lineSpacing)
    }

    // MARK: - Speakers

    /// A line that starts with a dash is a speaker, whatever follows the dash.
    /// These all fit one line and used to be joined into it.
    func testDashLedLinesAreNeverJoined() {
        let cues = [
            "- Tu viens ?\n- 5 minutes.",
            "- Tu viens ?\n- oui, j'arrive.",
            "- Et alors ?\n- \u{2026}rien.",
            "- Il a dit quoi ?\n- \"Non.\"",
        ]
        for text in cues {
            XCTAssertEqual(DialogueLayout.speakerSegments(text).count, 2, text)
            XCTAssertEqual(
                DialogueLayout.layout(text, cplLimit: 40, maxLines: 2, functionCategories: fr),
                .singleCue(text), text)
            XCTAssertNil(fix(cue(text.components(separatedBy: "\n").map { TextBlock(plainText: $0) })),
                         "already correct, must be left alone: \(text)")
        }
    }

    /// The cue's own dash is kept: an en dash stays an en dash, and the
    /// no-space hyphen stays without its space.
    func testTheCuesOwnDashStyleIsKept() {
        XCTAssertEqual(
            DialogueLayout.layout("\u{2013} Tu m'as poussé ! \u{2013} Pardon ?",
                                  cplLimit: 37, maxLines: 2, functionCategories: fr),
            .singleCue("\u{2013} Tu m'as poussé !\n\u{2013} Pardon ?"))
        XCTAssertEqual(
            DialogueLayout.layout("-Are you coming? -In a minute.",
                                  cplLimit: 37, maxLines: 2, functionCategories: fr),
            .singleCue("-Are you coming?\n-In a minute."))
        let enDash = "\u{2013} Tu m'as poussé !\n\u{2013} Pardon ?"
        XCTAssertEqual(
            DialogueLayout.layout(enDash, cplLimit: 37, maxLines: 2, functionCategories: fr),
            .singleCue(enDash))
    }

    /// A dash at the start of a line is not always a speaker: an aside, a
    /// negative number, a list. Without a dash on the first line or a finished
    /// sentence before it there is no evidence of a second voice. Such a cue
    /// is prose: it may be re-wrapped like any other, but it never gains a
    /// dash on its first line and is never split into one cue per line.
    func testALineOpeningDashWithoutEvidenceIsNotASpeaker() {
        for text in ["Il est parti hier soir\n\u{2013} enfin, je crois.",
                     "La température est de\n-5 degrés."] {
            XCTAssertEqual(DialogueLayout.speakerSegments(text).count, 1, text)
            let fixed = fix(cue(text.components(separatedBy: "\n").map { TextBlock(plainText: $0) }))
            XCTAssertLessThanOrEqual(fixed?.count ?? 1, 1, "never split: \(text)")
            if let out = fixed?.first?.plainText {
                XCTAssertEqual(out.replacingOccurrences(of: "\n", with: " "),
                               text.replacingOccurrences(of: "\n", with: " "),
                               "only the line break may change")
            }
        }
        // Several dash-led lines under a heading are a list, not prose and not
        // dialogue: left exactly as written.
        let list = "Ingredients:\n- flour\n- eggs"
        XCTAssertEqual(DialogueLayout.speakerSegments(list).count, 1)
        XCTAssertNil(fix(cue(list.components(separatedBy: "\n").map { TextBlock(plainText: $0) })))
    }

    /// Some house styles (Dutch, Flemish, Nordic) dash the second speaker
    /// only. A cue already laid out one speaker per line keeps each line's
    /// own marker, including none.
    func testASecondSpeakerOnlyDashIsLeftAsWritten() {
        let text = "Kom je?\n-Over een minuutje."
        XCTAssertEqual(DialogueLayout.speakerSegments(text).count, 2)
        XCTAssertEqual(DialogueLayout.layout(text, cplLimit: 40, maxLines: 2, functionCategories: fr),
                       .singleCue(text))
        XCTAssertEqual(DialogueLayout.rewrap(text, cplLimit: 40, maxLines: 2, functionCategories: fr), text)
    }

    /// A second speaker whose marker is missing is still a second speaker:
    /// the two are never joined on one line.
    func testAnUnmarkedReplyIsNotJoinedToTheFirstSpeaker() {
        let text = "- Bonjour.\nÇa va ?"
        XCTAssertEqual(DialogueLayout.speakerSegments(text).count, 2)
        XCTAssertNil(fix(cue(text.components(separatedBy: "\n").map { TextBlock(plainText: $0) })))
    }

    /// Splitting an exchange must not leave a reply on screen for two frames.
    /// When a piece cannot reach the minimum, the cue stays one cue.
    func testASplitThatWouldFlashACueIsRefused() throws {
        let original = cue([TextBlock(plainText: "- Je ne veux plus jamais te revoir ici, compris ?"),
                            TextBlock(plainText: "- Non.")])       // 96 frames at 24 fps
        var short = original
        short.endTime = Timecode(totalFrames: 24, frameRate: fps)

        let fixed = IssueFixer.layoutFixedCues(for: short, cplLimit: 42, maxLines: 2, gapFrames: 2,
                                               functionCategories: fr, minimumFrames: 15)
        XCTAssertLessThanOrEqual(fixed?.count ?? 1, 1, "a 2-frame reply is not a subtitle")

        // With room for both, the split still happens, and each part is long enough.
        var long = original
        long.endTime = Timecode(totalFrames: 240, frameRate: fps)
        let split = try XCTUnwrap(IssueFixer.layoutFixedCues(
            for: long, cplLimit: 42, maxLines: 2, gapFrames: 2,
            functionCategories: fr, minimumFrames: 15))
        XCTAssertEqual(split.count, 2)
        for part in split {
            XCTAssertGreaterThanOrEqual(part.endTime.totalFrames - part.startTime.totalFrames, 15)
        }
    }

    /// A speaker who needs two lines keeps them when the cue has room: the
    /// one-cue re-wrap must not flatten a valid three-line exchange into an
    /// over-long line.
    func testOneCueRewrapWrapsEachSpeakerWithinTheLimit() {
        let text = "- Je ne sais pas si tu as bien compris\nce que je voulais dire.\n- Si."
        let out = DialogueLayout.rewrap(text, cplLimit: 42, maxLines: 3, functionCategories: fr)
        XCTAssertTrue(out.components(separatedBy: "\n").allSatisfy { $0.count <= 42 }, out)
        XCTAssertTrue(out.hasSuffix("\n- Si."), out)
    }

    /// Scripts written without spaces cannot be re-wrapped by a word breaker,
    /// and sung lines are laid out by the lyric: both are left alone.
    func testUnspacedScriptsAndLyricsAreLeftAlone() {
        for text in ["こんにちは\nさようなら", "\u{266A} La la la \u{266A}\n\u{266A} Da da da \u{266A}"] {
            XCTAssertNil(fix(cue(text.components(separatedBy: "\n").map { TextBlock(plainText: $0) })), text)
        }
    }

    /// A cue the fixer will not touch says why, so the app does not have to
    /// guess ("every re-wrap would break a syntactic unit" was never true of
    /// these).
    func testACueLeftAloneNamesItsObstacle() {
        func obstacle(_ lines: [TextBlock]) -> IssueFixer.LayoutObstacle? {
            IssueFixer.layoutObstacle(for: cue(lines))
        }
        XCTAssertEqual(obstacle([TextBlock(plainText: "Bonjour.", language: "fr"),
                                 TextBlock(plainText: "Goedendag.", language: "nl")]), .bilingual)
        XCTAssertEqual(obstacle([TextBlock(plainText: "こんにちは")]), .unspacedScript)
        XCTAssertEqual(obstacle([TextBlock(plainText: "\u{266A} La la la \u{266A}"),
                                 TextBlock(plainText: "\u{266A} Da da da \u{266A}")]), .lyrics)
        XCTAssertEqual(obstacle([TextBlock(plainText: "Ingredients:"), TextBlock(plainText: "- flour"),
                                 TextBlock(plainText: "- eggs")]), .list)
        XCTAssertNil(obstacle([TextBlock(plainText: "- Tu viens ?"), TextBlock(plainText: "- Non.")]))
        XCTAssertNil(obstacle([TextBlock(plainText: "Je ne voulais vraiment pas lui prendre sa voiture.")]))
    }

    /// A hyphenated word broken at a line end is not a speaker.
    func testAContinuationLineIsNotASpeaker() {
        XCTAssertEqual(DialogueLayout.speakerSegments("Il est parti hier\navec Jean-Pierre.").count, 1)
    }

    // MARK: - Styling

    func testRewrapKeepsInlineStyling() throws {
        let original = cue([TextBlock(segments: [
            TextSegment(text: "Je ne voulais vraiment pas ", style: []),
            TextSegment(text: "lui prendre", style: .italic),
            TextSegment(text: " sa belle voiture rouge.", style: []),
        ])])
        let fixed = try XCTUnwrap(fix(original))
        XCTAssertEqual(fixed.count, 1)
        XCTAssertEqual(InlineStyling.markup(of: fixed[0].textBlocks).replacingOccurrences(of: "\n", with: " "),
                       "Je ne voulais vraiment pas <i>lui prendre</i> sa belle voiture rouge.")
        XCTAssertGreaterThan(fixed[0].textBlocks.count, 1)
        XCTAssertFalse(fixed[0].textBlocks.contains { $0.plainText.contains("\n") },
                       "one block per display line")
    }

    func testSplittingASpeakerExchangeKeepsEachSpeakersStyling() throws {
        let original = cue([TextBlock(segments: [
            TextSegment(text: "- Je ne voulais vraiment pas lui prendre sa voiture. - ", style: []),
            TextSegment(text: "Casablanca", style: .italic),
            TextSegment(text: " passe ce soir à la télévision.", style: []),
        ])])
        let fixed = try XCTUnwrap(fix(original))
        XCTAssertEqual(fixed.count, 2, "neither speaker fits a dash-led line: one cue each")
        XCTAssertFalse(fixed[0].hasCustomFormatting)
        XCTAssertTrue(InlineStyling.markup(of: fixed[1].textBlocks).hasPrefix("<i>Casablanca</i>"))
    }

    // MARK: - Per-line attributes

    /// A bilingual cue is exactly two lines, one per language. Re-wrapping it
    /// would join the two languages and re-break the result.
    func testBilingualCuesAreLeftAlone() {
        let original = cue([
            TextBlock(plainText: "Je ne voulais vraiment pas lui prendre sa belle voiture rouge.", language: "fr"),
            TextBlock(plainText: "Ik wilde zijn mooie rode auto echt niet afnemen van hem.", language: "nl"),
        ])
        XCTAssertNil(fix(original))
    }

    func testRewrapRestacksIndividuallyPositionedLines() throws {
        let original = cue([
            TextBlock(plainText: "Je ne voulais vraiment pas lui prendre sa belle voiture rouge.",
                      verticalPosition: .percentage(9)),
        ])
        let fixed = try XCTUnwrap(fix(original, lineSpacing: 6))
        XCTAssertEqual(fixed[0].textBlocks.map(\.verticalPosition), [.percentage(15), .percentage(9)])
    }

    /// Nothing but the text changes on the cue itself.
    func testEveryOtherFieldOfTheCueIsUntouched() throws {
        var original = cue([TextBlock(plainText: "Je ne voulais vraiment pas lui prendre sa belle voiture rouge.")])
        original.useCustomPosition = true
        original.verticalPosition = .percentage(80)
        original.isForced = true
        original.isAI = true
        original.speaker = "MARIE"
        original.spotNumber = 42
        let fixed = try XCTUnwrap(fix(original))[0]

        var expected = original
        expected.textBlocks = fixed.textBlocks
        XCTAssertEqual(fixed, expected)
    }
}
