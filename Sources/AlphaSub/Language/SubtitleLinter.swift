import Foundation
import AlphaSubCore

// MARK: - Cue Issue

/// One problem found in a single subtitle cue. Spelling/grammar issues carry a
/// `range` (into the cue's `plainText`) and an optional `suggestion` so the
/// Issues panel can offer an "Apply" button; layout/timing issues are advisory
/// only (per the "suggest, don't rewrite" line-break policy) and have no range.
public struct CueIssue: Identifiable, Equatable {
    public enum Category: String, Equatable {
        case spelling
        case grammar
        case lineLength      // a line is longer than the CPL limit
        case lineCount       // more lines than allowed
        case balance         // a two-liner is lopsided
        case weakBreak       // a line ends on an article/preposition/conjunction
        case orphan          // a line is a single short word
        case overlap         // this cue's out-point is past the next cue's in-point
        case gap             // gap to the next cue is below the minimum
        case shortDuration   // on-screen time below the minimum
        case longDuration    // on-screen time above the maximum
        case readingSpeed    // characters/second exceeds the profile cap
        case forbiddenChars  // profile forbids a character (ATAA: ; ( ) [ ])
        case ellipsisContinuation  // trailing "…" used merely to continue a sentence
        case dialogueDash         // inconsistent / missing dialogue dash at speaker start
        case shotChangeProximity  // cue boundary 1–11 frames from a shot change
        case bibleDrift           // Season Bible: term drifts from the settled rendering
        // Conformance-only categories (emitted when a ConformanceIssue is
        // adapted to a CueIssue for the Issues panel).
        case unsupportedChar       // EBU STL: not representable in ISO 6937
        case textOverflow          // EBU STL: TTI field byte overflow
        case emptyCue              // cue has no text
        case zeroHourStart         // timeline does not start at 00:00:00
        case unsupportedFrameRate  // EBU STL: frame rate not 25/30 (ARTE: 25)
        case frameRateMismatch     // track fps != detected video fps
        case styleNotCarried       // Resolve TTML: styling the file leaves out

        public var label: String {
            switch self {
            case .spelling:             return String(localized: "Spelling")
            case .grammar:              return String(localized: "Grammar")
            case .lineLength:           return String(localized: "Line too long")
            case .lineCount:            return String(localized: "Too many lines")
            case .balance:              return String(localized: "Unbalanced lines")
            case .weakBreak:            return String(localized: "Weak line break")
            case .orphan:               return String(localized: "Orphan word")
            case .overlap:              return String(localized: "Overlap")
            case .gap:                  return String(localized: "Gap too small")
            case .shortDuration:        return String(localized: "Too short")
            case .longDuration:         return String(localized: "Too long")
            case .readingSpeed:         return String(localized: "Reading speed")
            case .forbiddenChars:       return String(localized: "Forbidden character")
            case .ellipsisContinuation: return String(localized: "Ellipsis continuation")
            case .dialogueDash:         return String(localized: "Dialogue dash")
            case .shotChangeProximity:  return String(localized: "Near shot change")
            case .bibleDrift:           return String(localized: "Bible drift")
            case .unsupportedChar:      return String(localized: "Unsupported character")
            case .textOverflow:         return String(localized: "Text field overflow")
            case .emptyCue:             return String(localized: "Empty cue")
            case .zeroHourStart:        return String(localized: "Zero-hour start")
            case .unsupportedFrameRate: return String(localized: "Frame rate")
            case .frameRateMismatch:    return String(localized: "Frame rate mismatch")
            case .styleNotCarried:      return String(localized: "Styling not carried")
            }
        }

        /// SF Symbol used in the Issues panel.
        public var symbol: String {
            switch self {
            case .spelling:             return "textformat.abc.dottedunderline"
            case .grammar:              return "text.badge.checkmark"
            case .lineLength:           return "arrow.left.and.right"
            case .lineCount:            return "text.alignleft"
            case .balance:              return "equal.square"
            case .weakBreak:            return "scissors"
            case .orphan:               return "character"
            case .overlap:              return "exclamationmark.2"
            case .gap:                  return "arrow.left.and.right.square"
            case .shortDuration:        return "timer"
            case .longDuration:         return "timer"
            case .readingSpeed:         return "speedometer"
            case .forbiddenChars:       return "exclamationmark.triangle"
            case .ellipsisContinuation: return "ellipsis"
            case .dialogueDash:         return "text.bubble"
            case .shotChangeProximity:  return "camera.aperture"
            case .bibleDrift:           return "book.closed"
            case .unsupportedChar:      return "exclamationmark.triangle"
            case .textOverflow:         return "text.badge.minus"
            case .emptyCue:             return "text.bubble"
            case .zeroHourStart:        return "clock"
            case .unsupportedFrameRate: return "film"
            case .frameRateMismatch:    return "speedometer"
            case .styleNotCarried:      return "italic"
            }
        }
    }

    public enum Severity: Int, Equatable, Comparable {
        case info = 0
        case warning = 1
        case error = 2
        public static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public let id: UUID
    public let subtitleID: UUID
    public let trackIndex: Int
    public let cueNumber: Int          // 1-based position in the track, for display
    public let category: Category
    public let severity: Severity
    public let message: String
    public let suggestion: String?     // replacement text for spelling/grammar
    public let range: NSRange?         // location in the cue's plainText
    /// Stable rule identifier (e.g. "en.a-an") for engine-produced findings.
    /// Enables per-rule ignore and report grouping. Nil for legacy checks.
    public let ruleID: String?
    /// Other cues involved in the finding (e.g. the continuation cue of a
    /// sentence that spans a cue boundary).
    public let relatedSubtitleIDs: [UUID]

