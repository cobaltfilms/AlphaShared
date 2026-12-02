import Foundation

// MARK: - Smart Formatter Settings

/// User-tunable settings for the typography pass ("Clean Up Typography…").
///
/// `removeTrailingPunctuation` is kept so saved settings still decode; no
/// rule reads it. Whether a cue ends with a full stop is a house-style
/// choice the norms disagree on, not something to strip unasked.
public struct SmartFormatterSettings: Equatable, Codable, Hashable {
    /// Curly quotes from straight ones, in the language's style (“ ”, „ “).
    /// Only when `straightDoubleQuotes` is off: subtitling ships straight
    /// quotes (#61, #76).
    public var smartQuotes: Bool
    /// Curly apostrophes and single quotes (’ ‘ ‚) become straight ('), as
    /// subtitle deliveries want (#76).
    public var straightApostrophes: Bool
    /// Curly double quotes and guillemets (“ ” „ « ») become straight (").
    /// The French print-typography profile keeps its guillemets: choosing it
    /// is asking for them.
    public var straightDoubleQuotes: Bool
    public var smartDashes: Bool
    public var smartEllipsis: Bool
    public var trimWhitespace: Bool
    public var collapseSpaces: Bool
    public var maxLines: Int
    public var removeTrailingPunctuation: Bool
    public var noLeadingNewline: Bool
    public var noTrailingNewline: Bool
    public var normalizeEllipsis: Bool
    public var normalizeDoublePunctuation: Bool
    /// Apply language-specific punctuation (French narrow-space before `; : ! ?`
    /// and guillemets, German low-opening quotes, etc.) driven by each track's
    /// language. When off, a single Western profile is used everywhere.
    public var localizedPunctuation: Bool
    /// When `localizedPunctuation` is on and the track is French, use the
    /// general French-typographic profile (guillemets « » with U+202F spacing)
    /// rather than the ATAA / Netflix subtitling profile (straight ASCII
    /// quotes, no narrow space). Defaults to `false` — the ATAA profile is the
    /// only one that matches professional French subtitling norms.
    public var frenchTypography: Bool

    public init(
        smartQuotes: Bool = true,
        straightApostrophes: Bool = true,
        straightDoubleQuotes: Bool = true,
        smartDashes: Bool = true,
        smartEllipsis: Bool = true,
        trimWhitespace: Bool = true,
        collapseSpaces: Bool = true,
        maxLines: Int = 2,
        removeTrailingPunctuation: Bool = true,
        noLeadingNewline: Bool = true,
        noTrailingNewline: Bool = true,
        normalizeEllipsis: Bool = true,
        normalizeDoublePunctuation: Bool = true,
        localizedPunctuation: Bool = true,
        frenchTypography: Bool = false
    ) {
        self.smartQuotes = smartQuotes
        self.straightApostrophes = straightApostrophes
        self.straightDoubleQuotes = straightDoubleQuotes
        self.smartDashes = smartDashes
        self.smartEllipsis = smartEllipsis
        self.trimWhitespace = trimWhitespace
        self.collapseSpaces = collapseSpaces
        self.maxLines = maxLines
        self.removeTrailingPunctuation = removeTrailingPunctuation
        self.noLeadingNewline = noLeadingNewline
        self.noTrailingNewline = noTrailingNewline
        self.normalizeEllipsis = normalizeEllipsis
        self.normalizeDoublePunctuation = normalizeDoublePunctuation
        self.localizedPunctuation = localizedPunctuation
        self.frenchTypography = frenchTypography
    }

