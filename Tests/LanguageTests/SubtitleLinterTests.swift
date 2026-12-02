import XCTest
@testable import AlphaSubLanguage
import AlphaSubCore

final class SubtitleLinterTests: XCTestCase {

    private let fr = FrameRate.fps25

    private func tc(_ seconds: Double) -> Timecode {
        Timecode.fromSeconds(seconds, frameRate: fr)
    }

    private func cue(_ text: String, _ start: Double, _ end: Double) -> Subtitle {
        Subtitle(startTime: tc(start), endTime: tc(end), textBlocks: [TextBlock(plainText: text)])
    }

    private func lint(_ subs: [Subtitle],
                      _ thresholds: LintThresholds = LintThresholds(),
                      lang: String? = "en") -> [CueIssue] {
        SubtitleLinter.lint(subtitles: subs, trackIndex: 0, thresholds: thresholds, languageTag: lang)
    }

    // MARK: Line length

    func testLineLengthOverLimitIsFlagged() {
        let long = String(repeating: "a", count: 50)
        let issues = lint([cue(long, 0, 3)], LintThresholds(cplLimit: 42))
        XCTAssertTrue(issues.contains { $0.category == .lineLength })
    }

    func testLineWithinLimitIsClean() {
        let issues = lint([cue("Short and sweet.", 0, 3)], LintThresholds(cplLimit: 42))
        XCTAssertFalse(issues.contains { $0.category == .lineLength })
    }

    // MARK: Line count

    func testTooManyLinesFlagged() {
        let issues = lint([cue("one\ntwo\nthree", 0, 3)], LintThresholds(maxLines: 2))
        XCTAssertTrue(issues.contains { $0.category == .lineCount })
    }

    // MARK: Weak break

    func testWeakBreakAfterArticle() {
        let issues = lint([cue("Here is the\nbig red house.", 0, 3)])
        XCTAssertTrue(issues.contains { $0.category == .weakBreak })
    }

    func testNoWeakBreakAfterContentWord() {
        let issues = lint([cue("Here is a house\nthat is red.", 0, 3)])
        XCTAssertFalse(issues.contains { $0.category == .weakBreak })
    }

    func testWeakBreakIsLanguageAware() {
        // "le" is a French article; with French it's a weak break.
        let frIssues = lint([cue("Voici le\ngrand chien.", 0, 3)], lang: "fr")
        XCTAssertTrue(frIssues.contains { $0.category == .weakBreak })
    }

    // MARK: Balance / orphan

    /// Real lopsided two-liner (no terminal punctuation, total > 50 chars)
    /// must still be flagged.
    func testUnbalancedLinesFlagged() {
        let long = "This is a very long second line that runs on and on, with a lot of words to fill it out"
        XCTAssertGreaterThan(long.count, 50)
        let text = "Hi\n\(long)"
        XCTAssertGreaterThan(text.count, 50)
        let issues = lint([cue(text, 0, 5)], LintThresholds(cplLimit: 80))
        XCTAssertTrue(issues.contains { $0.category == .balance },
                      "expected balance flag on lopsided non-sentence split, got: \(issues.map { $0.message })")
    }

    /// A genuine orphan: long first line, single short non-sentence word on
    /// the second line. The carve-outs must not catch this.
    func testOrphanWordFlagged() {
        let long = "This is a fairly long first line that has a lot of words in it"
        XCTAssertGreaterThan(long.count, 25)
        let text = "\(long)\nHi"
        let issues = lint([cue(text, 0, 5)], LintThresholds(cplLimit: 80))
        XCTAssertTrue(issues.contains { $0.category == .orphan },
                      "expected orphan flag, got: \(issues.map { $0.message })")
    }

    // MARK: Timing

    func testShortDurationFlagged() {
        // Long cue (well over the 25-char short-interjection carve-out)
        // shown for only 0.5s — genuinely too short per ATAA 16-frame min.
        let text = "This is a fairly long first line that takes some time to read."
        let issues = lint([cue(text, 0, 0.5)], LintThresholds(minDurationSeconds: 1.0))
        XCTAssertTrue(issues.contains { $0.category == .shortDuration })
    }

