import XCTest
@testable import AlphaSubLanguage
@testable import AlphaSubCore

/// Dialogue-aware layout: a mid-text dialogue dash (after sentence-terminal
/// punctuation, before an uppercase word) is a speaker change. Two speakers
/// never share a line: either one dash-led line per speaker (when it fits) or
/// one cue per speaker with the dashes dropped (when it doesn't).
final class DialogueLayoutTests: XCTestCase {

    private let fr = SubtitleLinter.functionWords(for: "fr")

    // MARK: Speaker segmentation

    func testTwoSpeakersDetected() {
        XCTAssertEqual(
            DialogueLayout.speakerSegments("- Tu m'as poussé ! - Pardon ?"),
            ["Tu m'as poussé !", "Pardon ?"])
    }

    func testSegmentsSpanExistingLineBreaks() {
        XCTAssertEqual(
            DialogueLayout.speakerSegments("- Juste parce que t'as retrouvé\nun bateau de pêche. - MDR."),
            ["Juste parce que t'as retrouvé un bateau de pêche.", "MDR."])
    }

    func testFirstSpeakerWithoutDash() {
        XCTAssertEqual(
            DialogueLayout.speakerSegments("Tu m'as poussé ! - Pardon ?"),
            ["Tu m'as poussé !", "Pardon ?"])
    }

    func testHyphenatedWordIsNotASpeakerChange() {
        XCTAssertEqual(
            DialogueLayout.speakerSegments("Tu as vu Jean-Pierre ?").count, 1)
    }

    func testDashWithoutPrecedingPunctuationIsNotASpeakerChange() {
        // Dash-as-punctuation ("Paris - Marseille"): no finished utterance
        // before the dash → not a dialogue.
        XCTAssertEqual(
            DialogueLayout.speakerSegments("La ligne Paris - Marseille est fermée.").count, 1)
    }

    func testDashBeforeLowercaseIsNotASpeakerChange() {
        XCTAssertEqual(
            DialogueLayout.speakerSegments("- Tu m'as poussé ! - pardon ?").count, 1)
    }

    func testThreeSpeakers() {
        XCTAssertEqual(
            DialogueLayout.speakerSegments("- Oui. - Non. - Peut-être."),
            ["Oui.", "Non.", "Peut-être."])
    }

    // MARK: Layout — case 1: fits, one dash-led line per speaker

    func testSingleCueWhenEachSpeakerFitsALine() {
        // Screenshot case 1: "- Tu m'as poussé ! - Pardon ?" (29 chars, one
        // line) → two dash-led lines in the same cue.
        let result = DialogueLayout.layout(
            "- Tu m'as poussé ! - Pardon ?",
            cplLimit: 37, maxLines: 2, functionCategories: fr)
        XCTAssertEqual(result, .singleCue("- Tu m'as poussé !\n- Pardon ?"))
    }

    func testAlreadyCorrectDialogueIsStable() {
        let text = "- Tu m'as poussé !\n- Pardon ?"
        let result = DialogueLayout.layout(
            text, cplLimit: 37, maxLines: 2, functionCategories: fr)
        XCTAssertEqual(result, .singleCue(text))   // unchanged → caller sees no-op
    }

    func testDashAddedToFirstSpeakerWhenMissing() {
        let result = DialogueLayout.layout(
            "Tu m'as poussé ! - Pardon ?",
            cplLimit: 37, maxLines: 2, functionCategories: fr)
        XCTAssertEqual(result, .singleCue("- Tu m'as poussé !\n- Pardon ?"))
    }

    // MARK: Layout — case 2: doesn't fit, split into one cue per speaker