    /// Lenient decoder: any key absent from older persisted settings falls back
    /// to its default rather than failing the whole decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SmartFormatterSettings.default
        smartQuotes = try c.decodeIfPresent(Bool.self, forKey: .smartQuotes) ?? d.smartQuotes
        straightApostrophes = try c.decodeIfPresent(Bool.self, forKey: .straightApostrophes) ?? d.straightApostrophes
        straightDoubleQuotes = try c.decodeIfPresent(Bool.self, forKey: .straightDoubleQuotes) ?? d.straightDoubleQuotes
        smartDashes = try c.decodeIfPresent(Bool.self, forKey: .smartDashes) ?? d.smartDashes
        smartEllipsis = try c.decodeIfPresent(Bool.self, forKey: .smartEllipsis) ?? d.smartEllipsis
        trimWhitespace = try c.decodeIfPresent(Bool.self, forKey: .trimWhitespace) ?? d.trimWhitespace
        collapseSpaces = try c.decodeIfPresent(Bool.self, forKey: .collapseSpaces) ?? d.collapseSpaces
        maxLines = try c.decodeIfPresent(Int.self, forKey: .maxLines) ?? d.maxLines
        removeTrailingPunctuation = try c.decodeIfPresent(Bool.self, forKey: .removeTrailingPunctuation) ?? d.removeTrailingPunctuation
        noLeadingNewline = try c.decodeIfPresent(Bool.self, forKey: .noLeadingNewline) ?? d.noLeadingNewline
        noTrailingNewline = try c.decodeIfPresent(Bool.self, forKey: .noTrailingNewline) ?? d.noTrailingNewline
        normalizeEllipsis = try c.decodeIfPresent(Bool.self, forKey: .normalizeEllipsis) ?? d.normalizeEllipsis
        normalizeDoublePunctuation = try c.decodeIfPresent(Bool.self, forKey: .normalizeDoublePunctuation) ?? d.normalizeDoublePunctuation
        localizedPunctuation = try c.decodeIfPresent(Bool.self, forKey: .localizedPunctuation) ?? d.localizedPunctuation
        frenchTypography = try c.decodeIfPresent(Bool.self, forKey: .frenchTypography) ?? d.frenchTypography
    }

    public static let `default` = SmartFormatterSettings()
}

// MARK: - Rules, as Clean Up Typography offers them

/// The typography pass's rules as one checkbox each (Format ▸ Clean Up
/// Typography…, #76). Each maps onto the settings that implement it; turning
/// one on or off writes those settings, so the sheet and Settings ▸ Smart
/// Formatting stay one source of truth.
public enum TypographyRule: String, CaseIterable, Identifiable, Sendable {
    case straightApostrophes, straightDoubleQuotes, ellipsis, dashes, doublePunctuation
    case languagePunctuation, whitespace

    public var id: String { rawValue }

    public func isOn(in settings: SmartFormatterSettings) -> Bool {
        switch self {
        case .straightApostrophes:  return settings.straightApostrophes
        case .straightDoubleQuotes: return settings.straightDoubleQuotes
        case .ellipsis:             return settings.smartEllipsis || settings.normalizeEllipsis
        case .dashes:               return settings.smartDashes
        case .doublePunctuation:    return settings.normalizeDoublePunctuation
        case .languagePunctuation:  return settings.localizedPunctuation
        case .whitespace:
            return settings.trimWhitespace || settings.collapseSpaces
                || settings.noLeadingNewline || settings.noTrailingNewline
        }
    }

    public func set(_ on: Bool, in settings: inout SmartFormatterSettings) {
        switch self {
        case .straightApostrophes:  settings.straightApostrophes = on
        case .straightDoubleQuotes: settings.straightDoubleQuotes = on
        case .ellipsis:             settings.smartEllipsis = on; settings.normalizeEllipsis = on
        case .dashes:               settings.smartDashes = on
        case .doublePunctuation:    settings.normalizeDoublePunctuation = on
        case .languagePunctuation:  settings.localizedPunctuation = on
        case .whitespace:
            settings.trimWhitespace = on; settings.collapseSpaces = on
            settings.noLeadingNewline = on; settings.noTrailingNewline = on
        }
    }

    /// `settings` with this rule on or off.
    public func applied(_ on: Bool, to settings: SmartFormatterSettings) -> SmartFormatterSettings {
        var copy = settings
        set(on, in: &copy)
        return copy
    }
}

// MARK: - Punctuation Profile

/// Language-specific glyphs and spacing rules for the typography pass.
///
/// Two French profiles are shipped:
///
/// - `.frenchSubtitling` (default for `fr-…`) follows the **ATAA *Normes de
///   sous-titrage français***: straight ASCII double quotes `"…"` (no
///   guillemets, no inner narrow space) and **no** narrow no-break space
///   before `; : ! ?`. This is the only behaviour that matches the ATAA /
///   Netflix subtitling specs.
/// - `.frenchTypographic` preserves the older behaviour (guillemets `« »` with
///   U+202F spacing) for users who want general French typography. Selectable
///   via `Settings → Smart Formatter → French typography`.
public struct PunctuationProfile: Equatable {
    public var openDouble: Character
    public var closeDouble: Character
    public var openSingle: Character
    public var closeSingle: Character
    /// Which spaces French punctuation takes.
    public enum Spacing: Equatable, Sendable {
        /// None: the mark sits against the word.
        case none
        /// French subtitling: a no-break space (U+00A0) before `? ! : ;`, as
        /// Netflix French requires and ATAA's examples show. U+00A0 rather
        /// than the narrow U+202F because every delivery format can carry it.
        case subtitling
        /// Canadian French: before the colon only.
        case canadian
        /// Print typography: narrow no-break space (U+202F) before `? ! ;`
        /// and inside guillemets, full no-break space before the colon.
        case typographic
    }
    public var spacing: Spacing

