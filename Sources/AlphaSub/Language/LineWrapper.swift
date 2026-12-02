import Foundation
import AlphaSubCore

// MARK: - Line Wrapper

/// Re-breaks a cue's text into 1–`maxLines` lines for the "Line Breaks & Layout
/// → Detect & Fix" action. Used only in fix mode (which runs on a duplicated
/// track), so it is free to rewrite text the detect-only linter merely flags.
///
/// **Segmentation is syntax-first** (Karamitroglou / ATAA / Netflix): the
/// objective is to break at the highest possible syntactic node, keeping
/// linguistic units intact. Balance and CPL are *constraints*, not the goal.
///
/// Scoring (lower is better):
/// 1. Heavy penalty for breaking inside a linguistic unit
///    (article+noun, preposition+complement, auxiliary+verb, pronoun+verb).
/// 2. Bonus for breaking after punctuation, by the weight of the pause: a
///    sentence end (`. ! ? …`) more than `: ;`, and those more than a comma.
///    A full stop that closes a title (`M.`, `Dr.`) is not a pause at all.
/// 3. Bonus for breaking *before* a conjunction / relative pronoun.
/// 4. Heavier penalty for leaving a non-final line ending on a function word
///    whose category is `article / preposition / pronoun / auxiliary` than
///    one ending on a `conjunction`.
/// 5. Penalty for any line that overflows the CPL limit.
/// 6. **Imbalance is only a tie-breaker** (0.5 per character away from an
///    even split). The
///    `SUBTITLE_REFORMATTING_RULES.md` §5 examples intentionally have a longer
///    second line, so balance must never override syntax.
public enum LineWrapper {

    /// Tie-breaker weight for imbalance: what each character a line sits away
    /// from an even split costs. Small enough that a worse-balanced but
    /// better-syntactic split still wins, large enough that a comma does not
    /// buy a one-word first line.
    private static let imbalanceWeight: Double = 0.5

    /// What each character past the limit costs. Far above anything syntax
    /// can earn: a line only overflows when no arrangement fits.
    private static let overflowWeight: Double = 50