    func testLongDurationFlagged() {
        let issues = lint([cue("Lingering.", 0, 15)], LintThresholds(maxDurationSeconds: 12))
        XCTAssertTrue(issues.contains { $0.category == .longDuration })
    }

    func testGapTooSmallFlagged() {
        // Two cues 1 frame apart, minimum gap 4 frames.
        let a = Subtitle(startTime: tc(0), endTime: Timecode(totalFrames: 50, frameRate: fr),
                         textBlocks: [TextBlock(plainText: "First.")])
        let b = Subtitle(startTime: Timecode(totalFrames: 51, frameRate: fr), endTime: tc(5),
                         textBlocks: [TextBlock(plainText: "Second.")])
        let issues = lint([a, b], LintThresholds(gapFrames: 4))
        XCTAssertTrue(issues.contains { $0.category == .gap })
    }

    func testOverlapFlaggedAsError() {
        let a = Subtitle(startTime: tc(0), endTime: Timecode(totalFrames: 60, frameRate: fr),
                         textBlocks: [TextBlock(plainText: "First.")])
        let b = Subtitle(startTime: Timecode(totalFrames: 50, frameRate: fr), endTime: tc(5),
                         textBlocks: [TextBlock(plainText: "Second.")])
        let issues = lint([a, b])
        let overlap = issues.first { $0.category == .overlap }
        XCTAssertNotNil(overlap)
        XCTAssertEqual(overlap?.severity, .error)
    }

    func testCleanCuePair() {
        let a = cue("Nice and tidy.", 0, 3)
        let b = cue("Second one here.", 4, 7)
        let issues = lint([a, b])
        XCTAssertTrue(issues.isEmpty, "expected no issues, got \(issues.map { $0.category })")
    }

    // MARK: - Reading speed

    func testReadingSpeedFlagged() {
        // 30 characters in 1 second → 30 cps, well above any profile default.
        let fast = String(repeating: "x", count: 30)
        let issues = lint([cue(fast, 0, 1)], LintThresholds(cpsLimit: 17))
        XCTAssertTrue(issues.contains { $0.category == .readingSpeed })
    }

    func testReadingSpeedNotFlaggedWhenCalm() {
        let slow = String(repeating: "x", count: 10)
        let issues = lint([cue(slow, 0, 5)], LintThresholds(cpsLimit: 17))
        XCTAssertFalse(issues.contains { $0.category == .readingSpeed })
    }

    // MARK: - Forbidden characters (ATAA)

    func testATAProfileForbidsSemicolonsAndParens() {
        // SubtitleProfile.frCinema forbids ; ( ) [ ]
        let profile = SubtitleProfile.frCinema
        let thresholds = LintThresholds(profile: profile, frameRate: fr)
        let issues = lint([cue("Une phrase; et (suite).", 0, 3)],
                          thresholds, lang: "fr")
        XCTAssertTrue(issues.contains { $0.category == .forbiddenChars })
    }

    func testEnglishProfileForbidsNothing() {
        let profile = SubtitleProfile.enNetflix
        let thresholds = LintThresholds(profile: profile, frameRate: fr)
        let issues = lint([cue("A line; with (parens).", 0, 3)],
                          thresholds, lang: "en")
        XCTAssertFalse(issues.contains { $0.category == .forbiddenChars })
    }

    // MARK: - Ellipsis continuation

    func testATAProfileFlagsTrailingEllipsis() {
        // Long cue (over the 25-char short-hesitation carve-out) ending
        // in "…" — genuinely looks like a sentence fragment that will
        // continue into the next cue, which is what the linter is
        // supposed to catch.
        let profile = SubtitleProfile.frCinema
        let thresholds = LintThresholds(profile: profile, frameRate: fr)
        let longCue = "Je voulais te dire que la réunion de demain est reportée\u{2026}"
        XCTAssertGreaterThan(longCue.count, 25)
        let issues = lint([cue(longCue, 0, 3)], thresholds, lang: "fr")
        XCTAssertTrue(issues.contains { $0.category == .ellipsisContinuation })
    }