    /// True for the print-typography profile. Kept for callers that only
    /// asked "narrow spaces or not".
    public var frenchSpacing: Bool { spacing == .typographic }

    public static let western = PunctuationProfile(
        openDouble: "\u{201C}", closeDouble: "\u{201D}",
        openSingle: "\u{2018}", closeSingle: "\u{2019}",
        spacing: .none)

    /// French subtitling: straight ASCII double quotes and a no-break space
    /// before `? ! : ;` (owner decision 2026-11-10, after the norms were
    /// re-read). This is the default for `fr-…` cues.
    public static let frenchSubtitling = PunctuationProfile(
        openDouble: "\"", closeDouble: "\"",
        openSingle: "\u{2018}", closeSingle: "\u{2019}",
        spacing: .subtitling)

    /// Canadian French subtitling: as above, with a space before the colon
    /// only.
    public static let frenchCanadianSubtitling = PunctuationProfile(
        openDouble: "\"", closeDouble: "\"",
        openSingle: "\u{2018}", closeSingle: "\u{2019}",
        spacing: .canadian)

    /// General French typography (guillemets + narrow spacing). Opt-in only.
    public static let frenchTypographic = PunctuationProfile(
        openDouble: "\u{00AB}", closeDouble: "\u{00BB}",          // « »
        openSingle: "\u{2018}", closeSingle: "\u{2019}",
        spacing: .typographic)

    /// Backwards-compatibility alias — kept so any external caller that
    /// references `PunctuationProfile.french` still compiles. Identical to
    /// `.frenchTypographic`; the default for `fr-…` is `.frenchSubtitling`.
    public static let french = frenchTypographic

    public static let german = PunctuationProfile(
        openDouble: "\u{201E}", closeDouble: "\u{201C}",          // „ "
        openSingle: "\u{201A}", closeSingle: "\u{2018}",
        spacing: .none)

    /// Resolve a profile from a BCP-47 tag. Unknown languages get the Western
    /// profile. `fr-…` defaults to the ATAA-compliant subtitling profile
    /// unless the user has explicitly opted into French typography in settings.
    public static func forLanguage(_ bcp47: String?, useTypographicFrench: Bool = false) -> PunctuationProfile {
        let parts = (bcp47 ?? "").split(separator: "-").map { $0.lowercased() }
        let primary = parts.first ?? ""
        switch primary {
        case "fr":
            if useTypographicFrench { return .frenchTypographic }
            return parts.dropFirst().contains("ca") ? .frenchCanadianSubtitling : .frenchSubtitling
        case "de":          return .german
        default:            return .western
        }
    }
}

// MARK: - Smart Formatter