    public init(
        id: UUID = UUID(),
        subtitleID: UUID,
        trackIndex: Int,
        cueNumber: Int,
        category: Category,
        severity: Severity,
        message: String,
        suggestion: String? = nil,
        range: NSRange? = nil,
        ruleID: String? = nil,
        relatedSubtitleIDs: [UUID] = []
    ) {
        self.id = id
        self.subtitleID = subtitleID
        self.trackIndex = trackIndex
        self.cueNumber = cueNumber
        self.category = category
        self.severity = severity
        self.message = message
        self.suggestion = suggestion
        self.range = range
        self.ruleID = ruleID
        self.relatedSubtitleIDs = relatedSubtitleIDs
    }

    public var isApplicable: Bool { suggestion != nil && range != nil }
}

// MARK: - Lint Thresholds

/// Scalar thresholds for the layout/timing linter, sourced from the user's
/// display + smart-formatter settings. Kept free of the App's setting types so
/// the linter stays in the Language target and is unit-testable.
public struct LintThresholds: Equatable {
    public var cplLimit: Int
    public var maxLines: Int
    public var gapFrames: Int
    public var minDurationSeconds: Double
    public var maxDurationSeconds: Double
    /// Minimum acceptable ratio of the shorter line to the longer line in a
    /// two-line cue before it's flagged as unbalanced (0.5 = shorter line must
    /// be at least half the longer).
    public var balanceRatio: Double
    /// Reading-speed cap (characters per second). CPS issues are advisory only
    /// — the linter flags them, the engine never auto-shortens the text.
    public var cpsLimit: Double

    public init(
        cplLimit: Int = 42,
        maxLines: Int = 2,
        gapFrames: Int = 4,
        minDurationSeconds: Double = 1.0,
        maxDurationSeconds: Double = 12.0,
        balanceRatio: Double = 0.5,
        cpsLimit: Double = 17.0
    ) {
        self.cplLimit = cplLimit
        self.maxLines = maxLines
        self.gapFrames = gapFrames
        self.minDurationSeconds = minDurationSeconds
        self.maxDurationSeconds = maxDurationSeconds
        self.balanceRatio = balanceRatio
        self.cpsLimit = cpsLimit
    }
}

// MARK: - Subtitle Linter

/// Pure layout + timing analysis. Spelling and grammar are gathered separately
/// (they need `NSSpellChecker`, which is main-actor / AppKit-bound) and merged
/// with these results by the view model.
public enum SubtitleLinter {

    /// The categories the Issues panel's Breaks & Layout tab displays. The
    /// panel filters `lint(...)` output by this set, so it must cover every
    /// parameter a duration preset can set — CPL, line count, min/max
    /// duration, CPS and gap (plus overlap, the negative-gap sibling of the
    /// gap check) — otherwise a violation of that parameter never surfaces.
    public static let layoutPanelCategories: Set<CueIssue.Category> = [
        .lineLength, .lineCount, .balance, .weakBreak, .orphan,
        .shortDuration, .longDuration, .shotChangeProximity, .dialogueDash,
        .gap, .overlap, .readingSpeed
    ]

    /// Analyse every cue in a track and return advisory issues. `subtitles`
    /// must be in ascending start-time order (the gap/overlap checks compare
    /// each cue with its immediate successor). `shotChanges` (seconds, same
    /// timecode domain as the cues) enables the shot-change proximity check;
    /// pass `nil` or an empty list to keep that rule silent.
    public static func lint(
        subtitles: [Subtitle],
        trackIndex: Int,
        thresholds: LintThresholds,
        languageTag: String?,
        profile: SubtitleProfile? = nil,
        shotChanges: [Double]? = nil
    ) -> [CueIssue] {
        var issues: [CueIssue] = []
        let functionCategories = Self.functionWords(for: languageTag)
        let activeProfile = profile ?? SubtitleProfile.default(for: languageTag)
        let sortedShots: [Double]? = {
            guard let shotChanges, !shotChanges.isEmpty else { return nil }
            return shotChanges.sorted()
        }()

        for (idx, sub) in subtitles.enumerated() {
            let cueNumber = idx + 1
            issues.append(contentsOf: layoutIssues(
                for: sub, cueNumber: cueNumber, trackIndex: trackIndex,
                thresholds: thresholds, functionCategories: functionCategories,
                profile: activeProfile
            ))
            issues.append(contentsOf: timingIssues(
                for: sub, next: idx + 1 < subtitles.count ? subtitles[idx + 1] : nil,
                cueNumber: cueNumber, trackIndex: trackIndex, thresholds: thresholds
            ))
            issues.append(contentsOf: contentIssues(
                for: sub, cueNumber: cueNumber, trackIndex: trackIndex,
                thresholds: thresholds, profile: activeProfile
            ))
            if let sortedShots {
                issues.append(contentsOf: shotChangeIssues(
                    for: sub, cueNumber: cueNumber, trackIndex: trackIndex,
                    sortedShotChanges: sortedShots
                ))
            }
        }
        return issues
    }

    // MARK: Layout