    func testSplitWhenFirstSpeakerOverflowsLine() {
        // Screenshot case 2: speaker 1's sentence needs two lines by itself,
        // so the exchange can't fit maxLines → one cue per speaker, dashes
        // dropped.
        let result = DialogueLayout.layout(
            "- Juste parce que t'as retrouvé\nun bateau de pêche. - MDR.",
            cplLimit: 37, maxLines: 2, functionCategories: fr)
        guard case .split(let texts) = result else {
            return XCTFail("expected .split, got \(result)")
        }
        XCTAssertEqual(texts.count, 2)
        XCTAssertEqual(texts[1], "MDR.")
        XCTAssertFalse(texts[0].hasPrefix("-"), "dialogue dash must be dropped")
        XCTAssertFalse(texts[1].hasPrefix("-"), "dialogue dash must be dropped")
        // Speaker 1 is re-wrapped within the CPL budget.
        XCTAssertTrue(texts[0].split(separator: "\n").allSatisfy { $0.count <= 37 })
        XCTAssertEqual(
            texts[0].replacingOccurrences(of: "\n", with: " "),
            "Juste parce que t'as retrouvé un bateau de pêche.")
    }

    func testSplitWhenMoreSpeakersThanLines() {
        let result = DialogueLayout.layout(
            "- Oui. - Non. - Peut-être.",
            cplLimit: 37, maxLines: 2, functionCategories: fr)
        guard case .split(let texts) = result else {
            return XCTFail("expected .split, got \(result)")
        }
        XCTAssertEqual(texts, ["Oui.", "Non.", "Peut-être."])
    }

    func testNotDialogueFallsThrough() {
        XCTAssertEqual(
            DialogueLayout.layout("Une phrase toute simple.",
                                  cplLimit: 37, maxLines: 2, functionCategories: fr),
            .notDialogue)
    }

    // MARK: Split timings

    func testSplitTimingsProportionalWithGap() {
        // 100-frame cue, texts of 50 and 4 chars, 2-frame gap.
        let t = DialogueLayout.splitTimings(
            startFrames: 1000, endFrames: 1100, gapFrames: 2, textLengths: [50, 4])
        XCTAssertEqual(t.count, 2)
        XCTAssertEqual(t[0].start, 1000)
        XCTAssertEqual(t[1].end, 1100)                    // original out preserved
        XCTAssertEqual(t[1].start - t[0].end, 2)          // configured gap
        // Boundary ≈ 50/54 of the span.
        XCTAssertEqual(t[1].start, 1000 + Int64((50.0 / 54.0 * 100).rounded()))
        XCTAssertLessThan(t[0].end, t[1].start)
    }

    func testSplitTimingsDegenerateSpanStaysOrdered() {
        let t = DialogueLayout.splitTimings(
            startFrames: 10, endFrames: 12, gapFrames: 2, textLengths: [10, 10])
        XCTAssertEqual(t.count, 2)
        for cue in t { XCTAssertGreaterThan(cue.end, cue.start) }
        XCTAssertLessThanOrEqual(t[0].end, t[1].start)
    }

    // MARK: Linter detection

    func testLinterFlagsTwoSpeakersOnOneLine() {
        let profile = SubtitleProfile.default(for: "fr", context: .cinema)
        let sub = Subtitle(
            startTime: Timecode(h: 0, m: 1, s: 4, f: 4, frameRate: .fps24),
            endTime: Timecode(h: 0, m: 1, s: 6, f: 2, frameRate: .fps24),
            textBlocks: [TextBlock(plainText: "- Tu m'as poussé ! - Pardon ?")])
        let issues = SubtitleLinter.contentIssues(
            for: sub, cueNumber: 10, trackIndex: 0,
            thresholds: LintThresholds(), profile: profile)
        XCTAssertTrue(issues.contains { $0.category == .dialogueDash },
                      "mid-line speaker change must be flagged")
    }

    func testLinterDoesNotFlagCorrectDialogue() {
        let profile = SubtitleProfile.default(for: "fr", context: .cinema)
        let sub = Subtitle(
            startTime: Timecode(h: 0, m: 1, s: 4, f: 4, frameRate: .fps24),
            endTime: Timecode(h: 0, m: 1, s: 6, f: 2, frameRate: .fps24),
            textBlocks: [TextBlock(plainText: "- Tu m'as poussé !\n- Pardon ?")])
        let issues = SubtitleLinter.contentIssues(
            for: sub, cueNumber: 10, trackIndex: 0,
            thresholds: LintThresholds(), profile: profile)
        XCTAssertFalse(issues.contains { $0.category == .dialogueDash })
    }
}