/// Pure `String → String` transformations that clean up raw subtitle text:
/// OCR dumps, mis-formatted exports, double spaces, ASCII punctuation, etc.
///
/// - `format(_:settings:language:)` returns the cleaned text.
/// - `willChange(input:settings:language:)` lets callers preview whether the
///   transformation is a no-op (avoids spurious model updates).
public enum SmartFormatter {
    public static func format(
        _ text: String,
        settings: SmartFormatterSettings = .default,
        language: DetectedLanguage? = nil
    ) -> String {
        var s = text

        if settings.noLeadingNewline {
            while s.hasPrefix("\n") || s.hasPrefix("\r") { s.removeFirst() }
        }
        if settings.noTrailingNewline {
            while s.hasSuffix("\n") || s.hasSuffix("\r") { s.removeLast() }
        }
        if settings.trimWhitespace {
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if settings.collapseSpaces {
            // Collapse runs of spaces (not newlines) into a single space. A
            // no-break space is left alone: someone put it there to keep
            // "Quoi ?" or "50 %" on one line.
            s = collapseSpaces(s)
        }

        // Skip quote/dash/ellipsis transforms for RTL or CJK — those scripts
        // don't use ASCII smart punctuation.
        let skipWesternPunctuation = language.map { isRTorCJK($0.script) } ?? false
        let profile = settings.localizedPunctuation
            ? PunctuationProfile.forLanguage(language?.bcp47, useTypographicFrench: settings.frenchTypography)
            : .western

        if settings.normalizeDoublePunctuation, !skipWesternPunctuation {
            s = normalizeDoublePunctuation(s)
        }
        if settings.smartEllipsis || settings.normalizeEllipsis, !skipWesternPunctuation {
            s = ellipsis(s, toGlyph: settings.smartEllipsis, collapseLongRuns: settings.normalizeEllipsis)
        }
        // English keeps its double hyphen: it marks an interruption, and
        // Netflix English permits neither an en nor an em dash.
        let primaryLanguage = language?.bcp47.split(separator: "-").first.map { $0.lowercased() }
        if settings.smartDashes, !skipWesternPunctuation, primaryLanguage != "en" {
            s = smartDashes(s)
        }
        if !skipWesternPunctuation {
            if profile.spacing == .typographic, settings.straightDoubleQuotes || settings.smartQuotes {
                // French print typography: guillemets, which is what
                // choosing that profile asks for.
                s = smartQuotes(s, profile: profile)
            } else if settings.straightDoubleQuotes {
                s = straightDoubleQuotes(s)
            } else if settings.smartQuotes {
                s = smartQuotes(s, profile: profile)
            }
            if settings.straightApostrophes {
                s = straightSingleQuotes(s)
            }
        }
        if profile.spacing != .none, !skipWesternPunctuation {
            s = applyFrenchSpacing(s, profile.spacing)
        }

        if settings.maxLines > 0 {
            s = limitLines(s, max: settings.maxLines)
        }

        return s
    }

    /// Returns the cleaned text only if it differs from the input. Caller can
    /// use this to avoid round-tripping unchanged text through the model.
    public static func willChange(
        input: String,
        settings: SmartFormatterSettings = .default,
        language: DetectedLanguage? = nil
    ) -> String? {
        let cleaned = format(input, settings: settings, language: language)
        return cleaned == input ? nil : cleaned
    }

    // MARK: - Rule implementations

    private static func collapseSpaces(_ s: String) -> String {
        // Replace runs of horizontal whitespace (space, tab) with a single space,
        // but preserve \n.
        var out = ""
        var inSpace = false
        for ch in s {
            if ch == "\n" {
                out.append(ch)
                inSpace = false
            } else if ch == " " || ch == "\t" {
                if !inSpace { out.append(" "); inSpace = true }
            } else {
                out.append(ch)
                inSpace = false
            }
        }
        return out
    }

    /// The two ellipsis rules. `toGlyph` turns three full stops into "…"
    /// (U+2026); `collapseLongRuns` reduces four or more full stops, or
    /// several ellipsis glyphs in a row, to a single ellipsis.
    private static func ellipsis(_ s: String, toGlyph: Bool, collapseLongRuns: Bool) -> String {
        var out = ""
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            if chars[i] == "." || chars[i] == "\u{2026}" {
                var end = i
                var dots = 0, glyphs = 0
                while end < chars.count, chars[end] == "." || chars[end] == "\u{2026}" {
                    if chars[end] == "." { dots += 1 } else { glyphs += 1 }
                    end += 1
                }
                let run = String(chars[i..<end])
                let isPlainEllipsis = dots == 3 && glyphs == 0
                let isLongRun = (dots > 3 && glyphs == 0) || glyphs > 1 || (glyphs >= 1 && dots >= 1)
                if isPlainEllipsis {
                    out += toGlyph ? "\u{2026}" : run
                } else if isLongRun, collapseLongRuns {
                    out += toGlyph || glyphs > 0 ? "\u{2026}" : "..."
                } else {
                    out += run
                }
                i = end
            } else {
                out.append(chars[i])
                i += 1
            }
        }
        return out
    }