    static func layoutIssues(
        for sub: Subtitle,
        cueNumber: Int,
        trackIndex: Int,
        thresholds: LintThresholds,
        functionCategories: FunctionWordCategories,
        profile: SubtitleProfile
    ) -> [CueIssue] {
        var issues: [CueIssue] = []
        let lines = sub.plainText.components(separatedBy: "\n")
        func issue(_ category: CueIssue.Category, _ severity: CueIssue.Severity, _ message: String) {
            issues.append(CueIssue(subtitleID: sub.id, trackIndex: trackIndex,
                                   cueNumber: cueNumber, category: category,
                                   severity: severity, message: message))
        }

        // Line count: lines with something on them, which is what the
        // conformity check and the export gate count. A Return typed at the
        // end of a two-line cue does not make it three lines.
        let lineCount = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        if thresholds.maxLines > 0 && lineCount > thresholds.maxLines {
            issue(.lineCount, .warning,
                  "\(lineCount) lines (limit \(thresholds.maxLines)).")
        }

        // Per-line length + weak breaks. We measure against the *visible*
        // length — inline markup tags like <i>, <b>, <u>, </i>, </b>, </u>
        // are not shown to the viewer, so they shouldn't count.
        for (i, line) in lines.enumerated() {
            let visible = Self.stripInlineMarkup(line)
            let len = visible.count
            if thresholds.cplLimit > 0 && len > thresholds.cplLimit + 1 {
                issue(.lineLength, .warning,
                      "Line \(i + 1) is \(len) characters (limit \(thresholds.cplLimit)).")
            }
            // Weak break: a non-final line that ends on a function word reads
            // poorly when split. The final line's last word is fine. The
            // penalty is category-aware — articles/prepositions are the
            // worst, conjunctions are tolerable.
            //
            // Carve-out: if the line ends in sentence/clause punctuation
            // (`. , ; : ! ? … —` or a close-quote), the break is at a
            // sentence or clause boundary, which is the *preferred* break
            // per ATAA / Karamitroglou §5.1.1. Do not flag it. (Example:
            // "Avec un vent comme ça," / "on reste au port." — the line
            // break is right after the comma, which is correct.)
            if i < lines.count - 1, let last = lastWord(of: line),
               let category = functionCategories.category(of: last),
               category != .negation, !functionCategories.lineClosers.contains(last),
               !endsInBoundaryPunctuation(line),
               shouldFlagWeakBreak(last: last, category: category,
                                    thisLine: line, nextLine: lines[i + 1]) {
                let message: String
                switch category {
                case .article, .preposition, .pronoun, .auxiliary:
                    let article = category == .article || category == .auxiliary ? "an" : "a"
                    message = "Line \(i + 1) ends on \u{201C}\(last)\u{201D} \u{2014} \(article) \(category.rawValue) should not end a line."
                case .conjunction, .negation:
                    message = "Line \(i + 1) ends on \u{201C}\(last)\u{201D} \u{2014} a conjunction reads better on the next line."
                }
                issue(.weakBreak, .info, message)
            }
        }

        // Balance / orphan, only meaningful for exactly two non-empty lines.
        // ATAA / Karamitroglou make balance *subordinate to syntax* — see
        // docs/SUBTITLE_REFORMATTING_RULES.md §4. The rules below suppress
        // both flags when the only thing wrong is "the second line is
        // longer", because that's the ATAA-blessed shape, and when the
        // short line is a single complete utterance (e.g. "Bonne chance.").
        // Strip inline markup before measuring line lengths — the viewer
        // doesn't see `<i>...</i>` so the balance / orphan / CPL checks
        // should ignore the markup.
        let nonEmpty = lines
            .map { Self.stripInlineMarkup($0) }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if nonEmpty.count == 2 {
            let a = nonEmpty[0].trimmingCharacters(in: .whitespaces)
            let b = nonEmpty[1].trimmingCharacters(in: .whitespaces)
            let shorter = Double(min(a.count, b.count))
            let longer = Double(max(a.count, b.count))
            if shouldFlagUnbalanced(a: a, b: b, thresholds: thresholds) {
                issue(.balance, .info,
                      "Lines are uneven (\(a.count) vs \(b.count)) \u{2014} rebalance for readability.")
            }
            _ = (shorter, longer)   // silence unused-warning when no flag fires
            // Orphan: one line is a single word while the other is a phrase.
            let aWords = wordCount(a), bWords = wordCount(b)
            if shouldFlagOrphan(a: a, b: b, aWords: aWords, bWords: bWords) {
                issue(.orphan, .info, "A line is a single word on its own.")
            }
        }

        return issues
    }

    /// Decide whether the linter should actually fire a "Lines are uneven"
    /// flag. The legacy rule (shorter/longer < balanceRatio) fires on too
    /// many correct ATAA-style splits where line 1 is a short sentence
    /// and line 2 is a longer one (e.g. "Bonne chance." / "Je vous attends
    /// sur le quai."). We suppress the flag when:
    ///
    /// - Both lines end in terminal punctuation (each is a complete
    ///   sentence, so the split is at a sentence/clause boundary — that
    ///   is the preferred ATAA break).
    /// - The total cue is short enough to be a single tight utterance
    ///   (≤ 50 chars) where any unevenness is a non-issue.
    /// - The shorter line is ≥ `minShorterForBalance` characters AND the
    ///   ratio meets the configured `balanceRatio`. (If the user has set
    ///   a stricter ratio than the default 0.5, honour it.)
    static func shouldFlagUnbalanced(
        a: String, b: String,
        thresholds: LintThresholds
    ) -> Bool {
        let aEnds = endsInTerminalPunctuation(a)
        let bEnds = endsInTerminalPunctuation(b)
        let total = a.count + b.count
        let shorter = Double(min(a.count, b.count))
        let longer = Double(max(a.count, b.count))
        guard longer > 0 else { return false }

        // Both lines are complete sentences → ATAA §5.1.1 (clause boundary
        // is the best break). Don't pedantically nag about balance.
        if aEnds && bEnds { return false }

        // Short, tight cues — even if lopsided, the reader has the whole
        // thing on screen at once, balance doesn't matter.
        if total <= 50 { return false }

        // Default rule: ratio below threshold.
        return shorter / longer < thresholds.balanceRatio
    }

    /// Decide whether the linter should actually fire an "orphan" flag.
    /// A short single-word line is fine when:
    /// - The other line is itself short (≤ 25 chars) — i.e. the whole cue
    ///   is brief, and the "orphan" is a complete utterance.
    ///   ("Belle mer. Bon vent." / "Entrez.")
    /// - The other line also ends in terminal punctuation and the cue
    ///   is short.
    /// - The single-word line is a sentence with its own terminal
    ///   punctuation (it stands on its own — "Pardon." / "Entrez.").
    static func shouldFlagOrphan(a: String, b: String, aWords: Int, bWords: Int) -> Bool {
        let total = a.count + b.count
        let oneIsOneWord = (aWords == 1 && bWords > 1) || (bWords == 1 && aWords > 1)
        guard oneIsOneWord else { return false }

        let shortLine: String
        let longLine: String
        if aWords == 1 { shortLine = a; longLine = b } else { shortLine = b; longLine = a }

        // The short line is a complete sentence (ends in . ! ? …) — it
        // is a stand-alone utterance, not a stranded article.
        if endsInTerminalPunctuation(shortLine) { return false }

        // The other line is short and the total is short — the whole
        // cue is a brief exchange; a single-word line is fine.
        if longLine.count <= 25 && total <= 40 { return false }

        return true
    }

