import Foundation
import AlphaSubCore

// MARK: - Dialogue Layout

/// Speaker-change–aware layout for the "Line Breaks & Layout" fixes.
///
/// A dialogue dash introduces a NEW SPEAKER when it is preceded by the end of
/// a sentence (`. ! ? …`) and followed by an uppercase-starting word:
///
///     - Tu m'as poussé ! - Pardon ?
///
/// Two speakers must never share a line (ATAA §8), so the fix is:
///   * every speaker fits on one dash-led line and the speaker count fits the
///     line budget → ONE cue, one line per speaker:
///         - Tu m'as poussé !
///         - Pardon ?
///   * otherwise (a speaker's sentence needs wrapping, or there are more
///     speakers than lines) → one cue PER speaker. The dialogue dashes are
///     dropped — a lone speaker in its own subtitle takes no dash — and each
///     cue's lines are laid out by the syntax-first `LineWrapper`.
///
/// The punctuation requirement keeps hyphenated words ("Jean-Pierre") and
/// dash-as-punctuation ("Paris - Marseille") from being read as speaker
/// changes: a new speaker can only follow a finished utterance.
///
/// That test is for a dash found *inside* a line, where it has to be told from
/// punctuation. A dash that *opens* a line is a speaker on lighter evidence,
/// because the author put it there — whatever follows it, capital or not:
///
///     - Tu viens ?
///     - 5 minutes.
///
/// Reading that second line as prose joined both speakers on one line. But
/// some evidence is still needed, or an aside (`– enfin, je crois.`), a
/// negative number (`-5 degrés.`) or a list would be taken for dialogue: the
/// cue's first line opens with a dash too, or the line before ended a
/// sentence; and a dash stuck to a digit is a minus sign.
///
/// A reply whose marker is missing (`- Bonjour.` / `Ça va ?`) is still a
/// second speaker — the linter says so — and is never joined to the first.
///
/// The fix keeps the dashes the cue already uses (`-`, `–` or `—`, with or
/// without a space after it, on both speakers or on the second only). Which is
/// right is a house rule — ATAA wants a dash and a space on every line,
/// Netflix English a hyphen and no space, Dutch practice a hyphen on the
/// second speaker only — and not something a layout fix should decide on the
/// author's behalf. Only when two speakers shared a line, so that there is no
/// layout to keep, does every speaker get the cue's marker.
public enum DialogueLayout {

    public enum Result: Equatable {
        /// No mid-text speaker change — use the plain re-wrap.
        case notDialogue
        /// The exchange fits one cue: "\n"-joined dash-led lines, one per speaker.
        case singleCue(String)
        /// The exchange must be split: one dash-free re-wrapped text per speaker.
        case split([String])
    }

    private static let dashes: Set<Character> = ["-", "\u{2013}", "\u{2014}"]
    /// Characters that can close the previous speaker's utterance (quotes and
    /// guillemets included so `…pêche.” - MDR.` still splits).
    private static let terminals: Set<Character> = [".", "!", "?", "\u{2026}", "\"", "\u{201D}", "\u{00BB}"]

    /// One speaker's utterance and the dialogue marker it was written with
    /// (the dash and the space after it, if any; empty when it had none).
    struct Speaker: Equatable {
        var marker: String
        var text: String
    }

    /// Split a cue's text into per-speaker segments, leading dashes stripped.
    /// A line that does not open a new speaker continues the previous one (the
    /// layout is being recomputed, so its line break is treated as a space).
    /// Returns a single-element array when no speaker change is found.
    public static func speakerSegments(_ text: String) -> [String] {
        speakers(text).found.map(\.text).filter { !$0.isEmpty }
    }

    /// The cue's speakers, and whether any two of them shared a line (in which
    /// case there is no per-line marker layout to preserve).
    static func speakers(_ text: String) -> (found: [Speaker], sharedALine: Bool) {
        let lines = text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let firstLine = lines.first else { return ([], false) }
        let firstLineDashed = peelMarker(firstLine).marker.isEmpty == false

        var result: [Speaker] = []
        var sharedALine = false
        for (lineIndex, line) in lines.enumerated() {
            let pieces = speakersWithinLine(line)
            if pieces.count > 1 { sharedALine = true }
            let afterSentenceEnd = lineIndex > 0 && endsSentence(lines[lineIndex - 1])
            for (pieceIndex, piece) in pieces.enumerated() {
                if pieceIndex > 0 || result.isEmpty {
                    result.append(piece)                    // mid-line change, or the cue's first words
                } else if !piece.marker.isEmpty, firstLineDashed || afterSentenceEnd {
                    result.append(piece)                    // a dash-led line, with evidence
                } else if piece.marker.isEmpty, firstLineDashed, afterSentenceEnd,
                          piece.text.first?.isUppercase == true {
                    result.append(piece)                    // a reply whose marker is missing
                } else {
                    // A continuation. A dash that was not a speaker's is text.
                    let words = piece.marker + piece.text
                    let last = result.count - 1
                    result[last].text += result[last].text.isEmpty ? words : " " + words
                }
            }
        }
        return (result.filter { !$0.text.isEmpty }, sharedALine)
    }

    /// The speakers sharing ONE line: a dash opens a new one only when it
    /// follows a space after sentence-terminal punctuation and is followed by
    /// an uppercase-starting word.
    private static func speakersWithinLine(_ line: String) -> [Speaker] {
        let chars = Array(line)
        guard !chars.isEmpty else { return [] }
        var boundaries: [Int] = []
        var i = 1
        while i < chars.count {
            if dashes.contains(chars[i]), chars[i - 1] == " ",
               endsWithTerminal(chars, before: i),
               let next = firstNonSpace(chars, from: i + 1), chars[next].isUppercase {
                boundaries.append(i)
                i = next
            }
            i += 1
        }
        var pieces: [Speaker] = []
        var start = 0
        for b in boundaries + [chars.count] {
            pieces.append(peelMarker(String(chars[start..<b]).trimmingCharacters(in: .whitespaces)))
            start = b
        }
        return pieces
    }