    /// "--" → "–", "---" (or longer) → "—"
    private static func smartDashes(_ s: String) -> String {
        var out = ""
        let scalars = Array(s)
        var i = 0
        while i < scalars.count {
            if scalars[i] == "-" && i + 1 < scalars.count && scalars[i + 1] == "-" {
                // count run of dashes
                var runEnd = i
                while runEnd < scalars.count && scalars[runEnd] == "-" { runEnd += 1 }
                let runLen = runEnd - i
                if runLen >= 3 {
                    out.append("\u{2014}") // em dash
                } else {
                    out.append("\u{2013}") // en dash
                }
                i = runEnd
            } else {
                out.append(scalars[i])
                i += 1
            }
        }
        return out
    }

    /// Replace straight quotes with the profile's quotes.
    ///
    /// A double quote opens at the start of the text, after a space, a line
    /// break, an opening bracket or a dash; anywhere else it closes — so
    /// `"Stop!"` closes after the `!`, which a "closes only after a letter"
    /// rule got wrong. A single quote after a letter or digit is an
    /// apostrophe (`don't`, `dogs'`). Before a letter it opens a quotation
    /// only when a closing one follows; otherwise it is an apostrophe too
    /// (`'em`, `'90s`).
    private static func smartQuotes(_ s: String, profile: PunctuationProfile = .western) -> String {
        let chars = Array(s)
        func opensAfter(_ index: Int) -> Bool {
            guard index > 0 else { return true }
            let prev = chars[index - 1]
            return prev.isWhitespace || "([{-\u{2013}\u{2014}\u{00AB}\u{201C}\u{201E}\u{2018}".contains(prev)
        }
        func isWordCharacter(_ index: Int) -> Bool {
            chars.indices.contains(index) && (chars[index].isLetter || chars[index].isNumber)
        }
        /// A later single quote that can close: stuck to what precedes it and
        /// not followed by a letter.
        func closingSingleFollows(_ index: Int) -> Bool {
            var j = index + 1
            while j < chars.count, chars[j] != "\n" {
                if chars[j] == "'", !chars[j - 1].isWhitespace, !isWordCharacter(j + 1) { return true }
                j += 1
            }
            return false
        }
        var out = ""
        for (i, ch) in chars.enumerated() {
            if ch == "\"" {
                out.append(opensAfter(i) ? profile.openDouble : profile.closeDouble)
            } else if ch == "'" {
                if isWordCharacter(i - 1) {
                    out.append("\u{2019}")                       // apostrophe or closing
                } else if opensAfter(i), isWordCharacter(i + 1), closingSingleFollows(i) {
                    out.append(profile.openSingle)
                } else {
                    out.append("\u{2019}")
                }
            } else {
                out.append(ch)
            }
        }
        return out
    }