    // MARK: - Function-word categories

    func testWeakBreakIsCategoryAware() {
        // "the" at end of line 1, with a content word on line 2 → the
        // message should distinguish it as an article break.
        let issues = lint([cue("Here is the\nbig red house.", 0, 3)], lang: "en")
        let weak = issues.first { $0.category == .weakBreak }
        XCTAssertNotNil(weak)
        XCTAssertTrue(weak?.message.contains("article") ?? false,
                      "expected article message, got: \(weak?.message ?? "")")
    }

    func testConjunctionAtLineEndUsesConjunctionMessage() {
        // English "and" at end of line → message should say "conjunction"
        // not "article".
        let issues = lint([cue("He and\nshe left.", 0, 3)], lang: "en")
        let weak = issues.first { $0.category == .weakBreak }
        XCTAssertNotNil(weak)
        XCTAssertTrue(weak?.message.contains("conjunction") ?? false,
                      "expected conjunction message, got: \(weak?.message ?? "")")
    }

    // MARK: - Balance / orphan false-positive regressions

    /// "Bonne chance." / "Je vous attends sur le quai." is an ATAA-style
    /// two-sentence split. Both lines are complete sentences, the total
    /// is short, and the second line is intentionally longer (per the
    /// ATAA examples in docs/SUBTITLE_REFORMATTING_RULES.md §5.3). The
    /// linter must NOT flag "Lines are uneven".
    func testBalanceNotFlaggedWhenBothLinesAreCompleteSentences() {
        let text = "Bonne chance.\nJe vous attends sur le quai."
        let issues = lint([cue(text, 0, 3)], lang: "fr")
        XCTAssertFalse(issues.contains { $0.category == .balance },
                       "expected no balance flag on two-sentence split, got: \(issues.map { $0.message })")
    }

    /// "Belle mer. Bon vent." / "Entrez." is a short cue
    /// where line 2 is a single hyphenated word standing on its own as a
    /// complete utterance. The linter must NOT flag "A line is a single
    /// word on its own".
    func testOrphanNotFlaggedWhenShortLineIsCompleteUtterance() {
        let text = "Belle mer. Bon vent.\nEntrez."
        let issues = lint([cue(text, 0, 3)], lang: "fr")
        XCTAssertFalse(issues.contains { $0.category == .orphan },
                       "expected no orphan flag when the short line is a complete utterance, got: \(issues.map { $0.message })")
    }

    /// The original "single word on its own" orphan case is still flagged
    /// when the other line is a long phrase and the single word is short
    /// and NOT a complete sentence. The relaxation must not over-correct.
    func testOrphanStillFlaggedWhenTrulyOrphaned() {
        let long = "This is a very long first line that has a lot of words in it to be substantial"
        XCTAssertGreaterThan(long.count, 25)
        let text = "\(long)\nHi"   // no terminal punctuation on either line
        let issues = lint([cue(text, 0, 5)], LintThresholds(cplLimit: 80), lang: "en")
        XCTAssertTrue(issues.contains { $0.category == .orphan })
    }

    /// A real "lopsided" cue where the second line is *very* long and the
    /// first line is short but not a complete sentence must still be
    /// flagged. The sentence-completion carve-out shouldn't catch this.
    func testBalanceStillFlaggedWhenNeitherLineIsComplete() {
        // Total > 50, neither line has terminal punctuation, ratio
        // well below 0.5. Generous cpl so we test balance, not lineLength.
        let long = "word word word word word word word word word word word word word"
        XCTAssertGreaterThan(long.count, 50)
        let text = "Hi\n\(long)"
        let issues = lint([cue(text, 0, 5)], LintThresholds(cplLimit: 80), lang: "en")
        XCTAssertTrue(issues.contains { $0.category == .balance },
                      "expected balance flag on a lopsided non-sentence split, got: \(issues.map { $0.message })")
    }

    // MARK: - shouldFlagUnbalanced / shouldFlagOrphan unit tests

    func testShouldFlagUnbalancedBothLinesAreSentences() {
        XCTAssertFalse(SubtitleLinter.shouldFlagUnbalanced(
            a: "Bonne chance.", b: "Je vous attends sur le quai.",
            thresholds: LintThresholds()))
    }

