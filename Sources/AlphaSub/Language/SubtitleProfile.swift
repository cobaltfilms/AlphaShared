import Foundation
import AlphaSubCore

// MARK: - Delivery Context

/// Where the track will be played. Drives the per-language profile defaults:
/// cinema, streaming, broadcast TV and generic web video all have different
/// CPS, CPL and gap rules. See `docs/SUBTITLE_REFORMATTING_RULES.md` §2.
public enum SubtitleDeliveryContext: String, CaseIterable, Codable, Equatable, Identifiable {
    case cinema      // ATAA / DCP / theatrical
    case streaming   // Netflix, Amazon, Apple TV+ …
    case television  // broadcast TV (BBC, ARD-ZDF …)
    case video       // YouTube, Vimeo, internal — the loose default

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cinema:     return String(localized: "Cinema / DCP")
        case .streaming:  return String(localized: "Streaming")
        case .television: return String(localized: "Television")
        case .video:      return String(localized: "Video (web / internal)")
        }
    }
}

// MARK: - Content Class

/// Some platforms split thresholds between adult and children's content. The
/// child variant halves the CPS budget but otherwise reuses the same
/// per-language profile.
public enum SubtitleContentClass: String, CaseIterable, Codable, Equatable, Identifiable {
    case adult
    case children

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .adult:    return String(localized: "Adult")
        case .children: return String(localized: "Children")
        }
    }
}

// MARK: - Subtitle Profile

/// Authoritative per-language + per-delivery-context defaults for the linter,
/// the line wrapper and the typography pass. Values are quoted from the
/// references listed in `docs/SUBTITLE_REFORMATTING_RULES.md` §2 and §12.
///
/// `SubtitleProfile` is the *only* place these numbers live; callers should
/// always resolve a profile via `SubtitleProfile.default(for:context:class:)`
/// and pass it down rather than hard-coding constants. The numbers are
/// **defaults the user can override** in Settings — they are not locks.
public struct SubtitleProfile: Equatable, Hashable {

    // MARK: Layout
    public var maxCPL: Int
    public var maxLines: Int

    // MARK: Timing
    /// Minimum acceptable on-screen duration, in **frames at the track's frame
    /// rate** (ATAA: 16 frames ≈ 0.67 s @24). Use `minDurationSeconds(at:)`.
    public var minDurationFrames: Int64
    public var maxDurationSeconds: Double
    public var gapMinFrames: Int64

    // MARK: Reading speed
    public var cpsMaxAdult: Double
    public var cpsMaxChildren: Double

    // MARK: Typography
    public var openQuote: Character
    public var closeQuote: Character
    public var narrowSpaceBeforeHighPunct: Bool
    public var forbidCharacters: Set<Character>
    public var dialogueDash: String         // e.g. "– " (ATAA), "- " (Netflix EN)
    public var usesEllipsisContinuation: Bool
    public var accentedCapitals: Bool

    // MARK: Frame-rate-aware helpers

    public func minDurationSeconds(at frameRate: FrameRate) -> Double {
        let fps = max(1, frameRate.value)
        return Double(minDurationFrames) / fps
    }

    public func maxDurationSecondsValue() -> Double { maxDurationSeconds }
    public func gapMinSeconds(at frameRate: FrameRate) -> Double {
        let fps = max(1, frameRate.value)
        return Double(gapMinFrames) / fps
    }

    public func cpsLimit(for contentClass: SubtitleContentClass) -> Double {
        contentClass == .children ? cpsMaxChildren : cpsMaxAdult
    }

    // MARK: - Bundled presets

    /// French cinema (ATAA *Normes de sous-titrage français*, v2022.4).
    /// The only profile that defines the ATAA-specific forbid-list
    /// (semicolons, parentheses, brackets) and the straight-quote rule.
    public static let frCinema = SubtitleProfile(
        maxCPL: 40, maxLines: 2,
        minDurationFrames: 4, maxDurationSeconds: 30, gapMinFrames: 1,
        cpsMaxAdult: 25, cpsMaxChildren: 20,
        openQuote: "\"", closeQuote: "\"",
        narrowSpaceBeforeHighPunct: false,
        forbidCharacters: [";", "(", ")", "[", "]"],
        dialogueDash: "– ", usesEllipsisContinuation: false,
        accentedCapitals: true)

    /// French streaming — Netflix-style thresholds but with ATAA's
    /// straight-quote / no-narrow-space typography.
    public static let frStreaming = SubtitleProfile(
        maxCPL: 42, maxLines: 2,
        minDurationFrames: 4, maxDurationSeconds: 30, gapMinFrames: 1,
        cpsMaxAdult: 25, cpsMaxChildren: 20,
        openQuote: "\"", closeQuote: "\"",
        narrowSpaceBeforeHighPunct: false,
        forbidCharacters: [";"],
        dialogueDash: "– ", usesEllipsisContinuation: false,
        accentedCapitals: true)