    /// Replace typographic quotes and apostrophes with straight ASCII
    /// equivalents — the inverse of `smartQuotes` for tracks that must ship
    /// straight quotes (ATAA / Netflix subtitling specs, #61).
    /// `‘ ’ ‚` → `'`, `“ ” „ « »` → `"`.
    public static func straightQuotes(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "\u{2018}", "\u{2019}", "\u{201A}":   // ‘ ’ ‚
                out.append("'")
            case "\u{201C}", "\u{201D}", "\u{201E}",   // “ ” „
                 "\u{00AB}", "\u{00BB}":               // « »
                out.append("\"")
            default:
                out.append(ch)
            }
        }
        return out
    }

    /// `‘ ’ ‚` → `'`: apostrophes and single quotes.
    public static func straightSingleQuotes(_ s: String) -> String {
        String(s.map { "\u{2018}\u{2019}\u{201A}".contains($0) ? "'" : $0 })
    }

    /// `“ ” „ « »` → `"`: double quotes and guillemets. The space French
    /// puts inside guillemets goes with them: `« Bonjour »` → `"Bonjour"`.
    public static func straightDoubleQuotes(_ s: String) -> String {
        func isInnerSpace(_ c: Character) -> Bool { c == " " || c == "\u{00A0}" || c == "\u{202F}" }
        var out: [Character] = []
        var skipSpace = false
        for ch in s {
            if skipSpace, isInnerSpace(ch) { continue }
            skipSpace = false
            switch ch {
            case "\u{00AB}":
                out.append("\"")
                skipSpace = true
            case "\u{00BB}":
                while let last = out.last, isInnerSpace(last) { out.removeLast() }
                out.append("\"")
            case "\u{201C}", "\u{201D}", "\u{201E}":
                out.append("\"")
            default:
                out.append(ch)
            }
        }
        return String(out)
    }

    /// French spacing. A no-break space precedes `; : ! ?` (the colon only,
    /// in Canadian French) and sits inside guillemets; one also stands
    /// between a number and `%` or a currency sign. Subtitling uses U+00A0
    /// throughout; print typography uses the narrow U+202F except before the
    /// colon. Existing spaces in those positions are normalised; missing ones
    /// are inserted. Idempotent.
    ///
    /// Left alone: the colon of a time or a ratio (`12:30`), of a URL
    /// (`http://`), a mark that follows another mark (`?!`), and a mark with
    /// nothing before it on its line.
    private static func applyFrenchSpacing(_ s: String, _ mode: PunctuationProfile.Spacing) -> String {
        let nnbsp: Character = "\u{202F}"
        let nbsp: Character = "\u{00A0}"
        let narrow: Character = mode == .typographic ? nnbsp : nbsp
        func isSpace(_ c: Character) -> Bool { c == " " || c == nbsp || c == nnbsp }
        let spaced: Set<Character> = mode == .canadian ? [":", "\u{00BB}"] : [";", ":", "!", "?", "\u{00BB}"]
        let chars = Array(s)
        var out: [Character] = []
        for (i, ch) in chars.enumerated() {
            if spaced.contains(ch) {
                let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
                let prev: Character? = out.last
                let betweenDigits = ch == ":" && (prev?.isNumber ?? false) && (next?.isNumber ?? false)
                let opensURL = ch == ":" && next == "/"
                let afterMark = prev.map { "?!".contains($0) } ?? false
                if betweenDigits || opensURL || afterMark {
                    out.append(ch)
                    continue
                }
                // Drop any space(s) just emitted, then add exactly one.
                while let last = out.last, isSpace(last) { out.removeLast() }
                if let last = out.last, last != "\n" { out.append(ch == ":" ? nbsp : narrow) }
                out.append(ch)
            } else if ch == "%" || ch == "\u{20AC}" || ch == "$" || ch == "\u{00A3}" {
                // "50 %", "10 €": the sign stays with its number. A space is
                // inserted before "%" only; a currency sign written against
                // its number ("10€", "$10") is left as typed.
                var trailing = 0
                while trailing < out.count, isSpace(out[out.count - 1 - trailing]) { trailing += 1 }
                let before: Character? = out.count > trailing ? out[out.count - 1 - trailing] : nil
                if before?.isNumber ?? false, trailing > 0 || ch == "%" {
                    out.removeLast(trailing)
                    out.append(nbsp)
                }
                out.append(ch)
            } else if ch == "\u{00AB}" {
                out.append(ch)
                // Exactly one space after «: inserted here when none
                // follows, converted by the branch below when one does.
                let nextIsSpace = i + 1 < chars.count && isSpace(chars[i + 1])
                if !nextIsSpace { out.append(narrow) }
            } else if isSpace(ch), let last = out.last, last == "\u{00AB}" {
                out.append(narrow)
            } else {
                out.append(ch)
            }
        }
        return String(out)
    }

    /// Compress runs of identical ASCII end punctuation: "!!!" → "!", "???" → "?",
    /// ",,," → ",", ";;;" → ";", "..." → "…". Already handled by normalizeEllipsis.
    private static func normalizeDoublePunctuation(_ s: String) -> String {
        var out = ""
        let scalars = Array(s)
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            if c == "!" || c == "?" || c == "," || c == ";" || c == ":" {
                out.append(c)
                i += 1
                while i < scalars.count && scalars[i] == c { i += 1 }
            } else {
                out.append(c)
                i += 1
            }
        }
        return out
    }

    /// Cap the number of `\n`-separated lines. Excess lines are joined onto the
    /// last allowed line at the nearest preceding space.
    private static func limitLines(_ s: String, max: Int) -> String {
        let lines = s.components(separatedBy: "\n")
        guard lines.count > max else { return s }
        let head = Array(lines.prefix(max - 1))
        let tail = lines[(max - 1)...].joined(separator: " ")
        let collapsed = tail.replacingOccurrences(of: "  ", with: " ")
        return (head + [collapsed]).joined(separator: "\n")
    }

    // MARK: - Helpers

    private static func isRTorCJK(_ script: WritingScript?) -> Bool {
        guard let script else { return false }
        return script.isRTL
            || script == .hanSimplified
            || script == .hanTraditional
            || script == .hangul
            || script == .kana
            || script == .thai
            || script == .devanagari
    }
}