    func testShouldFlagUnbalancedShortTotal() {
        XCTAssertFalse(SubtitleLinter.shouldFlagUnbalanced(
            a: "Hi.", b: "Hello there everybody.",
            thresholds: LintThresholds()))
    }

    func testShouldFlagUnbalancedLongCueNoTerminal() {
        let long = String(repeating: "word ", count: 20).trimmingCharacters(in: .whitespaces)
        XCTAssertTrue(SubtitleLinter.shouldFlagUnbalanced(
            a: "Hi", b: long,
            thresholds: LintThresholds()))
    }

    func testShouldFlagOrphanShortLineIsSentence() {
        XCTAssertFalse(SubtitleLinter.shouldFlagOrphan(
            a: "Bonjour.", b: "Comment allez-vous?",
            aWords: 1, bWords: 3))
    }

    func testShouldFlagOrphanBothLinesShort() {
        XCTAssertFalse(SubtitleLinter.shouldFlagOrphan(
            a: "Pardon.", b: "Oui.",
            aWords: 1, bWords: 1))
    }

    func testShouldFlagOrphanGenuineOrphan() {
        // Long first line, single-word second line with NO terminal
        // punctuation — true orphan.
        XCTAssertTrue(SubtitleLinter.shouldFlagOrphan(
            a: "This is a fairly long first line that has substance", b: "Hi",
            aWords: 10, bWords: 1))
    }

    // MARK: - Weak break carve-out (false-positive regressions)

    // Per ATAA / Karamitroglou §5.1.1, a line break right after a
    // sentence/clause boundary is the *preferred* break — do not flag
    // it as a weak break even when the trailing word is a function word.

    /// "Avec un vent comme ça," / "on reste au port." — "ça" is a
    /// demonstrative pronoun; the line break is right after the comma,
    /// which is a clause boundary.
    func testWeakBreakNotFlaggedWhenLineEndsInComma() {
        let text = "Avec un vent comme ça,\non reste au port."
        let issues = lint([cue(text, 0, 3)], lang: "fr")
        XCTAssertFalse(issues.contains { $0.category == .weakBreak },
                       "expected no weakBreak flag, got: \(issues.map { $0.message })")
    }

    /// "Tant qu'il le veut." / "Léa en boit 3 par jour." — "veut"
    /// is a conjugated content verb; the line break is right after the
    /// period, which is a sentence boundary.
    func testWeakBreakNotFlaggedWhenLineEndsInPeriod() {
        let text = "Tant qu'il le veut.\nLéa en boit 3 par jour."
        let issues = lint([cue(text, 0, 3)], lang: "fr")
        XCTAssertFalse(issues.contains { $0.category == .weakBreak },
                       "expected no weakBreak flag, got: \(issues.map { $0.message })")
    }

    /// "J'ai vu le" / "grand chien." — line 1 has NO terminal
    /// punctuation, ends on the article "le" (a content word follows
    /// on line 2), so the carve-out does NOT apply. This confirms the
    /// weak-break flag still fires on a *real* article stranding.
    func testWeakBreakStillFlaggedWhenLineHasNoPunctuation() {
        let text = "J'ai vu le\ngrand chien noir."
        let issues = lint([cue(text, 0, 3)], lang: "fr")
        XCTAssertTrue(issues.contains { $0.category == .weakBreak },
                      "expected weakBreak flag on incomplete clause, got: \(issues.map { $0.message })")
    }

    // MARK: - endsInBoundaryPunctuation unit tests

    func testEndsInBoundaryPunctuationRecognisesAllClauseMarks() {
        for s in [".", ",", ";", ":", "!", "?", "\u{2026}", "\u{2014}"] {
            XCTAssertTrue(SubtitleLinter.endsInBoundaryPunctuation("hello\(s)"),
                          "expected true for '\(s)'")
        }
    }

    func testEndsInBoundaryPunctuationRejectsContent() {
        for s in ["hello", "a b c", "123", ""] {
            XCTAssertFalse(SubtitleLinter.endsInBoundaryPunctuation(s),
                           "expected false for '\(s)'")
        }
    }