    /// Re-break `text` into at most `maxLines` lines of at most `cplLimit`
    /// characters.
    ///
    /// The wrapper moves line breaks and does nothing else: every word comes
    /// back, once, in order, separated by a single space or a line break.
    /// When the text cannot fit the budget the limit gives way, never the
    /// text — the result overflows `cplLimit` rather than lose a word.
    public static func rewrap(
        _ text: String,
        cplLimit: Int,
        maxLines: Int,
        functionCategories: SubtitleLinter.FunctionWordCategories
    ) -> String {
        let words = units(of: text)
        guard words.count > 1 else {
            return words.first ?? text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let cpl = cplLimit > 0 ? cplLimit : Int.max
        let maxL = max(1, maxLines)
        let breaks = (1..<words.count).map {
            breakCost(before: words[$0 - 1], after: words[$0],
                      following: $0 + 1 < words.count ? words[$0 + 1] : nil,
                      functionCategories: functionCategories)
        }

        // Fewest lines that fit. When nothing fits, the most lines allowed:
        // a two-line overflow reads better than a one-line overflow.
        // Lines hold at most `cpl` characters and a break replaces one space,
        // so anything under `total / (cpl + 1)` lines cannot fit: not tried.
        let most = min(maxL, words.count)
        let total = words.reduce(words.count - 1) { $0 + $1.count }
        let fewest = cpl == Int.max ? 1 : min(most, max(1, (total + cpl + 1) / (cpl + 1)))
        var arrangement: [String] = []
        for L in fewest...most {
            arrangement = bestPartition(words, lines: L, cplLimit: cpl, breakCosts: breaks)
            if arrangement.allSatisfy({ $0.count <= cpl }) { break }
        }
        return arrangement.joined(separator: "\n")
    }

    // MARK: - Units

    /// The pieces a line may be broken between.
    ///
    /// Mostly words, split at spaces, tabs and existing line breaks — and
    /// only those: a no-break space (U+00A0, U+202F) is there to forbid a
    /// break, so it stays inside its unit. The cases an ordinary space would
    /// otherwise open up are closed here:
    ///
    /// * punctuation typed with a space before it, as French does (`Quoi ?`,
    ///   `Attention !`, `« Non »`), stays with the word it belongs to;
    /// * an opening mark or a dash standing alone (`« Non`, `- Oui`,
    ///   `– enfin`) stays with the word after it, and a spaced hyphen between
    ///   two words (`Paris - Marseille`) holds both;
    /// * a number keeps its digit groups and its unit (`10 000`, `300 m`).
    ///
    /// A unit therefore may contain a space. Joining units with single spaces
    /// gives the text back exactly.
    static func units(of text: String) -> [String] {
        // `isNewline` rather than a comparison with "\n": "\r\n" is a single
        // `Character` and equals neither half.
        let words = text
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0.isNewline })
            .map(String.init)
        var units: [String] = []
        var leading: String?
        var joinNext = false
        for word in words {
            var word = word
            if let prefix = leading { word = prefix + " " + word; leading = nil }
            let isDash = word.count == 1 && dialogueDashes.contains(word.first!)
            if joinNext, !units.isEmpty {
                units[units.count - 1] += " " + word
                joinNext = false
            } else if word.allSatisfy(closingMarks.contains), !units.isEmpty {
                units[units.count - 1] += " " + word
            } else if word.allSatisfy(openingMarks.contains) || (isDash && units.isEmpty) {
                leading = word
            } else if isDash {
                // Mid-text. After a finished sentence, or as an en/em dash, it
                // opens what follows; a hyphen between two words joins them.
                if word == "-", let last = units.last, LineEnd.pause(after: last, before: nil) == .none {
                    units[units.count - 1] += " " + word
                    joinNext = true
                } else {
                    leading = word
                }
            } else if let last = units.last, continuesNumber(last, with: word) {
                units[units.count - 1] += " " + word
            } else {
                units.append(word)
            }
        }
        if let prefix = leading {
            if units.isEmpty { units.append(prefix) } else { units[units.count - 1] += " " + prefix }
        }
        return units
    }

    private static let closingMarks: Set<Character> = [
        "?", "!", ":", ";", ".", ",", "\u{2026}", "\u{00BB}", "\u{201D}", "\u{2019}", ")", "]", "\"", "%",
    ]
    private static let openingMarks: Set<Character> = [
        "\u{00AB}", "\u{201C}", "\u{2018}", "\u{201E}", "(", "[", "\u{00BF}", "\u{00A1}",
    ]
    private static let dialogueDashes: Set<Character> = ["-", "\u{2013}", "\u{2014}"]

    /// Unit symbols that stay on the line of their number.
    private static let measureUnits: Set<String> = [
        "m", "km", "cm", "mm", "kg", "g", "mg", "l", "ml", "cl", "h", "min", "s", "ms",
        "km/h", "m/s", "\u{20AC}", "$", "\u{00A3}", "\u{00B0}", "\u{00B0}C", "\u{00B0}F",
        "Hz", "kHz", "MHz", "W", "kW", "V", "ha", "ko", "Mo", "Go", "kB", "MB", "GB", "TB", "px",
    ]

    /// `word` belongs to the number that ends `unit`: its next group of three
    /// digits, or its unit symbol.
    private static func continuesNumber(_ unit: String, with word: String) -> Bool {
        guard let number = unit.split(separator: " ").last,
              let first = number.first, first.isNumber,
              number.allSatisfy({ $0.isNumber || $0 == "." || $0 == "," }),
              number.last!.isNumber
        else { return false }
        let bare = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\u{2026})"))
        if bare.count == 3, bare.allSatisfy(\.isNumber), number.count <= 3,
           number.allSatisfy(\.isNumber) {
            return true
        }
        return measureUnits.contains(bare)
    }

    // MARK: - Partitioning

    /// The cheapest way to cut `words` into exactly `L` lines, by dynamic
    /// programme over (first unit of the line, lines left). Every cost is
    /// additive per line or per break, so the optimum is exact at any length
    /// — there is no cue too long to search.
    private static func bestPartition(
        _ words: [String],
        lines L: Int,
        cplLimit: Int,
        breakCosts: [Double]
    ) -> [String] {
        let n = words.count
        if L <= 1 { return [words.joined(separator: " ")] }
        if L >= n { return words }

        // offsets[i] = characters before unit i when all are joined by spaces.
        var offsets = [0]
        for word in words { offsets.append(offsets.last! + word.count + 1) }
        func length(_ i: Int, _ j: Int) -> Int { offsets[j] - offsets[i] - 1 }
        let ideal = Double(length(0, n) - (L - 1)) / Double(L)
        func lineCost(_ i: Int, _ j: Int) -> Double {
            let len = length(i, j)
            return Double(max(0, len - cplLimit)) * overflowWeight
                + abs(Double(len) - ideal) * imbalanceWeight
        }

        // best[l][i]: cheapest layout of units i..<n on l + 1 lines.
        let infinity = Double.greatestFiniteMagnitude
        var best = [[Double]](repeating: [Double](repeating: infinity, count: n + 1), count: L)
        var next = [[Int]](repeating: [Int](repeating: n, count: n + 1), count: L)
        for i in 0..<n { best[0][i] = lineCost(i, n) }
        if L >= 2 {
            for l in 1..<L {
                // Leave at least one unit for each of the l lines that follow.
                for i in stride(from: n - l - 1, through: 0, by: -1) {
                    for j in (i + 1)...(n - l) where best[l - 1][j] < infinity {
                        let cost = lineCost(i, j) + breakCosts[j - 1] + best[l - 1][j]
                        // Strictly less: among equals the earliest break wins,
                        // so the result does not depend on evaluation order.
                        if cost < best[l][i] { best[l][i] = cost; next[l][i] = j }
                    }
                }
            }
        }

        var lines: [String] = []
        var i = 0
        for l in stride(from: L - 1, through: 0, by: -1) {
            let j = l == 0 ? n : next[l][i]
            lines.append(words[i..<j].joined(separator: " "))
            i = j
        }
        return lines
    }

    // MARK: - Break cost

    /// What it costs to end a line after the unit `prev` and start the next
    /// with the unit `next`, which `following` comes after. Negative is good.
    static func breakCost(
        before prev: String,
        after next: String,
        following: String? = nil,
        functionCategories: SubtitleLinter.FunctionWordCategories
    ) -> Double {
        var cost = 0.0
        let prevLast = lastWord(of: prev)
        let nextForms = firstWord(of: next).map(openingForms) ?? []
        let nextCategory = nextForms.lazy.compactMap { functionCategories.category(of: $0) }.first
        let pause = LineEnd.pause(after: prev, before: next)

        // A conjunction written in several words is one word to the reader.
        let insideCompound = prevLast.map { last in
            nextForms.contains { compoundConjunctions.contains(last + " " + $0) }
        } ?? false
        if insideCompound { cost += 60 }

        if LineEnd.isTitle(prev, before: next) {
            // "M." / "Dupont": the name is the rest of the title.
            cost += 60
        } else if pause == .none, let last = prevLast {
            if last.allSatisfy(\.isNumber), !nextForms.isEmpty {
                // A numeral counts what follows it: "3" / "hommes".
                cost += 45
            } else if let category = closingForms(last).lazy
                        .compactMap({ functionCategories.category(of: $0) }).first,
                      !functionCategories.lineClosers.contains(last) {
                // Inside a linguistic unit: a function word ends the line and
                // what it introduces starts the next ("the" / "dog"). Before a
                // word that opens a clause it introduces nothing — it closes
                // its own unit ("looking for" / "when you called"). An article
                // never does.
                let opensClause = nextCategory == .conjunction
                    || nextForms.contains(where: isRelativeOrInterrogative)
                if opensClause, !insideCompound, category != .article {
                    cost += 0
                } else if nextCategory == nil, !nextForms.isEmpty {
                    cost += unitBreakCost(for: category)
                } else if !nextForms.isEmpty {
                    // Two function words in a row are usually one marker
                    // ("de" / "la"): still a bad break.
                    cost += unitBreakCost(for: category) * 0.5
                }
            }
        }

        // An object pronoun belongs to the verb before it: "trust" / "him".
        if pause == .none, let first = nextForms.first, functionCategories.lineClosers.contains(first) {
            cost += 45
        }

        // Bonus: break at a pause, by its weight.
        switch pause {
        case .sentence: cost -= 30
        case .clause:   cost -= 20
        case .comma:    cost -= 12
        case .none:     break
        }

        // Bonus: break *before* a conjunction or relative/interrogative
        // pronoun. (ATAA: "Elle lui a dit / qu'il devait sortir".)
        let nextWord = firstWord(of: next)
        let opensCompound = nextWord.map { first in
            (following.flatMap(firstWord(of:)).map(openingForms) ?? [])
                .contains { compoundConjunctions.contains(first + " " + $0) }
        } ?? false
        if insideCompound {
            // No bonus for the half of a conjunction.
        } else if opensCompound {
            cost -= 15
        } else if let category = nextCategory {
            if category == .conjunction {
                cost -= 15
            } else if category == .pronoun, nextForms.contains(where: isRelativeOrInterrogative) {
                cost -= 10
            }
        }
        return cost
    }

    /// Penalty for breaking inside a linguistic unit, by the category of the
    /// function word that opens the unit. Articles and prepositions are the
    /// worst (you'd be leaving the noun stranded). Pronouns, auxiliaries and
    /// conjunctions are also bad but the conjunction case is sometimes
    /// unavoidable.
    private static func unitBreakCost(for category: SubtitleLinter.FunctionWordCategory) -> Double {
        switch category {
        case .article:     return 60
        case .preposition: return 60
        case .pronoun:     return 45
        case .auxiliary:   return 50
        case .negation:    return 40
        case .conjunction: return 25
        }
    }

    /// Conjunctions written in two words, as "first second". Breaking between
    /// the two reads as breaking a word. Language-neutral: none of these
    /// pairs means anything else in another of the supported languages.
    private static let compoundConjunctions: Set<String> = [
        // French
        "parce que", "alors que", "bien que", "pour que", "afin que", "tandis que", "dès que",
        "pendant que", "avant que", "après que", "sans que", "ainsi que", "tant que", "depuis que",
        "même si", "comme si", "sauf si", "ce que", "ce qui", "ce dont",
        // Spanish
        "así que", "para que", "ya que", "puesto que", "dado que", "mientras que", "siempre que",
        "sin que", "antes de", "después de", "de que", "a que",
        // Italian
        "anche se", "come se", "dopo che", "prima che", "visto che", "dato che", "così che",
        "senza che", "meno che",
        // Portuguese
        "ainda que", "mesmo que", "já que", "antes que", "depois que", "sem que", "assim que",
        "logo que", "desde que",
        // German
        "als ob", "so dass", "auch wenn", "selbst wenn", "ohne dass", "statt dass", "anstatt dass",
        // Dutch
        "ook al", "als of", "zo dat",
        // English
        // Relatives with their antecedent
        "lo que", "el que", "la que", "los que", "las que", "o que", "os que", "as que",
        "quello che", "quella che", "quelli che", "quelle che", "ciò che",
        "celui qui", "celle qui", "ceux qui", "celles qui", "celui que", "celle que", "ceux que", "celles que",
        "das was", "dat wat",
        "even if", "even though", "as if", "as though", "so that", "now that", "provided that",
        "except that", "rather than", "soon as", "long as", "well as", "in case",
    ]

    /// Heuristic: is this pronoun a relative or interrogative (que, qui,
    /// dont, où, who, which, what, where …)? These read better at the *start*
    /// of a line.
    private static func isRelativeOrInterrogative(_ word: String) -> Bool {
        relatives.contains(word)
    }

    private static let relatives: Set<String> = [
        // French
        "que", "qui", "quoi", "dont", "où", "lequel", "laquelle", "lesquels", "lesquelles",
        // English
        "who", "whom", "whose", "which", "what", "where", "when", "why", "how", "that",
        // German
        "der", "die", "das", "wem", "wen", "wessen", "was", "wo", "wie", "wann", "warum",
        // Spanish / Italian / Portuguese
        "quien", "quienes", "donde", "cuando", "como", "cuyo", "chi", "cui", "quale",
        // Dutch
        "wat", "wie", "waar", "wanneer", "hoe", "waarom",
    ]

    // MARK: - Words

    /// The forms to look a line's *last* word up under. An elided word closes
    /// on what follows its apostrophe ("qu'il" ends on "il"); an English
    /// contraction is its auxiliary ("don't", "he's").
    private static func closingForms(_ word: String) -> [String] {
        guard let apostrophe = word.lastIndex(of: "'") else { return [word] }
        var forms = [word]
        let tail = String(word[word.index(after: apostrophe)...])
        if !tail.isEmpty { forms.append(tail) }
        if word.hasSuffix("n't") { forms.append("n't") }
        if let head = word.split(separator: "'").first { forms.append(String(head)) }
        return forms
    }

    /// The forms to look a line's *first* word up under. An elided word opens
    /// on what precedes its apostrophe, with its vowel restored ("qu'il" opens
    /// on "que", "l'ami" on "le").
    private static func openingForms(_ word: String) -> [String] {
        guard let apostrophe = word.firstIndex(of: "'"), apostrophe > word.startIndex else { return [word] }
        let head = String(word[..<apostrophe])
        return [word, head, head + "e", head + "a", head + "o"]
    }

    /// Last word of a unit: lowercased, apostrophes straightened, surrounding
    /// punctuation dropped. Marks that stand alone ("Quoi ?", "Non »") are
    /// skipped, so the word is found behind them.
    private static func lastWord(of unit: String) -> String? {
        for token in tokens(unit).reversed() {
            if let word = bareWord(token) { return word }
        }
        return nil
    }

    private static func firstWord(of unit: String) -> String? {
        for token in tokens(unit) {
            if let word = bareWord(token) { return word }
        }
        return nil
    }

    private static func tokens(_ unit: String) -> [Substring] {
        unit.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" || $0 == "\u{202F}" })
    }

    private static func bareWord(_ token: Substring) -> String? {
        let trimmed = token.drop(while: { !$0.isLetter && !$0.isNumber })
            .reversed().drop(while: { !$0.isLetter && !$0.isNumber }).reversed()
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed).lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
    }
}