    /// English BBC — 37 CPL, 160–180 WPM (≈15–17 CPS).
    public static let enBBC = SubtitleProfile(
        maxCPL: 37, maxLines: 2,
        minDurationFrames: 20, maxDurationSeconds: 6, gapMinFrames: 1,
        cpsMaxAdult: 17, cpsMaxChildren: 13,
        openQuote: "\u{201C}", closeQuote: "\u{201D}",
        narrowSpaceBeforeHighPunct: false,
        forbidCharacters: [],
        dialogueDash: "- ", usesEllipsisContinuation: false,
        accentedCapitals: false)

    /// English Netflix — 42 CPL, 17/13 CPS, 5/6 s min, 7 s max.
    public static let enNetflix = SubtitleProfile(
        maxCPL: 42, maxLines: 2,
        minDurationFrames: 20, maxDurationSeconds: 7, gapMinFrames: 2,
        cpsMaxAdult: 17, cpsMaxChildren: 13,
        openQuote: "\"", closeQuote: "\"",
        narrowSpaceBeforeHighPunct: false,
        forbidCharacters: [],
        dialogueDash: "- ", usesEllipsisContinuation: false,
        accentedCapitals: false)

    /// Spanish Netflix — 42 CPL, 17/13 CPS, paired ¿?/¡! expected.
    public static let esNetflix = SubtitleProfile(
        maxCPL: 42, maxLines: 2,
        minDurationFrames: 20, maxDurationSeconds: 7, gapMinFrames: 2,
        cpsMaxAdult: 17, cpsMaxChildren: 13,
        openQuote: "\u{00AB}", closeQuote: "\u{00BB}",
        narrowSpaceBeforeHighPunct: false,
        forbidCharacters: [],
        dialogueDash: "— ", usesEllipsisContinuation: false,
        accentedCapitals: false)

    /// German Netflix — 42 CPL (compounds may push longer), ~20 CPS.
    public static let deNetflix = SubtitleProfile(
        maxCPL: 42, maxLines: 2,
        minDurationFrames: 20, maxDurationSeconds: 7, gapMinFrames: 2,
        cpsMaxAdult: 20, cpsMaxChildren: 13,
        openQuote: "\"", closeQuote: "\"",
        narrowSpaceBeforeHighPunct: false,
        forbidCharacters: [],
        dialogueDash: "- ", usesEllipsisContinuation: false,
        accentedCapitals: false)

    /// Italian, Portuguese, Dutch — Netflix-style thresholds.
    public static let latinNetflix = SubtitleProfile(
        maxCPL: 42, maxLines: 2,
        minDurationFrames: 20, maxDurationSeconds: 7, gapMinFrames: 2,
        cpsMaxAdult: 17, cpsMaxChildren: 13,
        openQuote: "\u{201C}", closeQuote: "\u{201D}",
        narrowSpaceBeforeHighPunct: false,
        forbidCharacters: [],
        dialogueDash: "- ", usesEllipsisContinuation: false,
        accentedCapitals: false)

    /// Generic Latin fallback when we have no specific profile.
    public static let genericLatin = latinNetflix

    // MARK: - Resolution

    /// Pick the best bundled profile for a BCP-47 tag + delivery context. The
    /// `context` argument is a hint: for the two FR profiles the context
    /// actually changes the numbers; everywhere else we keep Netflix-style
    /// streaming thresholds because they are the strictest.
    public static func `default`(
        for languageTag: String?,
        context: SubtitleDeliveryContext = .streaming,
        contentClass: SubtitleContentClass = .adult
    ) -> SubtitleProfile {
        let primary = (languageTag ?? "")
            .split(separator: "-").first.map { $0.lowercased() } ?? ""

        switch primary {
        case "fr":
            return context == .cinema ? .frCinema : .frStreaming
        case "en":
            return context == .television ? .enBBC : .enNetflix
        case "es":
            return .esNetflix
        case "de":
            return .deNetflix
        case "it", "pt", "nl":
            return .latinNetflix
        default:
            return .genericLatin
        }
    }
}

// MARK: - Thresholds bridge

extension LintThresholds {
    /// Build linter thresholds from a `SubtitleProfile` + the track's frame
    /// rate (so `minDurationFrames` becomes real seconds). The
    /// `balanceRatio` and `cpsLimit` are passed through verbatim because they
    /// are display/user choices, not per-language numbers.
    public init(profile: SubtitleProfile,
                frameRate: FrameRate,
                cpsLimit: Double? = nil,
                balanceRatio: Double = 0.5) {
        self.init(
            cplLimit: profile.maxCPL,
            maxLines: profile.maxLines,
            gapFrames: Int(profile.gapMinFrames),
            minDurationSeconds: profile.minDurationSeconds(at: frameRate),
            maxDurationSeconds: profile.maxDurationSeconds,
            balanceRatio: balanceRatio)
        // stash the resolved CPS limit on a parallel property if we ever add one
        self.cpsLimit = cpsLimit ?? profile.cpsLimit(for: .adult)
    }
}