    // MARK: - French false-positive regressions (0.6.4)

    // weakBreak / dialogueDash / ellipsisContinuation / readingSpeed /
    // shortDuration used to fire as false positives on cues shaped like
    // these with the ATAA-cinema French profile. The linter must NOT fire
    // on them.

    /// "Avec un vent comme ça," / "on reste au port." — clause-boundary
    /// break after a comma + demonstrative pronoun; the break is at
    /// the preferred ATAA point.
    func testCommaBreakAfterPronoun() {
        let text = "Avec un vent comme ça,\non reste au port."
        let issues = lint([cue(text, 0, 3)], lang: "fr")
        XCTAssertFalse(issues.contains { $0.category == .weakBreak })
    }

    /// "Si l'une de vous veut rester," / "je ne dirai rien du tout."
    /// Reading speed and dialogue-dash were firing; both should be
    /// quiet now.
    func testConditionalClauseHasNoFalsePositives() {
        let text = "Si l'une de vous veut rester,\nje ne dirai rien du tout."
        let issues = lint([cue(text, 0, 3)], lang: "fr")
        XCTAssertFalse(issues.contains { $0.category == .weakBreak })
        XCTAssertFalse(issues.contains { $0.category == .dialogueDash })
    }

    /// "ENSUITE…" — single-word cue with trailing ellipsis; this
    /// is a hesitation / chapter marker, not a continuation marker.
    func testSingleWordEllipsisIsNotContinuation() {
        let text = "ENSUITE…"
        let issues = lint([cue(text, 0, 3)], lang: "fr")
        XCTAssertFalse(issues.contains { $0.category == .ellipsisContinuation })
    }

    /// "Ce bateau n'était pas" / "un jouet d'enfants." — line 1
    /// ends on the negation adverb "pas" (a non-auxiliary). The
    /// linter must not call it an auxiliary.
    func testPasIsNotAnAuxiliary() {
        let text = "Ce bateau n'était pas\nun jouet d'enfants."
        let issues = lint([cue(text, 0, 3)], lang: "fr")
        XCTAssertFalse(issues.contains { $0.category == .weakBreak },
                       "expected no weakBreak on 'pas', got: \(issues.map { $0.message })")
    }

    /// "Tant qu'il le veut." / "Léa en boit 3 par jour." —
    /// "veut" is a conjugated content verb (not an auxiliary); break
    /// is right after a sentence boundary.
    func testVeutIsNotAnAuxiliary() {
        let text = "Tant qu'il le veut.\nLéa en boit 3 par jour."
        let issues = lint([cue(text, 0, 3)], lang: "fr")
        XCTAssertFalse(issues.contains { $0.category == .weakBreak })
    }

    /// "Bonne chance." / "Je vous attends sur le quai." — two
    /// sentences, no weak break, no missing dialogue marker, no
    /// balance issue (carve-outs from 0.6.2 + 0.6.4 cover this).
    func testTwoShortSentences() {
        let text = "Bonne chance.\nJe vous attends sur le quai."
        let issues = lint([cue(text, 0, 3)], lang: "fr")
        XCTAssertFalse(issues.contains { $0.category == .weakBreak })
        XCTAssertFalse(issues.contains { $0.category == .dialogueDash })
        XCTAssertFalse(issues.contains { $0.category == .balance })
    }

    /// "Belle mer. Bon vent." / "Entrez." — two
    /// sentences; line 2 is a single complete utterance (not an
    /// orphan).
    func testOneWordUtteranceIsNotAnOrphan() {
        let text = "Belle mer. Bon vent.\nEntrez."
        let issues = lint([cue(text, 0, 3)], lang: "fr")
        XCTAssertFalse(issues.contains { $0.category == .weakBreak })
        XCTAssertFalse(issues.contains { $0.category == .dialogueDash })
        XCTAssertFalse(issues.contains { $0.category == .orphan })
    }