// MARK: - Line ends

/// What kind of pause a piece of text ends on. Shared by the wrapper and the
/// cue builders so they agree on what a finished sentence is — and that
/// "M." is not one.
public enum LineEnd {

    public enum Pause: Equatable, Sendable { case sentence, clause, comma, none }

    /// Quotes and brackets that may follow the punctuation that ends a
    /// sentence: `…who you are."`, `« Non. »`.
    private static let closers: Set<Character> = [
        "\"", "'", "\u{201D}", "\u{2019}", "\u{00BB}", ")", "]", " ", "\u{00A0}", "\u{202F}",
    ]

    /// Titles, as written with their full stop. Case matters: "M." is
    /// Monsieur, "m." ends a sentence about metres.
    private static let dottedTitles: Set<String> = [
        "M.", "MM.", "Mme.", "Mlle.", "Mr.", "Mrs.", "Ms.", "Dr.", "Drs.", "Prof.", "Pr.", "St.", "Ste.",
        "Sr.", "Sra.", "Srta.", "D.", "Dña.", "Hr.", "Fr.", "Dhr.", "Mevr.", "Mw.", "Sig.", "Dott.",
        "Dra.", "Mgr.", "Mt.", "Gen.", "Col.", "Lt.", "Sgt.", "Capt.", "Cpt.", "Rev.",
    ]
    /// Titles written without one (French and British usage).
    private static let bareTitles: Set<String> = [
        "Mme", "Mmes", "Mlle", "Mlles", "Mr", "Mrs", "Ms", "Dr", "Pr", "Mgr",
    ]
    /// Abbreviations that announce a number: "n° 5", "No. 5", "p. 12".
    private static let numberLabels: Set<String> = [
        "n\u{00B0}", "N\u{00B0}", "No.", "no.", "Nr.", "nr.", "p.", "pp.", "art.", "Art.", "vol.", "ch.",
    ]

