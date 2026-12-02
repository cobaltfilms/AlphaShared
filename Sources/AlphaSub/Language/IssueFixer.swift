import Foundation
import AlphaSubCore

/// Turning a flagged issue back into a correct cue.
///
/// The linter that *finds* these problems has lived here for a long time; the
/// code that *resolves* them sat on the view model in the app target, where no
/// test could reach it. That split is worth undoing on its own, but it also had
/// a practical cost: a fix has to satisfy the very rule that flagged the cue,
/// and the two halves could drift apart with nothing to notice.
///
/// Everything here is a pure function over cues and thresholds. Deciding
/// whether to apply the result, taking the undo snapshot and telling the user
/// when a fix is impossible all stay with the caller.
public enum IssueFixer {

    // MARK: Layout

    /// Re-lay-out one cue to fit `cplLimit` and `maxLines`.
    ///
    /// Returns the cue(s) that should replace it, or `nil` when the text is
    /// already correct — which the caller uses to leave the document (and the
    /// undo stack) alone.
    ///
    /// Only the line breaks change. Inline styling, each line's language and
    /// each line's own position are carried across by `InlineStyling`, and
    /// every other field of the cue is copied as it is. `lineSpacing` is the
    /// track's gap between stacked lines (`LayoutConsensus.lineSpacing`), used
    /// when a single individually-positioned line becomes two.
    ///
    /// A bilingual cue — lines in more than one language — is returned as
    /// `nil`: it is two lines, one per language, by rule, and re-wrapping would
    /// join the two languages and break the result somewhere else.
    ///
    /// Scripts written without spaces (Chinese, Japanese, Thai) are returned
    /// as `nil` too — a word breaker has nothing to break them on and would
    /// only join their lines with a space — and so are sung lines (`♪`, `#`),
    /// whose breaks follow the lyric.
    ///
    /// Dialogue that cannot fit is *split* rather than squeezed, and the split
    /// halves are timed in proportion to their length with the configured gap
    /// between them — unless that would leave a part on screen for less than
    /// `minimumFrames`, in which case the cue stays one cue with its speakers
    /// on their own lines: a reply shown for two frames is worse than a long
    /// line. The first replacement keeps the original cue's identity so
    /// selection and review notes survive the fix; the rest are new cues.
    public static func layoutFixedCues(
        for subtitle: Subtitle,
        cplLimit: Int,
        maxLines: Int,
        gapFrames: Int,
        functionCategories: SubtitleLinter.FunctionWordCategories,
        lineSpacing: Double? = nil,
        minimumFrames: Int64 = 0
    ) -> [Subtitle]? {
        guard layoutObstacle(for: subtitle) == nil else { return nil }
        let text = subtitle.plainText
        let lines = max(1, maxLines)

        func relaid(_ newText: String) -> [TextBlock] {
            InlineStyling.applyRewrittenText(newText, to: subtitle.textBlocks, lineSpacing: lineSpacing)
        }

        switch DialogueLayout.layout(text, cplLimit: cplLimit, maxLines: lines,
                                     functionCategories: functionCategories) {
        case .singleCue(let fixed):
            guard fixed != text else { return nil }
            var copy = subtitle
            copy.textBlocks = relaid(fixed)
            return [copy]

        case .split(let texts):
            guard texts.count >= 2 else { return nil }
            let frameRate = subtitle.startTime.frameRate
            let timings = DialogueLayout.splitTimings(
                startFrames: subtitle.startTime.totalFrames,
                endFrames: subtitle.endTime.totalFrames,
                gapFrames: Int64(max(0, gapFrames)),
                textLengths: texts.map(\.count))
            // No room to give every speaker a readable cue: keep one cue.
            if timings.contains(where: { $0.end - $0.start < max(1, minimumFrames) }) {
                let kept = DialogueLayout.rewrap(text, cplLimit: cplLimit, maxLines: lines,
                                                 functionCategories: functionCategories)
                guard kept != text else { return nil }
                var copy = subtitle
                copy.textBlocks = relaid(kept)
                return [copy]
            }
            // Each speaker's cue takes its own stretch of the original's styled
            // characters, in order — two speakers saying the same word must
            // not end up sharing one of them's styling.
            let pieces = InlineStyling.dividing(subtitle.textBlocks, into: texts,
                                                lineSpacing: lineSpacing)
            return zip(pieces, timings).enumerated().map { index, pair in
                let (blocks, timing) = pair
                var copy = subtitle
                copy.id = index == 0 ? subtitle.id : UUID()
                copy.startTime = Timecode(totalFrames: timing.start, frameRate: frameRate)
                copy.endTime = Timecode(totalFrames: timing.end, frameRate: frameRate)
                copy.textBlocks = blocks
                return copy
            }

        case .notDialogue:
            let fixed = LineWrapper.rewrap(text, cplLimit: cplLimit, maxLines: lines,
                                           functionCategories: functionCategories)
            guard fixed != text else { return nil }
            var copy = subtitle
            copy.textBlocks = relaid(fixed)
            return [copy]
        }
    }