    /// "Bof…" — single-word hesitation. Must not fire
    /// ellipsisContinuation (a stand-alone "…" is a hesitation per
    /// ATAA §6.1, not a continuation marker).
    func testStandaloneHesitation() {
        let text = "Bof…"
        let issues = lint([cue(text, 0, 3)], lang: "fr")
        XCTAssertFalse(issues.contains { $0.category == .ellipsisContinuation })
    }

    // MARK: - Markup-stripping regressions (0.6.4)

    /// `<i>` markup tags should not count toward CPL or balance.
    func testInlineMarkupStrippedFromLineLength() {
        let text = "<i>Martin,</i>\n<i>le thé est servi dans le salon</i>"
        let issues = lint([cue(text, 0, 5)], lang: "fr")
        // The first line is 7 visible chars; the second is 32. Both
        // under 40. No lineLength, balance, or orphan issue should
        // fire (the second line is longer but the carve-out for
        // both-lines-sentences-applies here, both lines end in
        // punctuation).
        XCTAssertFalse(issues.contains { $0.category == .lineLength })
        XCTAssertFalse(issues.contains { $0.category == .balance })
    }

    /// A short interjection ("D'accord." at 0.6s) must not fire
    /// shortDuration even though it's under the 16-frame ATAA
    /// cinema minimum.
    func testShortInterjectionNotFlaggedShortDuration() {
        let issues = lint([cue("D'accord.", 0, 0.6)], LintThresholds(minDurationSeconds: 0.64))
        XCTAssertFalse(issues.contains { $0.category == .shortDuration },
                       "expected no shortDuration on short interjection, got: \(issues.map { $0.message })")
    }

    // MARK: - Panel category coverage

    /// The Issues panel's Breaks & Layout tab filters lint output by
    /// `SubtitleLinter.layoutPanelCategories`. That set must cover every
    /// parameter a duration preset can set (CPL, line count, min/max
    /// duration, CPS, gap), or a violation of that parameter never
    /// surfaces. This used to drop gap/overlap/reading-speed issues even
    /// though the linter emitted them.
    private func panelIssues(_ subs: [Subtitle],
                             _ thresholds: LintThresholds = LintThresholds()) -> [CueIssue] {
        lint(subs, thresholds).filter { SubtitleLinter.layoutPanelCategories.contains($0.category) }
    }

    func testPanelCategoriesCoverEveryPresetParameter() {
        let required: [CueIssue.Category] = [.lineLength, .lineCount, .shortDuration,
                                             .longDuration, .readingSpeed, .gap, .overlap]
        for category in required {
            XCTAssertTrue(SubtitleLinter.layoutPanelCategories.contains(category),
                          "\(category) is linted from a preset parameter but missing from the panel set")
        }
    }

    func testGapViolationSurvivesPanelFilter() {
        // Two cues 1 frame apart, minimum gap 4 frames.
        let a = Subtitle(startTime: tc(0), endTime: Timecode(totalFrames: 50, frameRate: fr),
                         textBlocks: [TextBlock(plainText: "First.")])
        let b = Subtitle(startTime: Timecode(totalFrames: 51, frameRate: fr), endTime: tc(5),
                         textBlocks: [TextBlock(plainText: "Second.")])
        XCTAssertTrue(panelIssues([a, b], LintThresholds(gapFrames: 4)).contains { $0.category == .gap })
    }

    func testOverlapViolationSurvivesPanelFilter() {
        let a = Subtitle(startTime: tc(0), endTime: Timecode(totalFrames: 60, frameRate: fr),
                         textBlocks: [TextBlock(plainText: "First.")])
        let b = Subtitle(startTime: Timecode(totalFrames: 50, frameRate: fr), endTime: tc(5),
                         textBlocks: [TextBlock(plainText: "Second.")])
        XCTAssertTrue(panelIssues([a, b]).contains { $0.category == .overlap })
    }

    func testMinDurationViolationSurvivesPanelFilter() {
        // Long cue (over the 40-char short-interjection carve-out) shown
        // for only 0.5s against a 1.0s preset minimum.
        let text = "This is a fairly long first line that takes some time to read."
        XCTAssertTrue(panelIssues([cue(text, 0, 0.5)], LintThresholds(minDurationSeconds: 1.0))
            .contains { $0.category == .shortDuration })
    }