    /// The line ends in sentence/clause terminal punctuation (`. , ; : ! ?
    /// … —`, or a closing curly quote). A line break right after one of
    /// these is a sentence/clause boundary — ATAA / Karamitroglou §5.1.1
    /// explicitly say this is the *preferred* break, so we don't flag
    /// it as weak even when the trailing word is a function word.
    static func endsInBoundaryPunctuation(_ s: String) -> Bool {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        guard let last = trimmed.last else { return false }
        return ".,;:!?\u{2026}\u{2014}\u{201D}\u{2019}\u{00BB}\u{2019}\u{2019}".contains(last)
            || trimmed.hasSuffix("\u{2014}")
    }

    private static func endsInTerminalPunctuation(_ s: String) -> Bool {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        guard let last = trimmed.last else { return false }
        return ".,!?\u{2026}\u{2014}".contains(last)
    }

    /// Strip inline markup tags (currently `<i>`, `<b>`, `<u>` and their
    /// closing pairs) from a string. The viewer never sees these, so
    /// the linter's length / balance / orphan / CPL checks should
    /// measure visible text only.
    static func stripInlineMarkup(_ s: String) -> String {
        var out = s
        for tag in ["<i>", "</i>", "<b>", "</b>", "<u>", "</u>"] {
            out = out.replacingOccurrences(of: tag, with: "")
        }
        return out
    }

    /// Decide whether the linter should fire a weak-break flag on a
    /// non-final line whose last word is a function word and which
    /// doesn't end in clause punctuation. The default rule (always fire)
    /// is too aggressive — negation adverbs, past participles, and
    /// "il y a" + complement patterns are all common break points that
    /// aren't actually weak.
    static func shouldFlagWeakBreak(
        last: String,
        category: FunctionWordCategory,
        thisLine: String,
        nextLine: String
    ) -> Bool {
        // Negation adverbs (some are in the pronoun list, others in the
        // auxiliary list in some language profiles — but the main offenders
        // are fr "pas / plus / rien / jamais" and en "no / not"). Even
        // though line 1 isn't a complete clause ("n'était pas" needs its
        // complement), the break is acceptable in normal French/English.
        let negationAdverbs: Set<String> = [
            "pas", "plus", "jamais", "rien", "personne", "aucun", "aucune",
            "no", "not", "n't", "never", "nothing", "nobody"
        ]
        if negationAdverbs.contains(last) { return false }

        // Common past participles that look like auxiliaries but aren't.
        // We carve these out specifically because the linter was firing
        // on "j'ai fait" (fait = past participle of faire) etc.
        let pastParticiples: Set<String> = [
            "fait", "faits", "faite", "faites",
            "dit", "dite", "dis", "dites",
            "vu", "vue", "vus", "vues",
            "pris", "prise", "prises",
            "mis", "mise", "mises",
            "été", "ée", "és", "ées"
        ]
        if pastParticiples.contains(last) { return false }

        // "il y a + complement" / "il y avait + complement" — the
        // construction is "il y a [quelque chose]"; breaking right
        // before the complement is normal, even if the complement
        // starts with a function word ("à", "de", etc.).
        // Only where the word *is* that auxiliary: English "a" is an article
        // ("I saw a" / "big dog" is a weak break), Spanish "a" a preposition.
        if category == .auxiliary, ["a", "avait", "aura"].contains(last) {
            return false
        }
        // "c'est + complement" / "il est + part." — breaking after
        // "c'est" / "est" is also normal.
        if category == .auxiliary, last == "est" {
            return false
        }

        return true
    }

    /// Lowercased first word of a line, stripped of leading punctuation.
    private static func firstWordOf(_ s: String) -> String? {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).first else {
            return nil
        }
        let cleaned = first.trimmingCharacters(in: .punctuationCharacters)
        return cleaned.lowercased()
    }

    /// Returns true for "likely content word" — i.e. *not* in the
    /// function-word lists we know about. This is a coarse heuristic used
    /// only for the "il y a + complement" carve-out.
    private static func isLikelyContentWord(_ word: String) -> Bool {
        let closed: Set<String> = [
            "le", "la", "les", "un", "une", "des", "du", "au", "aux",
            "de", "à", "en", "dans", "sur", "pour", "avec", "sans",
            "et", "ou", "mais", "donc", "or", "ni", "car",
            "je", "tu", "il", "elle", "on", "nous", "vous", "ils", "elles",
            "me", "te", "se", "lui", "leur",
            "the", "a", "an", "of", "to", "in", "on", "at", "for", "with",
            "and", "or", "but", "i", "you", "he", "she", "it", "we", "they",
            "is", "are", "was", "were", "be", "been", "have", "has", "had"
        ]
        return !closed.contains(word)
    }

    // MARK: Timing