    /// Why a cue's lines are not the fixer's to move.
    public enum LayoutObstacle: Equatable, Sendable {
        /// One line per language: re-wrapping would join the two.
        case bilingual
        /// Written without spaces between words; a word breaker cannot wrap it.
        case unspacedScript
        /// Sung lines are broken by the lyric.
        case lyrics
        /// Several dash-led lines that are not speakers: the line breaks are
        /// the list's structure.
        case list
    }

    /// The reason `layoutFixedCues` leaves this cue alone whatever the
    /// limits, or `nil` when it is free to re-wrap it. A caller that got
    /// `nil` back from the fixer reads this to say why.
    public static func layoutObstacle(for subtitle: Subtitle) -> LayoutObstacle? {
        if Set(subtitle.textBlocks.map(\.language)).count > 1 { return .bilingual }
        let text = subtitle.plainText
        if text.unicodeScalars.contains(where: Self.isUnspacedScript) { return .unspacedScript }
        let sourceLines = text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if sourceLines.count > 1,
           sourceLines.contains(where: { $0.hasPrefix("\u{266A}") || $0.hasPrefix("\u{266B}") || $0.hasPrefix("#") }) {
            return .lyrics
        }
        let dashLed = sourceLines.filter { line in
            guard let first = line.first else { return false }
            return first == "-" || first == "\u{2013}" || first == "\u{2014}"
        }
        if dashLed.count >= 2, DialogueLayout.speakerSegments(text).count < 2 { return .list }
        return nil
    }