    private static func lastToken(_ text: String) -> Substring? {
        text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" || $0 == "\u{202F}" || $0.isNewline })
            .last
    }

    private static func firstLetterOrDigit(_ text: String?) -> Character? {
        text?.first(where: { $0.isLetter || $0.isNumber })
    }

    /// `text` ends on a title or label whose other half is `next`.
    public static func isTitle(_ text: String, before next: String?) -> Bool {
        guard let token = lastToken(text).map(String.init),
              let first = firstLetterOrDigit(next) else { return false }
        if numberLabels.contains(token) { return first.isNumber }
        if dottedTitles.contains(token) || bareTitles.contains(token) { return first.isUppercase }
        // An initial: "J." / "Smith".
        if token.count == 2, token.last == ".", token.first!.isUppercase { return first.isUppercase }
        return false
    }

    /// The pause `text` ends on, given what follows it (`nil` when nothing
    /// is known to follow).
    public static func pause(after text: String, before next: String?) -> Pause {
        var body = Substring(text)
        while let last = body.last, closers.contains(last) { body = body.dropLast() }
        guard let last = body.last else { return .none }
        switch last {
        case "!", "?":
            return .sentence
        case "\u{2026}":
            return .clause
        case ".":
            if body.hasSuffix("..") { return .clause }
            if isTitle(String(body), before: next) { return .none }
            // A full stop before a lowercase word closed an abbreviation
            // ("etc."), not a sentence.
            if let first = firstLetterOrDigit(next), first.isLowercase { return .comma }
            return .sentence
        case ":", ";":
            return .clause
        case ",":
            return .comma
        default:
            return .none
        }
    }
}