    static func timingIssues(
        for sub: Subtitle,
        next: Subtitle?,
        cueNumber: Int,
        trackIndex: Int,
        thresholds: LintThresholds
    ) -> [CueIssue] {
        var issues: [CueIssue] = []
        func issue(_ category: CueIssue.Category, _ severity: CueIssue.Severity, _ message: String) {
            issues.append(CueIssue(subtitleID: sub.id, trackIndex: trackIndex,
                                   cueNumber: cueNumber, category: category,
                                   severity: severity, message: message))
        }

        let dur = sub.endTime.seconds - sub.startTime.seconds
        // Negative durations mean the timecode data is broken (in > out) —
        // that's an .overlap-shaped problem, not a short-duration one.
        // The proper fix is in the importer / fixer, not the linter, so
        // we just suppress the false-positive shortDuration fire here.
        // 0.0005s tolerance matches ConformanceValidator — a cue at the
        // exact frame that satisfies the minimum (e.g. 20 frames @24fps
        // = 5/6s for Netflix) must not be flagged due to float rounding.
        if dur < thresholds.minDurationSeconds - 0.0005 && dur >= 0 {
            // Carve-out: very short interjections (≤ 40 chars of visible
            // text) don't need to hit the ATAA 16-frame minimum. Examples
            // that should NOT fire: "D'accord." (0.6s), "La vache." (0.6s),
            // "Bof." (0.6s), "Zut." (0.6s), "Eh bien." (0.6s).
            let visible = Self.stripInlineMarkup(sub.plainText)
            if visible.count > 40 {
                issue(.shortDuration, .warning,
                      String(format: "On screen %.2fs (minimum %.2fs).", dur, thresholds.minDurationSeconds))
            }
        } else if dur > thresholds.maxDurationSeconds + 0.0005 {
            issue(.longDuration, .warning,
                  String(format: "On screen %.1fs (maximum %.0fs).", dur, thresholds.maxDurationSeconds))
        }

        if let next, next.startTime.frameRate == sub.endTime.frameRate {
            let gap = next.startTime.totalFrames - sub.endTime.totalFrames
            if gap < 0, Self.placement(of: sub) != Self.placement(of: next) {
                // Placed apart on purpose — dialogue at the bottom, a sign at
                // the top — and meant to be on screen together.
            } else if gap < 0 {
                issue(.overlap, .error,
                      "Overlaps the next cue by \(-gap) frame\(-gap == 1 ? "" : "s").")
            } else if gap < Int64(thresholds.gapFrames) {
                issue(.gap, .warning,
                      "Gap to next cue is \(gap) frame\(gap == 1 ? "" : "s") (minimum \(thresholds.gapFrames)).")
            }
        }

        return issues
    }

    /// Where a cue sits vertically, as far as it says: its lines' own
    /// positions, else the cue's custom position, else nothing (the track's
    /// default). Two overlapping cues with different placements were put on
    /// screen together deliberately.
    static func placement(of sub: Subtitle) -> [VerticalPosition] {
        let perLine = sub.textBlocks.compactMap(\.verticalPosition)
        if !perLine.isEmpty { return perLine }
        return sub.useCustomPosition ? [sub.verticalPosition] : []
    }

    // MARK: Shot changes

    /// Netflix timing rules relative to shot changes: a cue boundary should
    /// be ON the cut, exactly 2 frames before it (out-points only — the
    /// standard "out two frames ahead of the cut" convention), or at least
    /// 12 frames away. Flags any start/end that lies 1–11 frames from a
    /// detected shot change. Only called when a non-empty shot list is
    /// provided, so the rule stays silent until the user runs detection.
    static func shotChangeIssues(
        for sub: Subtitle,
        cueNumber: Int,
        trackIndex: Int,
        sortedShotChanges: [Double]
    ) -> [CueIssue] {
        let fps = sub.startTime.frameRate.value
        guard fps > 0, !sortedShotChanges.isEmpty else { return [] }
        var issues: [CueIssue] = []
        func issue(_ message: String) {
            issues.append(CueIssue(subtitleID: sub.id, trackIndex: trackIndex,
                                   cueNumber: cueNumber, category: .shotChangeProximity,
                                   severity: .warning, message: message))
        }

        func check(_ seconds: Double, isStart: Bool) {
            guard let cut = nearestShotChange(to: seconds, in: sortedShotChanges) else { return }
            // Signed distance in frames: positive = boundary after the cut.
            let delta = Int(((seconds - cut) * fps).rounded())
            let dist = abs(delta)
            guard (1...11).contains(dist) else { return }
            // Out-point exactly 2 frames before the cut is the convention.
            if !isStart && delta == -2 { return }
            let relation = delta < 0
                ? String(localized: "before")
                : String(localized: "after")
            let frames = "\(dist) frame\(dist == 1 ? "" : "s")"
            if isStart {
                issue(String(localized: "Starts \(frames) \(relation) a shot change \u{2014} start on the cut or \u{2265}12 frames away."))
            } else {
                issue(String(localized: "Ends \(frames) \(relation) a shot change \u{2014} end on the cut, 2 frames before it, or \u{2265}12 frames away."))
            }
        }

        check(sub.startTime.seconds, isStart: true)
        check(sub.endTime.seconds, isStart: false)
        return issues
    }