    /// Scripts written without spaces between words.
    private static func isUnspacedScript(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E00...0x0E7F,        // Thai
             0x3040...0x30FF,        // Hiragana, Katakana
             0x3400...0x4DBF,        // CJK extension A
             0x4E00...0x9FFF,        // CJK unified ideographs
             0xF900...0xFAFF:        // CJK compatibility ideographs
            return true
        default:
            return false
        }
    }

    // MARK: Duration

    /// Why a duration fix could not be applied.
    public enum DurationFixFailure: Error, Equatable {
        /// The cue already satisfies the threshold — nothing to do.
        case alreadyWithinThreshold
        /// The category is not a duration problem.
        case notADurationIssue
        /// The following cue starts too soon to make room. The user has to move
        /// something; silently leaving the cue short is what made this look
        /// like a fix button that does nothing.
        case noRoomBeforeNextCue
    }

    /// The out-time a too-short or too-long cue should get.
    ///
    /// A short cue is never extended past the next cue's in-point minus the
    /// configured gap, so the fix cannot introduce an overlap. When there is
    /// not enough room to reach the minimum the cue is left alone and
    /// `.noRoomBeforeNextCue` says so, rather than moving it a little and
    /// leaving it still flagged.
    public static func durationFixedEnd(
        for subtitles: [Subtitle],
        at index: Int,
        category: CueIssue.Category,
        thresholds: LintThresholds
    ) -> Result<Timecode, DurationFixFailure> {
        guard subtitles.indices.contains(index) else { return .failure(.notADurationIssue) }
        let subtitle = subtitles[index]
        let frameRate = subtitle.startTime.frameRate
        let duration = subtitle.endTime.seconds - subtitle.startTime.seconds

        let target: Timecode
        switch category {
        case .shortDuration:
            let minimum = thresholds.minDurationSeconds
            guard duration < minimum - 0.0005 else { return .failure(.alreadyWithinThreshold) }
            // In frames, rounded up: a minimum reached by flooring seconds is a
            // frame short, and the cue stays flagged after its own fix.
            var wanted = Timecode(
                totalFrames: subtitle.startTime.totalFrames
                    + Timecode.framesCovering(minimum, frameRate: frameRate),
                frameRate: frameRate)
            if index + 1 < subtitles.count {
                let cap = subtitles[index + 1].startTime.totalFrames - Int64(thresholds.gapFrames)
                if wanted.totalFrames > cap {
                    wanted = Timecode(totalFrames: max(subtitle.endTime.totalFrames, cap),
                                      frameRate: frameRate)
                }
            }
            target = wanted

        case .longDuration:
            let maximum = thresholds.maxDurationSeconds
            guard duration > maximum + 0.0005 else { return .failure(.alreadyWithinThreshold) }
            target = Timecode(
                totalFrames: subtitle.startTime.totalFrames
                    + Timecode.framesWithin(maximum, frameRate: frameRate),
                frameRate: frameRate)

        default:
            return .failure(.notADurationIssue)
        }

        guard target.totalFrames != subtitle.endTime.totalFrames else {
            return .failure(.noRoomBeforeNextCue)
        }
        return .success(target)
    }

    // MARK: Reading speed

    /// The out-time that brings a cue flagged for its reading speed down to
    /// the CPS limit, counting characters exactly as the linter does.
    ///
    /// Only the out-time moves: the in-time is where the line is spoken, and
    /// a subtitle that appears before its speech is a worse fault than a fast
    /// one. The cue is never extended past the next cue's in-point minus the
    /// gap, nor past the maximum duration. When that room is short of the
    /// limit, the cue still gets all of it as long as the result is no longer
    /// flagged (the linter allows 20 % over the limit); when even that is out
    /// of reach the cue is left alone and `.noRoomBeforeNextCue` says so,
    /// rather than half-fixing it and leaving it flagged.
    public static func readingSpeedFixedEnd(
        for subtitles: [Subtitle],
        at index: Int,
        thresholds: LintThresholds
    ) -> Result<Timecode, DurationFixFailure> {
        guard subtitles.indices.contains(index), thresholds.cpsLimit > 0 else {
            return .failure(.notADurationIssue)
        }
        let subtitle = subtitles[index]
        let frameRate = subtitle.startTime.frameRate
        let characters = Double(SubtitleLinter.stripInlineMarkup(subtitle.plainText).count)
        let duration = subtitle.endTime.seconds - subtitle.startTime.seconds
        guard duration > 0, characters / duration > thresholds.cpsLimit * 1.20 else {
            return .failure(.alreadyWithinThreshold)
        }
        let start = subtitle.startTime.totalFrames
        var end = start + Timecode.framesCovering(characters / thresholds.cpsLimit, frameRate: frameRate)
        if thresholds.maxDurationSeconds > 0 {
            end = min(end, start + Timecode.framesWithin(thresholds.maxDurationSeconds, frameRate: frameRate))
        }
        if index + 1 < subtitles.count {
            end = min(end, subtitles[index + 1].startTime.totalFrames - Int64(thresholds.gapFrames))
        }
        guard end > subtitle.endTime.totalFrames else { return .failure(.noRoomBeforeNextCue) }
        let seconds = Double(end - start) / frameRate.value
        guard characters / seconds <= thresholds.cpsLimit * 1.20 + 1e-9 else {
            return .failure(.noRoomBeforeNextCue)
        }
        return .success(Timecode(totalFrames: end, frameRate: frameRate))
    }
}