    func testMaxDurationViolationSurvivesPanelFilter() {
        XCTAssertTrue(panelIssues([cue("Lingering.", 0, 15)], LintThresholds(maxDurationSeconds: 12))
            .contains { $0.category == .longDuration })
    }

    func testReadingSpeedViolationSurvivesPanelFilter() {
        // 30 characters in 1 second → 30 cps, clearly over a 17 cps preset cap.
        let fast = String(repeating: "x", count: 30)
        XCTAssertTrue(panelIssues([cue(fast, 0, 1)], LintThresholds(cpsLimit: 17))
            .contains { $0.category == .readingSpeed })
    }

    func testConformingDocumentProducesNoPanelIssues() {
        let a = cue("Nice and tidy.", 0, 3)
        let b = cue("Second one here.", 4, 7)
        XCTAssertTrue(panelIssues([a, b]).isEmpty,
                      "expected no panel issues, got \(panelIssues([a, b]).map { $0.category })")
    }

    // MARK: - False positives (register D7, D9, D10, D15)

    /// A line ending in a colon is one voice introducing what follows.
    func testAColonIsNotASpeakerTag() {
        let issues = lint([cue("Voilà ce qu'on va faire :\nOn attend la nuit.", 0, 3)], lang: "fr")
        XCTAssertFalse(issues.contains { $0.category == .dialogueDash }, "\(issues.map(\.message))")
        // A real exchange with one marker missing is still noted.
        let exchange = lint([cue("- Tu viens ?\nNon.", 0, 3)], lang: "fr")
        XCTAssertTrue(exchange.contains { $0.category == .dialogueDash })
    }

    /// "nicht" closes a German clause as often as it opens one.
    func testClauseFinalNegationsAreNotWeakBreaks() {
        for (text, lang) in [("Ich weiß es wirklich nicht\naber ich frage ihn morgen.", "de"),
                             ("Ik weet het echt niet\nmaar ik vraag het hem morgen.", "nl"),
                             ("Eu disse que não\ne ele foi embora sem falar.", "pt"),
                             ("I haven't seen him\nsince he left town last year.", "en")] {
            let issues = lint([cue(text, 0, 4)], lang: lang)
            XCTAssertFalse(issues.contains { $0.category == .weakBreak }, "\(lang): \(issues.map(\.message))")
        }
    }

    /// The French "a" carve-out (the auxiliary) does not excuse the English article.
    func testAnEnglishArticleAtLineEndIsAWeakBreak() {
        let en = lint([cue("Yesterday afternoon I saw a\nvery big dog in the garden.", 0, 4)], lang: "en")
        XCTAssertTrue(en.contains { $0.category == .weakBreak })
        let fr = lint([cue("Hier après-midi il y a\neu un accident sur la route.", 0, 4)], lang: "fr")
        XCTAssertFalse(fr.contains { $0.category == .weakBreak }, "\(fr.map(\.message))")
    }

    /// Dialogue at the bottom and a sign at the top are on screen together on purpose.
    func testCuesPlacedApartMayOverlap() {
        let dialogue = cue("Je reviens tout de suite.", 0, 3)
        var sign = cue("BOULANGERIE", 1, 4)
        sign.useCustomPosition = true
        sign.verticalPosition = .percentage(90)
        XCTAssertFalse(lint([dialogue, sign], lang: "fr").contains { $0.category == .overlap })
        // Two cues in the same place still collide.
        XCTAssertTrue(lint([dialogue, cue("Attends-moi.", 1, 4)], lang: "fr").contains { $0.category == .overlap })
    }

    /// A Return typed after the last line does not add a line.
    func testATrailingBlankLineIsNotCounted() {
        let issues = lint([cue("Première ligne\nDeuxième ligne\n", 0, 3)], lang: "fr")
        XCTAssertFalse(issues.contains { $0.category == .lineCount }, "\(issues.map(\.message))")
        XCTAssertTrue(lint([cue("Un\nDeux\nTrois", 0, 3)], lang: "fr").contains { $0.category == .lineCount })
    }
}