    /// Nearest value in an ascending array (binary search).
    static func nearestShotChange(to t: Double, in sorted: [Double]) -> Double? {
        guard !sorted.isEmpty else { return nil }
        var lo = 0, hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid] < t { lo = mid + 1 } else { hi = mid }
        }
        // `lo` is the first element >= t; the nearest is that or its predecessor.
        var best = sorted[min(lo, sorted.count - 1)]
        if lo > 0, abs(sorted[lo - 1] - t) < abs(best - t) { best = sorted[lo - 1] }
        return best
    }

    // MARK: Content (typography, CPS, profile-specific forbids)

    /// Per-profile checks: characters the language forbids, ellipsis used as a
    /// continuation marker, dialogue-dash consistency, reading-speed cap.
    static func contentIssues(
        for sub: Subtitle,
        cueNumber: Int,
        trackIndex: Int,
        thresholds: LintThresholds,
        profile: SubtitleProfile
    ) -> [CueIssue] {
        var issues: [CueIssue] = []
        let text = sub.plainText
        func issue(_ category: CueIssue.Category, _ severity: CueIssue.Severity, _ message: String) {
            issues.append(CueIssue(subtitleID: sub.id, trackIndex: trackIndex,
                                   cueNumber: cueNumber, category: category,
                                   severity: severity, message: message))
        }

        // Reading speed. ATAA's per-language CPS caps are aspirational
        // ceilings, not hard limits. In practice:
        //   - French cinema: 14-15 cps (per ATAA), 16-17 also acceptable
        //   - French streaming: 17 cps (Netflix), 18-20 also fine
        //   - English BBC: 160-180 WPM ≈ 15-17 cps
        // The linter only fires when cps is *clearly* over the cap
        // (20% grace band) AND the cue is long enough that the cap
        // actually applies. Short interjections don't get a CPS flag
        // even at high speed.
        let dur = sub.endTime.seconds - sub.startTime.seconds
        if dur > 0 {
            let visible = Self.stripInlineMarkup(text)
            let cps = Double(visible.count) / dur
            // Only fire on cues ≥ 1 second (otherwise the math is
            // noise) AND on cues with enough text to actually be
            // 'reading speed' (not a one-word interjection).
            if dur >= 1.0, visible.count >= 12,
               thresholds.cpsLimit > 0, cps > thresholds.cpsLimit * 1.20 {
                issue(.readingSpeed, .info,
                      String(format: "%.1f chars/s (limit %.0f).", cps, thresholds.cpsLimit))
            }
        }

        // Forbidden characters (ATAA: ; ( ) [ ])
        if !profile.forbidCharacters.isEmpty {
            let hits = Set(text.filter { profile.forbidCharacters.contains($0) })
            if !hits.isEmpty {
                let glyphs = hits.map { String($0) }.sorted().joined(separator: " ")
                issue(.forbiddenChars, .warning,
                      "Profile forbids: \(glyphs)")
            }
        }

        // Ellipsis continuation: trailing or leading "…" used to link two
        // cues is discouraged by ATAA/Netflix. Flag but don't auto-remove.
        //
        // Carve-out: short, stand-alone hesitations ("Bof…", "Non…",
        // "Eh bien…", "Putain…") are legitimate per ATAA §6.1 ("hesitation,
        // unfinished sentence, or interruption"). They are NOT continuation
        // markers. Only flag long cues (visible text > 25 chars) where the
        // "…" is much more likely to be a sentence-fragment continuation.
        if !profile.usesEllipsisContinuation {
            let trimmed = Self.stripInlineMarkup(text)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if (trimmed.hasSuffix("\u{2026}") || trimmed.hasPrefix("\u{2026}"))
                && trimmed.count > 25 {
                issue(.ellipsisContinuation, .info,
                      "Trailing/leading ellipsis used to link cues is discouraged in this profile.")
            }
        }

        // Dialogue-dash consistency: ATAA §8 says "two-speaker cues
        // should never cross a shot change" and should have a dialogue
        // marker on each line. But the linter must distinguish a
        // genuine two-speaker exchange from a normal two-line cue where
        // the same speaker produces two sentences ("Mon fils." / "Vous
        // avez échangé.").
        //
        // Heuristic for "this is actually a two-speaker cue":
        //   - Line 1 ends in a speaker tag (NAME :) — the author
        //     explicitly attributed the line.
        //   - OR the cue contains "- " at the start of any line — the
        //     author started a dialogue marker and forgot on a later
        //     line.
        //   - OR any line starts with the profile's dialogue marker —
        //     partial markup that should be consistent.
        // If none of those markers are present, the cue is a single
        // speaker; do not flag.
        let lines = Self.stripInlineMarkup(text)
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }

        // Two speakers sharing one line: a mid-line dialogue dash after
        // sentence-terminal punctuation, followed by an uppercase word
        // ("- Tu m'as poussé ! - Pardon ?") is a speaker change — each
        // speaker must start on its own line, or its own cue when the
        // exchange doesn't fit. The layout auto-fix handles both.
        if lines.contains(where: { DialogueLayout.speakerSegments($0).count >= 2 }) {
            issue(.dialogueDash, .warning,
                  "Two speakers share one line \u{2014} each speaker should start on its own line.")
        }

        if lines.count >= 2 {
            let marker = profile.dialogueDash.trimmingCharacters(in: .whitespaces)
            guard !marker.isEmpty else { return issues }

            // The only evidence of an exchange is a line that already
            // carries a marker. A line ending in a colon is not: "Voilà ce
            // qu'on va faire :" / "On attend la nuit." is one voice.
            let anyLineStartsWithMarker = lines.contains(where: { $0.hasPrefix(profile.dialogueDash) })
                || lines.contains(where: { $0.hasPrefix("- ") })

            guard anyLineStartsWithMarker else { return issues }

            // Now flag any non-first line that should have a marker but
            // doesn't.
            let missing = lines.dropFirst().filter { line in
                guard let first = line.first else { return false }
                return first.isUppercase && !line.hasPrefix(profile.dialogueDash) &&
                       !line.hasPrefix("- ") && !line.hasPrefix("\u{2013} ") &&
                       !line.hasPrefix("\u{2014} ")
            }
            if !missing.isEmpty {
                issue(.dialogueDash, .info,
                      "A second speaker is missing the dialogue marker (\u{201C}\(profile.dialogueDash)\u{201D}).")
            }
        }

        return issues
    }

    // MARK: - Helpers

    /// Last whitespace-delimited word of a line, lowercased and stripped of
    /// surrounding punctuation. Returns nil for an empty/whitespace line.
    static func lastWord(of line: String) -> String? {
        let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard let raw = words.last else { return nil }
        let trimmed = raw.drop(while: { !$0.isLetter && !$0.isNumber })
                         .reversed().drop(while: { !$0.isLetter && !$0.isNumber })
                         .reversed()
        let word = String(trimmed).lowercased()
        return word.isEmpty ? nil : word
    }

    static func wordCount(_ s: String) -> Int {
        s.split(whereSeparator: { $0 == " " || $0 == "\t" }).count
    }

    /// Closed-class words grouped by category. Categories matter because the
    /// linter weights breaks differently for them — an article at end of line
    /// is the worst, a conjunction is tolerable. The LineWrapper uses the same
    /// categories to compute its syntax-first cost.
    ///
    /// The order of the cases is the order a word listed under several is
    /// resolved in ("le" is an article before it is a pronoun, "que" a
    /// conjunction before a relative). Without a fixed order the answer came
    /// from dictionary iteration, which Swift re-seeds on every launch — the
    /// same cue could wrap differently from one run of the app to the next.
    public enum FunctionWordCategory: String, Equatable, Hashable, CaseIterable {
        case article
        case preposition
        case conjunction
        case pronoun
        case auxiliary
        /// A negation that stands before what it negates ("not", "ne",
        /// "non"). The wrapper keeps it with the next word; the linter does
        /// not flag it.
        case negation
    }

    public struct FunctionWordCategories: Equatable {
        public var byCategory: [FunctionWordCategory: Set<String>]

        /// Function words that close the unit they belong to, so a line may
        /// end on them: English object pronouns ("I haven't seen him" /
        /// "since he left").
        public var lineClosers: Set<String>

        public init(_ raw: [FunctionWordCategory: Set<String>], lineClosers: Set<String> = []) {
            self.byCategory = raw
            self.lineClosers = lineClosers
        }

        /// First category a word belongs to, or `nil` for content words.
        public func category(of word: String) -> FunctionWordCategory? {
            FunctionWordCategory.allCases.first { byCategory[$0]?.contains(word) == true }
        }

        /// Convenience: every closed-class word regardless of category. Kept
        /// for back-compat with the old `Set<String>`-based call sites.
        public var allWords: Set<String> {
            Set(byCategory.values.flatMap { $0 })
        }
    }

    /// Small closed-class word lists per language, organised by category so
    /// the linter and the line wrapper can weight breaks by part of speech.
    /// A track with no language gets the English lists. A language that has no
    /// list gets none: English function words mean something else in Swedish
    /// or Polish, and a rule applied to the wrong language is worse than no
    /// rule. (Apple's `NLTagger` would give better results; this list is the
    /// offline fallback per `SUBTITLE_REFORMATTING_RULES.md` §5.2.)
    public static func functionWords(for languageTag: String?) -> FunctionWordCategories {
        let primary = (languageTag ?? "en").split(separator: "-").first.map { $0.lowercased() } ?? "en"
        switch primary {
        case "fr":
            return FunctionWordCategories([
                .article:     ["le", "la", "les", "un", "une", "des", "du", "au", "aux"],
                .preposition: ["de", "à", "en", "dans", "sur", "pour", "avec", "sans", "sous", "chez", "entre", "vers", "par"],
                .conjunction: ["et", "ou", "mais", "donc", "or", "ni", "car", "que", "quand", "si", "comme", "lorsque", "puisque", "quoique"],
                .pronoun:     ["je", "tu", "il", "elle", "on", "nous", "vous", "ils", "elles",
                               "me", "te", "se", "lui", "leur", "le", "la", "les",
                               "ce", "ça", "cela", "ceci", "celui", "celle",
                               "qui", "que", "quoi", "dont", "où",
                               "mon", "ton", "son", "ma", "ta", "sa", "mes", "tes", "ses", "notre", "votre", "leur"],
                // Auxiliaries only — NOT negation adverbs ("ne", "pas",
                // "plus", "jamais", "rien" are adverbs of the negative
                // particle, not auxiliaries; flagging "pas" as "an
                // auxiliary" is the false positive the user is most
                // likely to see). NOT past participles ("fait", "dit",
                // etc. are not auxiliaries either). NOT conjugated
                // "vouloir" present-tense ("veux", "veut", "voulons" are
                // content verbs in the indicative; only the conditional
                // "voudrais" is a modal auxiliary, but the Linter can't
                // disambiguate by string match so we drop the whole
                // paradigm).
                .auxiliary:   ["ai", "as", "a", "avons", "avez", "ont",
                               "suis", "es", "est", "sommes", "êtes", "sont",
                               "vais", "vas", "va", "allons", "allez", "vont",
                               "dois", "doit", "devons", "devez", "doivent",
                               "peux", "peut", "pouvons", "pouvez", "peuvent"],
                .negation:    ["ne"],
            ])
        case "es":
            return FunctionWordCategories([
                .article:     ["el", "la", "los", "las", "un", "una", "unos", "unas", "lo"],
                .preposition: ["a", "de", "en", "con", "por", "para", "sin", "sobre", "bajo", "entre", "hasta", "desde", "hacia", "al", "del"],
                .conjunction: ["y", "e", "o", "u", "pero", "sino", "que", "si", "como", "porque", "cuando", "donde", "mientras"],
                .pronoun:     ["yo", "tú", "él", "ella", "usted", "nosotros", "nosotras", "vosotros", "vosotras", "ellos", "ellas", "ustedes",
                               "me", "te", "se", "nos", "os", "le", "les", "lo", "la", "los", "las",
                               "mi", "tu", "su", "mis", "tus", "sus", "nuestro", "vuestro"],
                .auxiliary:   ["es", "son", "era", "eran", "ser", "estar", "estoy", "estás", "está", "estamos", "estáis", "están",
                               "he", "has", "ha", "hemos", "habéis", "han"],
                .negation:    ["no"],
            ])
        case "de":
            return FunctionWordCategories([
                .article:     ["der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "einem", "einer", "eines",
                               "kein", "keine", "keinen", "keinem", "keiner"],
                .preposition: ["in", "an", "auf", "bei", "mit", "nach", "von", "vor", "zu", "aus", "über", "unter", "durch", "für", "gegen", "ohne", "um",
                               "im", "am", "zum", "zur", "vom", "beim", "ins", "ans", "aufs"],
                .conjunction: ["und", "oder", "aber", "sondern", "denn", "weil", "wenn", "als", "dass", "damit", "während", "nachdem", "bevor", "obwohl", "ob"],
                .pronoun:     ["ich", "du", "er", "sie", "es", "wir", "ihr", "sie",
                               "mich", "dich", "sich", "uns", "euch",
                               "mein", "dein", "sein", "ihr", "unser", "euer",
                               "dieser", "diese", "dieses", "jener", "jene", "jenes",
                               "wer", "was", "wem", "wen", "wessen"],
                .auxiliary:   ["bin", "bist", "ist", "sind", "seid", "sind",
                               "habe", "hast", "hat", "haben", "habt",
                               "werde", "wirst", "wird", "werden", "werdet",
                               "kann", "kannst", "können", "könnt",
                               "muss", "musst", "müssen", "müsst",
                               "will", "willst", "wollen", "wollt",
                               "soll", "sollst", "sollen", "sollt"],
            ], lineClosers: ["mich", "dich", "sich", "uns", "euch"])
        case "it":
            return FunctionWordCategories([
                .article:     ["il", "lo", "la", "i", "gli", "le", "un", "uno", "una"],
                .preposition: ["di", "a", "da", "in", "con", "su", "per", "tra", "fra", "senza", "sotto", "sopra", "dentro", "fuori",
                               "del", "dello", "della", "dei", "degli", "delle", "al", "allo", "alla", "ai", "agli", "alle",
                               "dal", "dallo", "dalla", "dai", "dagli", "dalle", "nel", "nello", "nella", "nei", "negli", "nelle",
                               "sul", "sullo", "sulla", "sui", "sugli", "sulle", "col"],
                .conjunction: ["e", "ed", "o", "ma", "che", "se", "perché", "quando", "dove", "mentre", "come", "quindi", "dunque"],
                .pronoun:     ["io", "tu", "lui", "lei", "noi", "voi", "loro",
                               "mi", "ti", "si", "ci", "vi", "lo", "la", "li", "le", "ne",
                               "mio", "tuo", "suo", "nostro", "vostro",
                               "chi", "che", "cui", "quale", "quali"],
                .auxiliary:   ["è", "sono", "sei", "siamo", "siete",
                               "ha", "ho", "hai", "abbiamo", "avete", "hanno"],
                .negation:    ["non"],
            ])
        case "pt":
            return FunctionWordCategories([
                .article:     ["o", "a", "os", "as", "um", "uma", "uns", "umas"],
                .preposition: ["em", "de", "para", "por", "com", "sem", "sobre", "sob", "entre", "até", "desde", "contra", "perante",
                               "do", "da", "dos", "das", "no", "na", "nos", "nas", "ao", "à", "aos", "às",
                               "pelo", "pela", "pelos", "pelas", "num", "numa"],
                .conjunction: ["e", "ou", "mas", "que", "se", "porque", "quando", "onde", "como", "embora", "apesar", "enquanto"],
                .pronoun:     ["eu", "tu", "ele", "ela", "nós", "vós", "eles", "elas",
                               "me", "te", "se", "nos", "vos", "lhe", "lhes", "o", "a", "os", "as",
                               "meu", "teu", "seu", "nosso", "vosso",
                               "quem", "qual", "quais", "cujo"],
                .auxiliary:   ["é", "são", "era", "eras", "éramos", "foi", "ser",
                               "está", "estão", "estava",
                               "tem", "têm", "tinha"],
                .negation:    ["não"],
            ])
        case "nl":
            return FunctionWordCategories([
                .article:     ["de", "het", "een", "'t", "geen"],
                .preposition: ["in", "op", "aan", "bij", "met", "naar", "van", "voor", "uit", "over", "onder", "tussen", "door", "zonder", "tegen", "om", "te"],
                .conjunction: ["en", "of", "maar", "want", "dus", "omdat", "toen", "terwijl", "als", "wanneer", "dat",
                               "zodat", "doordat", "nadat", "voordat", "totdat", "sinds", "hoewel", "tenzij", "mits", "indien", "zoals", "alsof"],
                .pronoun:     ["ik", "je", "jij", "hij", "zij", "het", "we", "wij", "jullie", "ze",
                               "mij", "jou", "hem", "haar", "ons", "hen",
                               "mijn", "jouw", "zijn", "haar", "ons", "hun",
                               "die", "dat", "deze", "dit", "wie", "wat"],
                .auxiliary:   ["ben", "bent", "is", "zijn", "was", "waren",
                               "heb", "hebt", "heeft", "hebben", "had", "hadden",
                               "word", "wordt", "worden", "werd",
                               "kan", "kun", "kunnen", "kon", "konden",
                               "moet", "moeten", "moest"],
            ], lineClosers: ["mij", "jou", "hem", "hen"])
        case "en":
            return FunctionWordCategories([
                .article:     ["a", "an", "the"],
                .preposition: ["of", "to", "in", "on", "at", "for", "with", "as", "by", "from", "into", "than", "about", "between", "through", "before", "after", "over", "under"],
                .conjunction: ["and", "or", "but", "nor", "so", "yet", "because", "although", "while", "when", "where", "if", "unless", "since", "as", "though"],
                .pronoun:     ["i", "you", "he", "she", "it", "we", "they",
                               "me", "him", "her", "us", "them", "my", "your", "his", "her", "its", "our", "their",
                               "this", "that", "these", "those",
                               "who", "whom", "whose", "which", "what", "where"],
                .auxiliary:   ["is", "are", "was", "were", "be", "been", "being", "am",
                               "have", "has", "had", "having",
                               "do", "does", "did",
                               "will", "would", "shall", "should", "can", "could", "may", "might", "must", "n't"],
                .negation:    ["no", "not"],
            ], lineClosers: ["me", "him", "us", "them"])
        default:
            return FunctionWordCategories([:])
        }
    }
}
