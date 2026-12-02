import Foundation

// MARK: - DialogueCueComposer
//
// The shared subtitle-segmentation rules used by BOTH "Improve by Context"
// (`SubtitleContextImprover.improveWindow`) and the transcription cue builder
// (`SubtitleCueBuilder` in dialogue mode), so generated and improved subtitles
// segment identically.
//
// The rules:
//   * Cue boundaries fall on whole sentences — a cue never cuts a sentence in
//     half (long sentences are split into multiple cues on word boundaries).
//   * A question pairs with its immediately-following answer into a single
//     two-line, dash-led dialogue cue, provided both fit on a line and the
//     answer follows closely in time. Every other sentence is its own cue.
//   * Lines are laid out by the syntax-aware `LineWrapper`.
//
// This type is intentionally string/timing based (no `Subtitle` dependency) so
// it can live in AlphaSubLanguage alongside `LineWrapper`/`SubtitleLinter` and
// be reused across modules.
public struct DialogueCueComposer: Sendable {

    /// A sentence with the time span it occupies in the media.
    public struct TimedSentence: Sendable {
        public var text: String
        public var startSeconds: Double
        public var endSeconds: Double
        /// Who says it, when the transcript knows (diarization). Two
        /// sentences by the same known speaker are not an exchange.
        public var speaker: String?
        public init(text: String, startSeconds: Double, endSeconds: Double, speaker: String? = nil) {
            self.text = text
            self.startSeconds = startSeconds
            self.endSeconds = endSeconds
            self.speaker = speaker
        }
    }

    /// One composed cue: its rendered lines and time span.
    public struct ComposedCue: Sendable {
        public var lines: [String]
        public var startSeconds: Double
        public var endSeconds: Double
        public var isDialogue: Bool
    }

    // MARK: - Rules (shared with improveWindow)