    /// Peel the dialogue marker off the front of an utterance. A dash stuck to
    /// a digit is a minus sign, not a marker.
    private static func peelMarker(_ s: String) -> Speaker {
        guard let first = s.first, dashes.contains(first) else { return Speaker(marker: "", text: s) }
        let rest = s.dropFirst()
        if let next = rest.first, next.isNumber { return Speaker(marker: "", text: s) }
        let spaced = rest.first == " "
        return Speaker(marker: String(first) + (spaced ? " " : ""),
                       text: rest.trimmingCharacters(in: .whitespaces))
    }

    private static func endsSentence(_ line: String) -> Bool {
        guard let last = line.trimmingCharacters(in: .whitespaces).last else { return false }
        return terminals.contains(last)
    }

    /// One line per speaker, as the cue should show them.
    private static func speakerLines(_ found: [Speaker], sharedALine: Bool) -> [String] {
        // Speakers who each had their own line keep their own marker, including
        // none. Speakers who shared a line had no layout to keep: all of them
        // take the marker the cue uses.
        guard sharedALine else { return found.map { $0.marker + $0.text } }
        let marker = found.first(where: { !$0.marker.isEmpty })?.marker ?? "- "
        return found.map { marker + $0.text }
    }

    /// Lay out a possibly-multi-speaker cue against the CPL/line budget.
    public static func layout(
        _ text: String,
        cplLimit: Int,
        maxLines: Int,
        functionCategories: SubtitleLinter.FunctionWordCategories
    ) -> Result {
        let (found, sharedALine) = speakers(text)
        guard found.count >= 2 else { return .notDialogue }
        let segments = found.map(\.text)
        let cpl = cplLimit > 0 ? cplLimit : Int.max
        let dashLines = speakerLines(found, sharedALine: sharedALine)
        if segments.count <= max(1, maxLines), dashLines.allSatisfy({ $0.count <= cpl }) {
            return .singleCue(dashLines.joined(separator: "\n"))
        }
        return .split(segments.map {
            LineWrapper.rewrap($0, cplLimit: cplLimit, maxLines: maxLines,
                               functionCategories: functionCategories)
        })
    }

    /// Re-break a cue's text for callers that must return exactly one cue —
    /// a translation, Reformat Track, a conformity fix on a copy.
    ///
    /// Prose is re-wrapped by `LineWrapper`. A cue with several speakers keeps
    /// its speakers apart, with the dashes it already uses: each is wrapped
    /// within the lines the budget leaves it, and when there are more speakers
    /// than lines, or a speaker cannot fit, the limit gives way rather than
    /// two speakers be joined — an over-long cue is reported by the linter,
    /// where a merged exchange is simply wrong.
    /// (`layout` is the variant that may split such a cue in two.)
    public static func rewrap(
        _ text: String,
        cplLimit: Int,
        maxLines: Int,
        functionCategories: SubtitleLinter.FunctionWordCategories
    ) -> String {
        let (found, sharedALine) = speakers(text)
        guard found.count >= 2 else {
            return LineWrapper.rewrap(text, cplLimit: cplLimit, maxLines: maxLines,
                                      functionCategories: functionCategories)
        }
        // Each speaker gets what the line budget leaves once every other
        // speaker has had one line, and is wrapped within it.
        let linesEach = max(1, maxLines - (found.count - 1))
        return speakerLines(found, sharedALine: sharedALine).map {
            LineWrapper.rewrap($0, cplLimit: cplLimit, maxLines: linesEach,
                               functionCategories: functionCategories)
        }.joined(separator: "\n")
    }

    /// Divide the frame span `[startFrames, endFrames]` among the split cues
    /// proportionally by text length, leaving `gapFrames` between consecutive
    /// cues. Degenerate spans degrade to 1-frame cues rather than collapsing.
    public static func splitTimings(
        startFrames: Int64,
        endFrames: Int64,
        gapFrames: Int64,
        textLengths: [Int]
    ) -> [(start: Int64, end: Int64)] {
        guard !textLengths.isEmpty else { return [] }
        let total = max(1, endFrames - startFrames)
        let totalChars = max(1, textLengths.reduce(0, +))
        var out: [(start: Int64, end: Int64)] = []
        var cursor = startFrames
        var consumed = 0
        for (idx, len) in textLengths.enumerated() {
            consumed += len
            let isLast = idx == textLengths.count - 1
            var boundary = isLast
                ? endFrames
                : startFrames + Int64((Double(consumed) / Double(totalChars) * Double(total)).rounded())
            if boundary <= cursor + 1 { boundary = cursor + 2 }
            var end = isLast ? boundary : boundary - max(0, gapFrames)
            if end <= cursor { end = cursor + 1 }
            out.append((cursor, end))
            cursor = boundary
        }
        return out
    }

    // MARK: - Helpers

    private static func firstNonSpace(_ chars: [Character], from i: Int) -> Int? {
        var j = i
        while j < chars.count, chars[j] == " " { j += 1 }
        return j < chars.count ? j : nil
    }

    private static func endsWithTerminal(_ chars: [Character], before i: Int) -> Bool {
        var j = i - 1
        while j >= 0, chars[j] == " " { j -= 1 }
        return j >= 0 && terminals.contains(chars[j])
    }
}