    /// Split text into sentences, keeping terminal punctuation attached. A
    /// boundary is `.`/`!`/`?` followed by whitespace or end-of-text, so
    /// decimals ("19.30") and mid-token dots don't split — and neither does
    /// the full stop of a title ("M. Dupont", "Dr. Smith").
    public static func splitSentences(_ text: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        let chars = Array(text)
        for (i, ch) in chars.enumerated() {
            current.append(ch)
            if ch == "." || ch == "!" || ch == "?" {
                let next = i + 1 < chars.count ? chars[i + 1] : " "
                if (next == " " || next == "\n"),
                   !(ch == "." && closesTitle(current, before: chars, at: i + 1)) {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { sentences.append(trimmed) }
                    current = ""
                }
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { sentences.append(tail) }
        return sentences
    }

    /// The full stop that ends `text` belongs to a title whose name is the
    /// next word in `chars` from `index`.
    private static func closesTitle(_ text: String, before chars: [Character], at index: Int) -> Bool {
        guard index < chars.count else { return false }
        let rest = chars[index...].drop(while: { $0 == " " || $0 == "\n" })
        let nextWord = String(rest.prefix(while: { $0 != " " && $0 != "\n" }))
        return LineEnd.isTitle(text, before: nextWord)
    }

    public static func isQuestion(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
    }

    /// What a dialogue line starts with. Its width counts against the line.
    public static let dialogueMarker = "- "

    /// Whether a question and the following sentence should form one dialogue
    /// cue: both fit on a single line *with their dash*. (Callers add a
    /// time-gap guard.)
    public static func shouldPair(question: String, answer: String, maxCPL: Int) -> Bool {
        isQuestion(question)
            && question.count + dialogueMarker.count <= maxCPL
            && answer.count + dialogueMarker.count <= maxCPL
    }

    /// The two dash-led lines of a question/answer dialogue cue.
    public static func dialogueLines(question: String, answer: String) -> [String] {
        [dialogueMarker + question, dialogueMarker + answer]
    }

    /// Whether `text` really lays out inside the cue budget — at most
    /// `maxLines` lines, none longer than `maxCPL`.
    ///
    /// `text.count <= maxLines * maxCPL` is NOT the same question and was
    /// the source of over-long cues: 78 characters "fit" a 2 × 42 budget on
    /// paper, but if the only word boundary near the middle falls at 33
    /// characters the second line comes out at 44 and blows the CPL limit.
    /// Anything that fails this must be split across cues instead.
    public static func fitsCueBudget(
        _ text: String, maxCPL: Int, maxLines: Int, language: String?
    ) -> Bool {
        let lines = statementLines(text, maxCPL: maxCPL, maxLines: maxLines, language: language)
        return lines.count <= maxLines && !lines.contains { $0.count > maxCPL }
    }

    /// Break `text` into the fewest consecutive chunks that each lay out
    /// inside the cue budget (≤ `maxLines` lines of ≤ `maxCPL`). Splits only
    /// on word boundaries and never drops a word: a single word longer than
    /// the budget becomes its own chunk rather than being truncated.
    public static func chunksFittingCueBudget(
        _ text: String, maxCPL: Int, maxLines: Int, language: String?,
        preferSingleLine: Bool = false
    ) -> [String] {
        // Aiming at one line simply means chunking against a one-line budget:
        // the text still wraps to `maxLines` if a chunk can't be cut smaller
        // (one very long word), so nothing is ever dropped or overflowed.
        let targetLines = preferSingleLine ? 1 : maxLines
        let budget = max(maxCPL, targetLines * maxCPL)
        // The wrapper's units, not bare words: punctuation typed with a space
        // before it ("Tu viens ?") must not open a chunk of its own.
        let words = LineWrapper.units(of: text)
        guard !words.isEmpty else { return [] }
        var chunks: [String] = []
        var cur = ""
        for w in words {
            if cur.isEmpty {
                cur = w
                continue
            }
            let candidate = cur + " " + w
            // The character count is a cheap pre-filter; the layout check is
            // what actually keeps every line within CPL.
            if candidate.count <= budget,
               fitsCueBudget(candidate, maxCPL: maxCPL, maxLines: targetLines, language: language) {
                cur = candidate
            } else {
                chunks.append(cur)
                cur = w
            }
        }
        if !cur.isEmpty { chunks.append(cur) }
        return chunks
    }

    /// A single statement laid out to the CPL/line budget.
    public static func statementLines(
        _ text: String, maxCPL: Int, maxLines: Int, language: String?
    ) -> [String] {
        let categories = SubtitleLinter.functionWords(for: language)
        let flat = text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let wrapped = LineWrapper.rewrap(
            flat, cplLimit: maxCPL, maxLines: maxLines, functionCategories: categories)
        return wrapped.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    // MARK: - Timed composition (for the transcription cue builder)

    /// Turn timed transcript segments (word- or window-level) into sentences
    /// with interpolated timing. A continuous char→time map makes this work
    /// uniformly whether segments are individual words (precise per-char time)
    /// or whole VAD windows (time interpolated within the window).
    public static func timedSentences(
        fromSegments segs: [(text: String, start: Double, end: Double)]
    ) -> [TimedSentence] {
        timedSentences(fromSpeakerSegments: segs.map { ($0.text, $0.start, $0.end, nil) })
    }

    /// As `timedSentences(fromSegments:)`, with each segment's speaker. A
    /// sentence takes the speaker of the segment it starts in.
    public static func timedSentences(
        fromSpeakerSegments segs: [(text: String, start: Double, end: Double, speaker: String?)]
    ) -> [TimedSentence] {
        guard !segs.isEmpty else { return [] }
        var chars: [Character] = []
        var times: [Double] = []
        var speakers: [String?] = []
        for (si, seg) in segs.enumerated() {
            let t = Array(seg.text)
            let n = max(t.count, 1)
            let span = max(0, seg.end - seg.start)
            for (ci, ch) in t.enumerated() {
                chars.append(ch)
                times.append(seg.start + (Double(ci) / Double(n)) * span)
                speakers.append(seg.speaker)
            }
            if si < segs.count - 1 {
                chars.append(" ")
                times.append(seg.end)
                speakers.append(seg.speaker)
            }
        }

        var out: [TimedSentence] = []
        var startIdx = 0
        func flush(_ endIdx: Int) {
            defer { startIdx = endIdx + 1 }
            guard endIdx >= startIdx else { return }
            // Trim leading/trailing whitespace so the cue's start/end times
            // come from its first/last REAL character — not a separator space
            // (which is timed at the previous segment's end, and would make a
            // sentence look adjacent to the prior one).
            var a = startIdx
            while a <= endIdx, chars[a] == " " || chars[a] == "\n" { a += 1 }
            var b = endIdx
            while b >= a, chars[b] == " " || chars[b] == "\n" { b -= 1 }
            guard a <= b else { return }
            out.append(TimedSentence(
                text: String(chars[a...b]),
                startSeconds: times[a],
                endSeconds: times[b],
                speaker: speakers[a]))
        }
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "." || ch == "!" || ch == "?" {
                let next = i + 1 < chars.count ? chars[i + 1] : " "
                if (next == " " || next == "\n"),
                   !(ch == "." && closesTitle(String(chars[startIdx...i]), before: chars, at: i + 1)) {
                    flush(i)
                }
            }
            i += 1
        }
        if startIdx < chars.count { flush(chars.count - 1) }
        return out
    }

    /// Compose timed sentences into cues using the dialogue rules: pair a
    /// question with its close-following answer; split over-long sentences
    /// across cues; everything else is one sentence per cue.
    public static func compose(
        sentences: [TimedSentence],
        maxCPL: Int,
        maxLines: Int,
        language: String?,
        maxPairGapSeconds: Double = 2.5,
        preferSingleLine: Bool = false
    ) -> [ComposedCue] {
        let targetLines = preferSingleLine ? 1 : maxLines
        let budget = max(maxCPL, targetLines * maxCPL)
        var cues: [ComposedCue] = []
        var i = 0
        while i < sentences.count {
            let cur = sentences[i]
            // Question + answer → one dialogue cue, when close in time.
            if i + 1 < sentences.count {
                let nxt = sentences[i + 1]
                let gap = nxt.startSeconds - cur.endSeconds
                // Someone answering: the same known speaker carrying on is
                // not an exchange and takes no dashes.
                let sameSpeaker = cur.speaker != nil && cur.speaker == nxt.speaker
                if shouldPair(question: cur.text, answer: nxt.text, maxCPL: maxCPL),
                   gap <= maxPairGapSeconds, !sameSpeaker {
                    cues.append(ComposedCue(
                        lines: dialogueLines(question: cur.text, answer: nxt.text),
                        startSeconds: cur.startSeconds,
                        endSeconds: nxt.endSeconds,
                        isDialogue: true))
                    i += 2
                    continue
                }
            }
            // A sentence that fits the budget is one cue; otherwise split it.
            // "Fits" means it actually lays out within maxLines × maxCPL —
            // a character count alone lets over-long lines through.
            if cur.text.count <= budget,
               fitsCueBudget(cur.text, maxCPL: maxCPL, maxLines: targetLines, language: language) {
                cues.append(ComposedCue(
                    lines: statementLines(cur.text, maxCPL: maxCPL, maxLines: maxLines, language: language),
                    startSeconds: cur.startSeconds,
                    endSeconds: cur.endSeconds,
                    isDialogue: false))
            } else {
                cues.append(contentsOf: splitLongSentence(
                    cur, budget: budget, maxCPL: maxCPL, maxLines: maxLines,
                    language: language, preferSingleLine: preferSingleLine))
            }
            i += 1
        }
        return cues
    }

    /// Split an over-long sentence into multiple cues on word boundaries,
    /// distributing its time span proportionally by character length.
    private static func splitLongSentence(
        _ sentence: TimedSentence, budget: Int, maxCPL: Int, maxLines: Int, language: String?,
        preferSingleLine: Bool = false
    ) -> [ComposedCue] {
        let chunks = chunksFittingCueBudget(
            sentence.text, maxCPL: maxCPL, maxLines: maxLines, language: language,
            preferSingleLine: preferSingleLine)
        guard !chunks.isEmpty else { return [] }

        let totalChars = max(1, chunks.reduce(0) { $0 + $1.count })
        let span = max(0.2, sentence.endSeconds - sentence.startSeconds)
        var cues: [ComposedCue] = []
        var cursor = sentence.startSeconds
        for (idx, chunk) in chunks.enumerated() {
            let frac = Double(chunk.count) / Double(totalChars)
            let end = (idx == chunks.count - 1) ? sentence.endSeconds : cursor + frac * span
            cues.append(ComposedCue(
                lines: statementLines(chunk, maxCPL: maxCPL, maxLines: maxLines, language: language),
                startSeconds: cursor,
                endSeconds: max(end, cursor + 0.1),
                isDialogue: false))
            cursor = end
        }
        return cues
    }
}
