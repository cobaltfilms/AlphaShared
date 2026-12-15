import Foundation
import CoreGraphics
import AlphaSubCore
import AlphaSubLanguage

// MARK: - Conformance issue model

/// The kind of conformance rule a `ConformanceIssue` reports. Used by the UI to
/// group issues, choose an icon, and decide whether an automatic fix is
/// available. Kinds whose name starts with `autoFixable` can be corrected by
/// `ConformanceValidator.applyFixes(_:to:)`; the others require manual editing
/// (timing, character set, overlap, empty cues, zero-hour offset).
public enum ConformanceKind: String, Equatable, CaseIterable {
    // Auto-fixable (text / layout)
    case lineTooLong
    case tooManyLines
    // Auto-fixable (timing)
    case cueTooShort
    case cueTooLong
    // Manual
    case readingSpeedTooHigh
    case gapTooSmall
    case overlap
    case zeroHourStart
    case stlUnrepresentable
    case stlTextFieldOverflow
    case unsupportedFrameRate
    case frameRateMismatch
    case emptyCues
    case styleNotCarried
    /// Two subtitles on screen together, their text in the same place
    /// (`SubtitleOverlapCheck`). DCP formats only.
    case overlapOnScreen
    /// Not a fault: cues of an imported DCP track that the file check could
    /// not judge, because they are no longer placed and worded as the file
    /// had them. See `isInformation`.
    case notComparedWithFile

    /// True for a kind that reports no fault, only what a check could not
    /// look at — to be shown as information.
    public var isInformation: Bool { self == .notComparedWithFile }

    /// Whether `ConformanceValidator.applyFixes(_:to:)` can try to resolve
    /// issues of this kind automatically.
    public var isAutoFixable: Bool {
        switch self {
        case .lineTooLong, .tooManyLines, .cueTooShort, .cueTooLong:
            return true
        case .readingSpeedTooHigh, .gapTooSmall, .overlap,
             .zeroHourStart, .stlUnrepresentable, .stlTextFieldOverflow,
             .unsupportedFrameRate, .frameRateMismatch, .emptyCues,
             .styleNotCarried, .overlapOnScreen, .notComparedWithFile:
            return false
        }
    }

    /// Short, localized label for the Issues panel (mirrors `CueIssue.Category.label`).
    public var label: String {
        switch self {
        case .lineTooLong:          return String(localized: "Line too long")
        case .tooManyLines:         return String(localized: "Too many lines")
        case .cueTooShort:          return String(localized: "Too short")
        case .cueTooLong:           return String(localized: "Too long")
        case .readingSpeedTooHigh:  return String(localized: "Reading speed")
        case .gapTooSmall:          return String(localized: "Gap too small")
        case .overlap:              return String(localized: "Overlap")
        case .zeroHourStart:        return String(localized: "Zero-hour start")
        case .stlUnrepresentable:   return String(localized: "Unsupported character")
        case .stlTextFieldOverflow: return String(localized: "Text field overflow")
        case .unsupportedFrameRate: return String(localized: "Frame rate")
        case .frameRateMismatch:   return String(localized: "Frame rate mismatch")
        case .emptyCues:            return String(localized: "Empty cue")
        case .styleNotCarried:      return String(localized: "Styling not carried")
        case .overlapOnScreen:      return String(localized: "Overlap on screen")
        case .notComparedWithFile:  return String(localized: "Not compared with the file")
        }
    }

    /// SF Symbol for the Issues panel (mirrors `CueIssue.Category.symbol`).
    public var symbol: String {
        switch self {
        case .lineTooLong:          return "arrow.left.and.right"
        case .tooManyLines:         return "text.alignleft"
        case .cueTooShort:          return "timer"
        case .cueTooLong:           return "timer"
        case .readingSpeedTooHigh:  return "speedometer"
        case .gapTooSmall:          return "arrow.left.and.right.square"
        case .overlap:              return "exclamationmark.2"
        case .zeroHourStart:        return "clock"
        case .stlUnrepresentable:   return "exclamationmark.triangle"
        case .stlTextFieldOverflow: return "text.badge.minus"
        case .unsupportedFrameRate: return "film"
        case .frameRateMismatch:   return "speedometer"
        case .emptyCues:            return "text.bubble"
        case .styleNotCarried:      return "italic"
        case .overlapOnScreen:      return "rectangle.on.rectangle"
        case .notComparedWithFile:  return "info.circle"
        }
    }
}

/// A single way in which a set of subtitles fails a target format's delivery
/// spec, with a human explanation and a concrete fix.
public struct ConformanceIssue: Identifiable, Equatable {
    public enum Severity: Int, Comparable {
        case warning, error
        public static func < (l: Severity, r: Severity) -> Bool { l.rawValue < r.rawValue }
    }

    public let id = UUID()
    public let severity: Severity
    public let kind: ConformanceKind
    /// 1-based cue numbers this issue affects (empty = whole document).
    public let cueNumbers: [Int]
    public let title: String
    public let detail: String
    public let fix: String

    public static func == (l: ConformanceIssue, r: ConformanceIssue) -> Bool { l.id == r.id }

    /// "Lines 3, 7, 12 (+5 more)" — for display. The cue numbers ARE the
    /// 1-based line numbers of the cues that tripped the rule.
    public var cueList: String {
        guard !cueNumbers.isEmpty else { return "" }
        let shown = cueNumbers.prefix(10).map(String.init).joined(separator: ", ")
        let extra = cueNumbers.count > 10 ? " (+\(cueNumbers.count - 10) more)" : ""
        return "Line\(cueNumbers.count == 1 ? "" : "s") \(shown)\(extra)"
    }
}

// MARK: - Per-format delivery spec

/// Numeric/structural limits for a delivery target. `nil` means "not checked".
public struct FormatSpec {
    public var displayName: String
    public var maxCharsPerLine: Int?
    public var maxLines: Int?
    public var minDurationSeconds: Double?
    /// Frame-based minimum duration (e.g. DCP's 15 frames). When set it takes
    /// precedence over `minDurationSeconds` and is resolved to seconds against
    /// the cue's actual frame rate, so "15 frames" stays 15 frames at 24/25/30.
    public var minDurationFrames: Int?
    public var maxDurationSeconds: Double?
    public var minGapFrames: Int?
    public var maxCPS: Double?
    public var disallowOverlap: Bool = false
    public var requireZeroHourStart: Bool = false
    public var requireISO6937: Bool = false       // EBU STL character set
    public var maxTextFieldBytes: Int?            // EBU STL TTI field = 112
    public var cplIsError: Bool = false           // SCC / STL: over-length truncates

    public init(
        displayName: String,
        maxCharsPerLine: Int? = nil,
        maxLines: Int? = nil,
        minDurationSeconds: Double? = nil,
        minDurationFrames: Int? = nil,
        maxDurationSeconds: Double? = nil,
        minGapFrames: Int? = nil,
        maxCPS: Double? = nil,
        disallowOverlap: Bool = false,
        requireZeroHourStart: Bool = false,
        requireISO6937: Bool = false,
        maxTextFieldBytes: Int? = nil,
        cplIsError: Bool = false
    ) {
        self.displayName = displayName
        self.maxCharsPerLine = maxCharsPerLine
        self.maxLines = maxLines
        self.minDurationSeconds = minDurationSeconds
        self.minDurationFrames = minDurationFrames
        self.maxDurationSeconds = maxDurationSeconds
        self.minGapFrames = minGapFrames
        self.maxCPS = maxCPS
        self.disallowOverlap = disallowOverlap
        self.requireZeroHourStart = requireZeroHourStart
        self.requireISO6937 = requireISO6937
        self.maxTextFieldBytes = maxTextFieldBytes
        self.cplIsError = cplIsError
    }

    /// The effective minimum cue duration in seconds at `fr`, resolving a
    /// frame-based minimum (DCP) when present, else the seconds-based one.
    public func effectiveMinDuration(atFrameRate fr: FrameRate) -> Double? {
        if let frames = minDurationFrames { return Double(frames) / fr.value }
        return minDurationSeconds
    }

    /// A human label for the minimum duration ("15 frames" or "0.8s").
    public func minDurationLabel(atFrameRate fr: FrameRate) -> String? {
        if let frames = minDurationFrames { return "\(frames) frames" }
        if let secs = minDurationSeconds {
            return String(format: "%.2gs", secs)
        }
        return nil
    }
}

// MARK: - Validator

public enum ConformanceValidator {

    /// Validate `tracks` against `formatID`'s delivery spec. Returns the issues
    /// (errors first), grouped one-per-rule so the warning stays readable.
    /// Pass `expectedFrameRate` (e.g. the detected video frame rate) to surface
    /// a warning when the track's authored rate doesn't match it.
    ///
    /// `pictureSize`: the picture a DCP's subtitles are drawn on (the CPL's,
    /// or the project's), for the on-screen overlap check; Flat when nil.
    /// That check judges what this export will write, not what an imported
    /// file said (`onScreenOverlaps(inFile:pictureSize:font:)` does that).
    /// For this list and `validatePerCue`'s together, `exportFindings`.
    public static func validate(_ tracks: [Track], formatID: FormatID, options: ExportOptions? = nil, expectedFrameRate: FrameRate? = nil,
                                pictureSize: CGSize? = nil) -> [ConformanceIssue] {
        guard let spec = spec(for: formatID) else { return [] }
        // Exporters are single-track; validate the track that will be written.
        guard let track = tracks.first, !track.subtitles.isEmpty else { return [] }
        return summary(of: track, spec: spec, formatID: formatID, options: options,
                       expectedFrameRate: expectedFrameRate,
                       onScreen: onScreenReport(track: track, formatID: formatID, options: options,
                                                pictureSize: pictureSize))
    }

    /// Both lists of an export's check — the summary `validate` gives (one
    /// finding per rule, for the sheet shown before an export) and the rows
    /// `validatePerCue` gives (one per cue, for a list that selects them) —
    /// with the on-screen overlap check asked once for the two. For a caller
    /// that shows a count and then lists what it counted: the two lists are
    /// of the same run, and the track is read once.
    public struct ExportFindings {
        /// What `validate` returns.
        public let summary: [ConformanceIssue]
        /// What `validatePerCue` returns.
        public let perCue: [ConformanceIssue]
    }

    /// `validate` and `validatePerCue` together; the parameters are theirs.
    public static func exportFindings(_ tracks: [Track], formatID: FormatID, options: ExportOptions? = nil,
                                      expectedFrameRate: FrameRate? = nil,
                                      pictureSize: CGSize? = nil) -> ExportFindings {
        guard let spec = spec(for: formatID), let track = tracks.first, !track.subtitles.isEmpty else {
            return ExportFindings(summary: [], perCue: [])
        }
        let onScreen = onScreenReport(track: track, formatID: formatID, options: options, pictureSize: pictureSize)
        return ExportFindings(
            summary: summary(of: track, spec: spec, formatID: formatID, options: options,
                             expectedFrameRate: expectedFrameRate, onScreen: onScreen),
            perCue: perCue(of: track, spec: spec, formatID: formatID,
                           expectedFrameRate: expectedFrameRate, onScreen: onScreen))
    }

    /// `validate`'s list. `onScreen`: the on-screen judgement of this export
    /// (`onScreenReport`), asked by the caller — once, whatever is built
    /// from it.
    private static func summary(of track: Track, spec: FormatSpec, formatID: FormatID, options: ExportOptions?,
                                expectedFrameRate: FrameRate?,
                                onScreen: SubtitleOverlapCheck.Report?) -> [ConformanceIssue] {
        var issues = validate(subtitles: track.subtitles, spec: spec)
        // Frame-rate checks depend on the chosen export frame rate, so they
        // live here rather than in the spec. Insert any error first so it
        // shows up at the top of the list.
        if let frIssue = frameRateIssue(formatID: formatID, track: track, options: options) {
            issues.insert(frIssue, at: 0)
        }
        // The count of cues drawn over another, then the cues whose lines
        // this export writes at one height, one finding per cause: two
        // readings of one judgement.
        if let onScreen {
            if let overlap = SubtitleOverlapCheck.summaryIssue(onScreen, in: track) {
                issues.append(overlap)
            }
            issues += SubtitleOverlapCheck.unstackedIssues(onScreen, in: track)
        }
        // Track-vs-video mismatch is a whole-document warning that applies to
        // every format; surface it after the format allow-list error so the
        // blocker (if any) stays on top.
        if let mismatchIssue = frameRateMismatchIssue(track: track, expected: expectedFrameRate) {
            issues.append(mismatchIssue)
        }
        if formatID == .ttml_davinci {
            let simplified = cuesResolveSimplifies(track.subtitles)
            if !simplified.isEmpty {
                issues.append(ConformanceIssue(
                    severity: .warning, kind: .styleNotCarried, cueNumbers: simplified,
                    title: "Styling Resolve will not show",
                    detail: "\(simplified.count) cue\(simplified.count == 1 ? " carries" : "s carry") italics or a colour on part of the text only, or bold or underline. A TTML gives Resolve one style per subtitle, so \(simplified.count == 1 ? "this cue is" : "these cues are") written with all the text and without that styling.",
                    fix: "To keep the styling, export an SRT for Resolve instead: it reads italics, bold and colour word by word."))
            }
        }
        return issues
    }

    /// Subtitles drawn over each other on screen, for a DCP — the formats
    /// whose every line carries its own position. A warning: text over text
    /// can be deliberate (a forced translation over dialogue). GitHub issue
    /// cobaltfilms/AlphaSub#13.
    ///
    /// `validate` and `validatePerCue` check an export, so this is the export
    /// question: each line where the exporter of `formatID` will write it
    /// with `options` (`SubtitleOverlapCheck.checkExport`). For a file as it
    /// is, see `onScreenOverlaps(inFile:pictureSize:font:)`.
    ///
    /// The one place the validator asks: every finding of a call is read
    /// from this report. Asking again would be answered from memory, but
    /// not for nothing — the question's key reads every cue of the track.
    /// Nil for a format that places no line.
    private static func onScreenReport(track: Track, formatID: FormatID, options: ExportOptions?,
                                       pictureSize: CGSize?) -> SubtitleOverlapCheck.Report? {
        guard formatID == .dcp_smpte || formatID == .dcp_interop else { return nil }
        return SubtitleOverlapCheck.checkExport(of: track, formatID: formatID, options: options,
                                                pictureSize: pictureSize)
    }

    /// Subtitles drawn over each other in a DCP subtitle file **as it is** —
    /// a package being checked, an imported track nothing has edited: each
    /// line where the file itself puts it (`SubtitleOverlapCheck.checkFile`),
    /// one finding per cue. Not for a track about to be exported: the
    /// exporters write every position again, and `validate` /
    /// `validatePerCue` judge that. `pictureSize`: the CPL's picture, Flat
    /// when nil. `font`: the package's font, when the caller has it.
    ///
    /// Only cues still placed and worded as the file had them are judged
    /// (a copied, shifted or conformed track still is — see
    /// `DCPLineAnchor`). **An empty result therefore means "no overlap"
    /// only when nothing was left out**: when cues of a DCP track could not
    /// be judged, the list ends with one finding of kind
    /// `.notComparedWithFile` (`isInformation`) saying how many, its
    /// `cueNumbers` naming them — and when none could be judged, that
    /// finding is the whole list. A track that is not a DCP import has no
    /// file to be compared with: it gives `[]`, and
    /// `Track.isOfDCPOrigin` says so beforehand.
    public static func onScreenOverlaps(inFile track: Track, pictureSize: CGSize? = nil,
                                        font: SubtitleOverlapCheck.FontSource = .unknown) -> [ConformanceIssue] {
        let report = SubtitleOverlapCheck.checkFile(track, pictureSize: pictureSize, font: font)
        var issues = SubtitleOverlapCheck.perCueIssues(report, in: track)
        if let note = SubtitleOverlapCheck.notComparedIssue(report, in: track) { issues.append(note) }
        return issues
    }

    /// 1-based numbers of the cues whose styling the DaVinci Resolve TTML
    /// leaves out. Read from the exporter's own decision, so the two agree.
    private static func cuesResolveSimplifies(_ subtitles: [Subtitle]) -> [Int] {
        subtitles.enumerated().compactMap {
            DaVinciTTMLExporter.CueStyle($1).leavesStylingOut ? $0 + 1 : nil
        }
    }

    /// Frame-rate allow-list check for formats whose timecodes are
    /// frame-based (EBU STL, DCP SMPTE 428-7) or whose delivery spec fixes
    /// the rate (DLP Cinema InterOp = 24 fps only). Returns an error
    /// `ConformanceIssue` when the export frame rate isn't allowed for the
    /// chosen format/profile, `nil` otherwise.
    private static func frameRateIssue(formatID: FormatID, track: Track, options: ExportOptions?) -> ConformanceIssue? {
        let fr = options?.sourceFrameRate
            ?? track.subtitles.first?.startTime.frameRate
            ?? .fps25

        switch formatID {
        case .stl:
            // EBU Tech 3264 DFC prefixes cover 23.976 (STL23.01), 24
            // (STL24.01), 25 (STL25.01), and 30 (STL30.01 — which the
            // importer maps to 29.97 NDF). ARTE deliveries are restricted
            // to 25 fps.
            let isArte = options?.extra["stl_for_arte"] == "1"
            let allowed: [FrameRate] = isArte
                ? [.fps25]
                : [.fps23_976, .fps24, .fps25, .fps29_97_ndf, .fps29_97_df, .fps30]
            guard !allowed.contains(fr) else { return nil }
            let allowedLabel = allowed.map(\.rawValue).joined(separator: " or ")
            let scope = isArte
                ? "ARTE deliveries must be 25 fps."
                : "EBU STL supports 23.976, 24, 25, 29.97, or 30 fps."
            return ConformanceIssue(
                severity: .error,
                kind: .unsupportedFrameRate,
                cueNumbers: [],
                title: "Unsupported frame rate (\(fr.rawValue) fps)",
                detail: "\(scope) The export frame rate is set to \(fr.rawValue) fps, which EBU STL cannot represent.",
                fix: "Set the export Frame Rate to \(allowedLabel) fps"
                    + (isArte ? ", or turn off \u{201C}Export for ARTE\u{201D} to allow 23.976, 24, 29.97, or 30 fps." : ".")
            )

        case .dcp_smpte:
            // SMPTE ST 428-7 EditRate is an integer numerator/denominator
            // pair; the DCPSMPTEExporter emits `Int(frameRate.value
            // rounded()) 1`. All standard cinema rates are allowed, plus
            // fractional NTSC rates (which the exporter rounds to the
            // nearest integer — a known approximation that real DCPs do
            // not use, but flagging it as an error would block users who
            // round-trip through 23.976 projects).
            let allowed: [FrameRate] = [
                .fps23_976, .fps24, .fps25, .fps29_97_ndf, .fps29_97_df,
                .fps30, .fps47_952, .fps48, .fps50, .fps59_94_ndf, .fps59_94_df, .fps60
            ]
            guard !allowed.contains(fr) else { return nil }
            return ConformanceIssue(
                severity: .error,
                kind: .unsupportedFrameRate,
                cueNumbers: [],
                title: "Unsupported frame rate (\(fr.rawValue) fps)",
                detail: "DCP SMPTE ST 428-7 supports 24, 25, 30, 48, 50, 60 fps (and NTSC fractional rates 23.976, 29.97, 47.952, 59.94). The export frame rate is set to \(fr.rawValue) fps.",
                fix: "Set the export Frame Rate to a standard cinema rate (24, 25, 30, 48, 50, or 60 fps)."
            )

        case .dcp_interop:
            // DLP Cinema InterOp (CineCanvas) is a 24 fps-only delivery
            // format. Although the tick-based timecodes themselves are
            // rate-agnostic (1 tick = 1/250 s), real InterOp deliveries
            // are 24 fps and exhibitors reject anything else. Flag non-24
            // rates so users know to retime or use the SMPTE 428-7 format.
            let allowed: [FrameRate] = [.fps24]
            guard !allowed.contains(fr) else { return nil }
            return ConformanceIssue(
                severity: .error,
                kind: .unsupportedFrameRate,
                cueNumbers: [],
                title: "Unsupported frame rate (\(fr.rawValue) fps)",
                detail: "DLP Cinema InterOp (CineCanvas) is 24 fps only. The export frame rate is set to \(fr.rawValue) fps.",
                fix: "Set the export Frame Rate to 24 fps, or use the DCP SMPTE ST 428-7 format for 25/30/48/50/60 fps deliveries."
            )

        default:
            return nil
        }
    }

    /// Whole-document warning fired when the track's authored frame rate
    /// doesn't match a reference rate (typically the detected video frame
    /// rate). The check compares the track's own rate (the first cue's
    /// `startTime.frameRate`), NOT the export override — the question is "is
    /// the track authored at the video's rate?", not "is the export setting
    /// right?". Returns `nil` when there's no reference (no video loaded) or
    /// the rates already match. Applies to every format.
    private static func frameRateMismatchIssue(track: Track, expected: FrameRate?) -> ConformanceIssue? {
        guard let expected = expected else { return nil }
        let trackFR = track.subtitles.first?.startTime.frameRate ?? expected
        guard trackFR != expected else { return nil }
        return ConformanceIssue(
            severity: .warning,
            kind: .frameRateMismatch,
            cueNumbers: [],
            title: String(localized: "Frame rate mismatch (\(trackFR.rawValue) fps vs video at \(expected.rawValue) fps)"),
            detail: String(localized: "This track is authored at \(trackFR.rawValue) fps, but the loaded video is \(expected.rawValue) fps. Timecodes may not align frame-accurately with the video."),
            fix: String(localized: "Change the track frame rate to \(expected.rawValue) fps to match the video, or confirm this is intentional.")
        )
    }

    /// Validate the current track against `formatID`, returning one
    /// `ConformanceIssue` per offending cue (not one per rule). Each issue's
    /// `cueNumbers` holds exactly one entry — the 1-based line number of the
    /// cue that tripped the rule — so the Issues panel can jump straight to
    /// it and offer a per-cue Fix. Use this for the interactive
    /// Format ▸ Conformity Check menu; use `validate(_:formatID:options:)`
    /// for the pre-export summary sheet. Pass `expectedFrameRate` (e.g. the
    /// detected video frame rate) to surface a whole-document warning when
    /// the track's rate doesn't match it.
    /// `pictureSize`: as for `validate`.
    public static func validatePerCue(_ tracks: [Track], formatID: FormatID, options: ExportOptions? = nil, expectedFrameRate: FrameRate? = nil,
                                      pictureSize: CGSize? = nil) -> [ConformanceIssue] {
        guard let spec = spec(for: formatID) else { return [] }
        guard let track = tracks.first, !track.subtitles.isEmpty else { return [] }
        return perCue(of: track, spec: spec, formatID: formatID, expectedFrameRate: expectedFrameRate,
                      onScreen: onScreenReport(track: track, formatID: formatID, options: options,
                                               pictureSize: pictureSize))
    }

    /// `validatePerCue`'s list; `onScreen` as for `summary(of:…)`.
    private static func perCue(of track: Track, spec: FormatSpec, formatID: FormatID,
                               expectedFrameRate: FrameRate?,
                               onScreen: SubtitleOverlapCheck.Report?) -> [ConformanceIssue] {
        var issues = validatePerCue(subtitles: track.subtitles, spec: spec)
        if formatID == .ttml_davinci {
            let simplified = cuesResolveSimplifies(track.subtitles)
            if !simplified.isEmpty {
                issues += simplified.map {
                    ConformanceIssue(
                        severity: .warning, kind: .styleNotCarried, cueNumbers: [$0],
                        title: "Styling Resolve will not show",
                        detail: "Italics or a colour on part of this cue, or bold or underline, will not reach Resolve: a TTML gives it one style per subtitle. The text is written whole.",
                        fix: "To keep the styling, export an SRT for Resolve instead.")
                }
                issues.sort(by: perCueOrder)
            }
        }
        let overlaps = onScreen.map { SubtitleOverlapCheck.perCueIssues($0, in: track) } ?? []
        if !overlaps.isEmpty {
            issues += overlaps
            issues.sort(by: perCueOrder)
        }
        // Whole-document frame-rate mismatch warning, shown alongside the
        // per-cue rows so the panel surfaces it without a separate section.
        if let mismatchIssue = frameRateMismatchIssue(track: track, expected: expectedFrameRate) {
            issues.insert(mismatchIssue, at: 0)
        }
        return issues
    }

    /// Export formats that have a delivery spec and so can be run through the
    /// Conformity Check menu. Ordered by the registry's exporter order, then
    /// filtered to those with a spec, so the menu mirrors the Export menu.
    public static func formatsWithSpec() -> [(formatID: FormatID, displayName: String)] {
        FormatRegistry.shared.allExporters
            .compactMap { exporter in
                guard let s = spec(for: exporter.formatID) else { return nil }
                return (exporter.formatID, s.displayName)
            }
    }

    /// Apply automatic corrections for the auto-fixable `ConformanceKind`s
    /// to a copy of `tracks`. Returns the corrected tracks and the number of
    /// cues that changed. Non-auto-fixable kinds are left untouched; the UI
    /// surfaces them so the user can resolve them manually.
    ///
    /// - `lineTooLong` / `tooManyLines`: re-wrap the cue with `LineWrapper`
    ///   using the format's CPL/max-lines.
    /// - `cueTooShort`: extend the out-time to the minimum duration.
    /// - `cueTooLong`: left alone unless `shortenLongCues` is set. Where a
    ///   cue that runs long should end depends on the picture and on whether
    ///   the line is still being spoken — a call for someone looking at it,
    ///   one cue at a time, not for a pass over the whole track.
    public static func applyFixes(_ tracks: [Track], formatID: FormatID, options: ExportOptions? = nil,
                                  shortenLongCues: Bool = false) -> (tracks: [Track], changeCount: Int) {
        guard let spec = spec(for: formatID),
              let track = tracks.first, !track.subtitles.isEmpty
        else { return (tracks, 0) }
        var changeCount = 0
        let maxCPL = spec.maxCharsPerLine ?? Int.max
        let maxLines = spec.maxLines ?? Int.max
        let maxDur = spec.maxDurationSeconds
        let gapFrames = Int64(max(0, spec.minGapFrames ?? 0))
        // Break rules follow the track's language, and a lone positioned line
        // that becomes two takes the spacing the rest of the track uses.
        let functionWords = SubtitleLinter.functionWords(
            for: track.language.rawValue.isEmpty ? nil : track.language.rawValue)
        let lineSpacing = LayoutConsensus.lineSpacing(of: track.subtitles)
        let subs = track.subtitles

        let newSubs: [Subtitle] = subs.enumerated().map { index, sub in
            // Only text and out-time change. Everything else — styling, flags,
            // position, provenance — is carried by copying the cue.
            var fixed = sub

            // EBU STL: normalize typography (em-dash → horizontal bar,
            // ellipsis → three dots, etc.) so the text is representable in
            // ISO 6937. This is the same normalization the exporter applies,
            // so "Fix on Copy" brings the project text in line with what
            // the export will actually write.
            if spec.requireISO6937 {
                let normalized = EBUSTL.normalizeForISO6937(fixed.plainText)
                if normalized != fixed.plainText {
                    fixed.textBlocks = InlineStyling.applyRewrittenText(normalized, to: fixed.textBlocks)
                }
            }

            // Re-wrap to the format's limits. A bilingual cue is two lines, one
            // per language, by rule: joining and re-breaking it would mix them.
            let isBilingual = Set(fixed.textBlocks.map(\.language)).count > 1
            if !isBilingual,
               (spec.maxCharsPerLine != nil && fixed.maxCPL > maxCPL)
                || (spec.maxLines != nil && displayLineCount(fixed) > maxLines) {
                let plain = fixed.plainText
                let rewrapped = DialogueLayout.rewrap(
                    plain,
                    cplLimit: maxCPL == Int.max ? plain.count : maxCPL,
                    maxLines: maxLines == Int.max ? 4 : maxLines,
                    functionCategories: functionWords)
                if rewrapped != plain {
                    fixed.textBlocks = InlineStyling.applyRewrittenText(
                        rewrapped, to: fixed.textBlocks, lineSpacing: lineSpacing)
                }
            }

            // Too short: extend the out-time, but never into the next cue —
            // the fix for one rule may not break another. Short of room, the
            // cue goes as far as it can and stays flagged.
            let frameRate = sub.startTime.frameRate
            if let minDur = spec.effectiveMinDuration(atFrameRate: frameRate),
               (fixed.endTime.seconds - sub.startTime.seconds) < minDur - 0.0005 {
                let minFrames = spec.minDurationFrames.map(Int64.init)
                    ?? Timecode.framesCovering(minDur, frameRate: frameRate)
                var target = Timecode(totalFrames: sub.startTime.totalFrames + minFrames,
                                      frameRate: frameRate)
                if index + 1 < subs.count, subs[index + 1].startTime.frameRate == frameRate {
                    let cap = subs[index + 1].startTime.totalFrames - gapFrames
                    if target.totalFrames > cap {
                        target = Timecode(totalFrames: max(sub.endTime.totalFrames, cap), frameRate: frameRate)
                    }
                }
                if target.totalFrames > fixed.endTime.totalFrames { fixed.endTime = target }
            }
            if shortenLongCues, let maxDur,
               (fixed.endTime.seconds - sub.startTime.seconds) > maxDur + 0.0005 {
                fixed.endTime = Timecode(
                    totalFrames: sub.startTime.totalFrames
                        + Timecode.framesWithin(maxDur, frameRate: frameRate),
                    frameRate: frameRate)
            }

            if fixed != sub { changeCount += 1 }
            return fixed
        }

        guard changeCount > 0 else { return (tracks, 0) }
        var newTrack = track
        newTrack.subtitles = newSubs
        return ([newTrack], changeCount)
    }

    // MARK: Internal

    /// Number of non-empty display lines. Counts embedded "\n" inside a block as
    /// well as separate blocks, so a cue edited in the Subtitle Editor is
    /// measured the same as an imported one regardless of block structure.
    static func displayLineCount(_ sub: Subtitle) -> Int {
        sub.plainText
            .components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .count
    }

    /// One-issue-per-rule summary, used by the pre-export warning sheet.
    static func validate(subtitles: [Subtitle], spec: FormatSpec) -> [ConformanceIssue] {
        let subs = subtitles
        var issues: [ConformanceIssue] = []
        func collect(_ predicate: (Subtitle, Int) -> Bool) -> [Int] {
            subs.enumerated().compactMap { predicate($1, $0) ? $0 + 1 : nil }
        }

        // Characters per line
        if let maxCPL = spec.maxCharsPerLine {
            let bad = collect { sub, _ in sub.maxCPL > maxCPL }
            if !bad.isEmpty {
                issues.append(ConformanceIssue(
                    severity: spec.cplIsError ? .error : .warning,
                    kind: .lineTooLong, cueNumbers: bad,
                    title: "Line too long (max \(maxCPL) characters)",
                    detail: "\(bad.count) cue\(bad.count == 1 ? "" : "s") exceed \(spec.displayName)'s \(maxCPL)-character line limit." +
                        (spec.cplIsError ? " Over-length text is truncated on export." : ""),
                    fix: "Break the line earlier or shorten the wording so each line is ≤ \(maxCPL) characters."))
            }
        }

        // Line count
        if let maxLines = spec.maxLines {
            let bad = collect { sub, _ in displayLineCount(sub) > maxLines }
            if !bad.isEmpty {
                issues.append(ConformanceIssue(
                    severity: .warning, kind: .tooManyLines, cueNumbers: bad,
                    title: "Too many lines (max \(maxLines))",
                    detail: "\(bad.count) cue\(bad.count == 1 ? "" : "s") have more than \(maxLines) lines — \(spec.displayName) allows at most \(maxLines).",
                    fix: "Merge lines or split the cue in two so no cue exceeds \(maxLines) lines."))
            }
        }

        // Minimum duration
        if spec.minDurationSeconds != nil || spec.minDurationFrames != nil {
            let specFR = subtitles.first?.startTime.frameRate ?? .fps24
            if let minDur = spec.effectiveMinDuration(atFrameRate: specFR) {
                let label = spec.minDurationLabel(atFrameRate: specFR) ?? "\(format(minDur))s"
                let bad = collect { sub, _ in (sub.endTime.seconds - sub.startTime.seconds) < minDur - 0.0005 }
                if !bad.isEmpty {
                    issues.append(ConformanceIssue(
                        severity: .warning, kind: .cueTooShort, cueNumbers: bad,
                        title: "Cue too short (min \(label))",
                        detail: "\(bad.count) cue\(bad.count == 1 ? "" : "s") are on screen for less than \(label), below \(spec.displayName)'s minimum.",
                        fix: "Extend the out-time so each cue lasts at least \(label)."))
                }
            }
        }

        // Maximum duration
        if let maxDur = spec.maxDurationSeconds {
            let bad = collect { sub, _ in (sub.endTime.seconds - sub.startTime.seconds) > maxDur + 0.0005 }
            if !bad.isEmpty {
                issues.append(ConformanceIssue(
                    severity: .warning, kind: .cueTooLong, cueNumbers: bad,
                    title: "Cue too long (max \(format(maxDur))s)",
                    detail: "\(bad.count) cue\(bad.count == 1 ? "" : "s") stay on screen longer than \(format(maxDur))s, above \(spec.displayName)'s maximum.",
                    fix: "Shorten the out-time or split the cue so none exceeds \(format(maxDur)) seconds."))
            }
        }

        // Reading speed (CPS)
        if let maxCPS = spec.maxCPS {
            let bad = collect { sub, _ in sub.cps > maxCPS + 0.05 }
            if !bad.isEmpty {
                issues.append(ConformanceIssue(
                    severity: .warning, kind: .readingSpeedTooHigh, cueNumbers: bad,
                    title: "Reading speed too high (max \(format(maxCPS)) cps)",
                    detail: "\(bad.count) cue\(bad.count == 1 ? "" : "s") exceed \(spec.displayName)'s \(format(maxCPS)) characters-per-second reading speed.",
                    fix: "Lengthen the cue's duration or reduce the text to lower the reading speed."))
            }
        }

        // Minimum gap between consecutive cues
        if let minGap = spec.minGapFrames {
            var bad: [Int] = []
            for i in 0..<(subs.count - 1) {
                let gap = subs[i + 1].startTime.totalFrames - subs[i].endTime.totalFrames
                // A stitched pair (gap 0) counts too: the same frame ends one
                // cue and starts the next, which is exactly what easyDCP means
                // by "a gap of at least two frames inbetween each other". A
                // negative gap is a real overlap and is reported separately.
                if gap >= 0 && gap < Int64(minGap) { bad.append(i + 2) } // the later cue
            }
            if !bad.isEmpty {
                issues.append(ConformanceIssue(
                    severity: .warning, kind: .gapTooSmall, cueNumbers: bad,
                    title: "Gap too small (min \(minGap) frames)",
                    detail: "\(bad.count) cue\(bad.count == 1 ? "" : "s") begin fewer than \(minGap) frames after the previous cue ends — \(spec.displayName) requires a minimum gap.",
                    fix: "Leave at least \(minGap) frames between them — run Fix Gaps & Timing to pull them apart."))
            }
        }

        // Overlapping cues
        if spec.disallowOverlap {
            var bad: [Int] = []
            for i in 0..<(subs.count - 1) where subs[i + 1].startTime < subs[i].endTime {
                bad.append(i + 2)
            }
            if !bad.isEmpty {
                issues.append(ConformanceIssue(
                    severity: .error, kind: .overlap, cueNumbers: bad,
                    title: "Overlapping cues",
                    detail: "\(bad.count) cue\(bad.count == 1 ? "" : "s") start before the previous cue ends. \(spec.displayName) requires cues in sequential, non-overlapping order.",
                    fix: "Adjust in/out times so each cue starts at or after the previous cue's out-time."))
            }
        }

        // Zero-hour start (Amazon)
        if spec.requireZeroHourStart, let first = subs.map({ $0.startTime }).min() {
            if first.components.h >= 1 {
                issues.append(ConformanceIssue(
                    severity: .warning, kind: .zeroHourStart, cueNumbers: [],
                    title: "Timeline does not start at zero hour",
                    detail: "The earliest cue is at \(first.smpteString). \(spec.displayName) requires timed-text to start at zero-hour timecode (00:00:00).",
                    fix: "Apply a −\(first.components.h):00:00:00 timecode offset (Timecode ▸ Offset) so the first frame of content is 00:00:00."))
            }
        }

        // EBU STL: character-set representability + TTI field overflow
        if spec.requireISO6937 {
            var unrep: Set<Character> = []
            var byteOverflow: [Int] = []
            for (idx, sub) in subs.enumerated() {
                let text = sub.textBlocks.map(\.plainText).joined(separator: "\n")
                EBUSTL.unrepresentable(in: text).forEach { unrep.insert($0) }
                if let maxBytes = spec.maxTextFieldBytes {
                    let encoded = sub.textBlocks.reduce(0) { $0 + EBUSTL.encodeLine($1.plainText).count }
                    let overhead = max(0, sub.textBlocks.count - 1) * 2 + sub.textBlocks.count * 4
                    if encoded + overhead > maxBytes { byteOverflow.append(idx + 1) }
                }
            }
            if !unrep.isEmpty {
                let list = unrep.sorted().map(String.init).joined(separator: " ")
                issues.append(ConformanceIssue(
                    severity: .warning, kind: .stlUnrepresentable, cueNumbers: [],
                    title: "Characters not in the EBU STL character set",
                    detail: "These characters can't be represented in ISO 6937 and will be exported as “?”: \(list)",
                    fix: "Replace them with supported equivalents (e.g. curly quotes → straight quotes, “…” → \"...\")."))
            }
            if !byteOverflow.isEmpty {
                issues.append(ConformanceIssue(
                    severity: .error, kind: .stlTextFieldOverflow, cueNumbers: byteOverflow,
                    title: "Text exceeds the EBU STL cue capacity",
                    detail: "\(byteOverflow.count) cue\(byteOverflow.count == 1 ? "" : "s") have more text than a 112-byte TTI block holds; the overflow is truncated on export.",
                    fix: "Shorten the text or split the cue so it fits within roughly two 40-character lines."))
            }
        }

        // Empty cues (every format)
        let empties = collect { sub, _ in sub.textBlocks.allSatisfy { $0.plainText.trimmingCharacters(in: .whitespaces).isEmpty } }
        if !empties.isEmpty {
            issues.append(ConformanceIssue(
                severity: .warning, kind: .emptyCues, cueNumbers: empties,
                title: "Empty cues",
                detail: "\(empties.count) cue\(empties.count == 1 ? "" : "s") contain no text.",
                fix: "Add text or delete the empty cues before export."))
        }

        return issues.sorted { $0.severity > $1.severity }
    }

    /// One-issue-per-cue variant: emits a separate `ConformanceIssue` for every
    /// offending cue, with `cueNumbers` holding exactly that cue's 1-based
    /// number. Issues are sorted by cue number, then by severity.
    static func validatePerCue(subtitles: [Subtitle], spec: FormatSpec) -> [ConformanceIssue] {
        let subs = subtitles
        var issues: [ConformanceIssue] = []

        for (idx, sub) in subs.enumerated() {
            let cueNo = idx + 1

            if let maxCPL = spec.maxCharsPerLine, sub.maxCPL > maxCPL {
                issues.append(ConformanceIssue(
                    severity: spec.cplIsError ? .error : .warning,
                    kind: .lineTooLong, cueNumbers: [cueNo],
                    title: String(localized: "Line too long (max \(maxCPL) characters)"),
                    detail: spec.cplIsError
                        ? String(localized: "This cue has a line of \(sub.maxCPL) characters; \(spec.displayName) allows at most \(maxCPL). Over-length text is truncated on export.")
                        : String(localized: "This cue has a line of \(sub.maxCPL) characters; \(spec.displayName) allows at most \(maxCPL)."),
                    fix: String(localized: "Break the line earlier or shorten the wording so each line is ≤ \(maxCPL) characters.")))
            }

            if let maxLines = spec.maxLines,
               sub.textBlocks.filter({ !$0.plainText.isEmpty }).count > maxLines {
                let lineCount = sub.textBlocks.filter({ !$0.plainText.isEmpty }).count
                issues.append(ConformanceIssue(
                    severity: .warning, kind: .tooManyLines, cueNumbers: [cueNo],
                    title: String(localized: "Too many lines (max \(maxLines))"),
                    detail: String(localized: "This cue has \(lineCount) lines; \(spec.displayName) allows at most \(maxLines)."),
                    fix: String(localized: "Merge lines or split the cue in two so it has ≤ \(maxLines) lines.")))
            }

            if let minDur = spec.effectiveMinDuration(atFrameRate: sub.startTime.frameRate),
               (sub.endTime.seconds - sub.startTime.seconds) < minDur - 0.0005 {
                let label = spec.minDurationLabel(atFrameRate: sub.startTime.frameRate) ?? "\(format(minDur))s"
                issues.append(ConformanceIssue(
                    severity: .warning, kind: .cueTooShort, cueNumbers: [cueNo],
                    title: String(localized: "Cue too short (min \(label))"),
                    detail: String(localized: "This cue lasts \(format(sub.endTime.seconds - sub.startTime.seconds))s; \(spec.displayName) requires at least \(label)."),
                    fix: String(localized: "Extend the out-time so the cue lasts at least \(label).")))
            }

            if let maxDur = spec.maxDurationSeconds,
               (sub.endTime.seconds - sub.startTime.seconds) > maxDur + 0.0005 {
                issues.append(ConformanceIssue(
                    severity: .warning, kind: .cueTooLong, cueNumbers: [cueNo],
                    title: String(localized: "Cue too long (max \(format(maxDur))s)"),
                    detail: String(localized: "This cue lasts \(format(sub.endTime.seconds - sub.startTime.seconds))s; \(spec.displayName) allows at most \(format(maxDur))s."),
                    fix: String(localized: "Shorten the out-time or split the cue so it lasts ≤ \(format(maxDur)) seconds.")))
            }

            if let maxCPS = spec.maxCPS, sub.cps > maxCPS + 0.05 {
                issues.append(ConformanceIssue(
                    severity: .warning, kind: .readingSpeedTooHigh, cueNumbers: [cueNo],
                    title: String(localized: "Reading speed too high (max \(format(maxCPS)) cps)"),
                    detail: String(localized: "This cue runs at \(format(sub.cps)) cps; \(spec.displayName) caps reading speed at \(format(maxCPS)) cps."),
                    fix: String(localized: "Lengthen the cue's duration or reduce the text to lower the reading speed.")))
            }

            if let minGap = spec.minGapFrames, idx < subs.count - 1 {
                let gap = subs[idx + 1].startTime.totalFrames - sub.endTime.totalFrames
                if gap >= 0 && gap < Int64(minGap) {
                    issues.append(ConformanceIssue(
                        severity: .warning, kind: .gapTooSmall, cueNumbers: [cueNo + 1],
                        title: String(localized: "Gap too small (min \(minGap) frames)"),
                        detail: String(localized: "This cue begins only \(gap) frames after the previous cue ends; \(spec.displayName) requires at least \(minGap) frames of gap."),
                        fix: String(localized: "Leave at least \(minGap) frames between them — run Fix Gaps & Timing to pull them apart.")))
                }
            }

            if spec.disallowOverlap, idx < subs.count - 1,
               subs[idx + 1].startTime < sub.endTime {
                issues.append(ConformanceIssue(
                    severity: .error, kind: .overlap, cueNumbers: [cueNo + 1],
                    title: String(localized: "Overlapping cues"),
                    detail: String(localized: "This cue starts before the previous cue ends. \(spec.displayName) requires cues in sequential, non-overlapping order."),
                    fix: String(localized: "Adjust in/out times so this cue starts at or after the previous cue's out-time.")))
            }

            if spec.requireISO6937 {
                let text = sub.textBlocks.map(\.plainText).joined(separator: "\n")
                let unrep = EBUSTL.unrepresentable(in: text)
                if !unrep.isEmpty {
                    let list = unrep.sorted().map(String.init).joined(separator: " ")
                    issues.append(ConformanceIssue(
                        severity: .warning, kind: .stlUnrepresentable, cueNumbers: [cueNo],
                        title: String(localized: "Characters not in the EBU STL character set"),
                        detail: String(localized: "These characters can't be represented in ISO 6937 and will be exported as “?”: \(list)"),
                        fix: String(localized: "Replace them with supported equivalents (e.g. curly quotes → straight quotes, “…” → \"...\").")))
                }
                if let maxBytes = spec.maxTextFieldBytes {
                    let encoded = sub.textBlocks.reduce(0) { $0 + EBUSTL.encodeLine($1.plainText).count }
                    let overhead = max(0, sub.textBlocks.count - 1) * 2 + sub.textBlocks.count * 4
                    if encoded + overhead > maxBytes {
                        issues.append(ConformanceIssue(
                            severity: .error, kind: .stlTextFieldOverflow, cueNumbers: [cueNo],
                            title: String(localized: "Text exceeds the EBU STL cue capacity"),
                            detail: String(localized: "This cue's text is \(encoded + overhead) bytes encoded; a TTI block holds \(maxBytes) bytes. The overflow is truncated on export."),
                            fix: String(localized: "Shorten the text or split the cue so it fits within roughly two 40-character lines.")))
                    }
                }
            }

            if sub.textBlocks.allSatisfy({ $0.plainText.trimmingCharacters(in: .whitespaces).isEmpty }) {
                issues.append(ConformanceIssue(
                    severity: .warning, kind: .emptyCues, cueNumbers: [cueNo],
                    title: String(localized: "Empty cue"),
                    detail: String(localized: "This cue contains no text."),
                    fix: String(localized: "Add text or delete the empty cue before export.")))
            }
        }

        // Zero-hour start is a whole-document condition, not per-cue.
        if spec.requireZeroHourStart, let first = subs.map({ $0.startTime }).min(),
           first.components.h >= 1 {
            issues.append(ConformanceIssue(
                severity: .warning, kind: .zeroHourStart, cueNumbers: [],
                title: String(localized: "Timeline does not start at zero hour"),
                detail: String(localized: "The earliest cue is at \(first.smpteString). \(spec.displayName) requires timed-text to start at zero-hour timecode (00:00:00)."),
                fix: String(localized: "Apply a −\(first.components.h):00:00:00 timecode offset (Timecode ▸ Offset) so the first frame of content is 00:00:00.")))
        }

        return issues.sorted(by: perCueOrder)
    }

    /// By cue number, then the more severe first.
    private static func perCueOrder(_ a: ConformanceIssue, _ b: ConformanceIssue) -> Bool {
        if a.cueNumbers.first ?? 0 != b.cueNumbers.first ?? 0 {
            return (a.cueNumbers.first ?? 0) < (b.cueNumbers.first ?? 0)
        }
        return a.severity > b.severity
    }

    private static func format(_ d: Double) -> String {
        d == d.rounded() ? String(Int(d)) : String(format: "%.2f", d)
    }

    // MARK: Per-format specs

    public static func spec(for formatID: FormatID) -> FormatSpec? {
        switch formatID {
        case .stl:
            return FormatSpec(displayName: "EBU STL", maxCharsPerLine: 40, maxLines: 2,
                              requireISO6937: true, maxTextFieldBytes: 112, cplIsError: false)
        case .mcc:
            return FormatSpec(displayName: "MCC (CEA-608/708)", maxCharsPerLine: 32, maxLines: 4,
                              cplIsError: true)
        case .scc:
            return FormatSpec(displayName: "SCC (CEA-608)", maxCharsPerLine: 32, maxLines: 4,
                              cplIsError: true)
        case .ttml_netflix:
            return FormatSpec(displayName: "Netflix", maxCharsPerLine: 42, maxLines: 2,
                              minDurationSeconds: 5.0 / 6.0, maxDurationSeconds: 7.0,
                              minGapFrames: 2, maxCPS: 20, disallowOverlap: true)
        case .ttml_itunes:
            return FormatSpec(displayName: "iTunes / Apple", maxCharsPerLine: 42, maxLines: 2,
                              maxDurationSeconds: 8.0, disallowOverlap: true)
        case .ttml_amazon:
            return FormatSpec(displayName: "Amazon Prime Video", maxCharsPerLine: 42, maxLines: 2,
                              disallowOverlap: true, requireZeroHourStart: true)
        case .ttml_davinci, .ttml:
            return FormatSpec(displayName: "TTML", maxCharsPerLine: 42, maxLines: 3)
        case .webvtt:
            return FormatSpec(displayName: "WebVTT", maxCharsPerLine: 42, maxLines: 2)
        case .dcp_smpte:
            // Cinema DCP readability/delivery norms (ISDCF / common facility
            // specs): aim for ≤ 52 characters per line, each cue must stay on
            // screen at least 15 frames, and consecutive cues either butt
            // together or leave at least 2 frames between them. Frame-based so
            // both hold at 24/25/30 fps. The frame-rate check in
            // `frameRateIssue(...)` still runs alongside these.
            //
            // The 2-frame gap was declared in `DurationPreset.bundled`
            // (SubtitleStyle.swift), whose comment says it mirrors this spec —
            // but it was missing HERE, so nothing ever checked it and easyDCP
            // reported it on a package we had passed: "Timed Text Spots shall
            // have a minimum duration of 15 frames and a gap of at least two
            // frames inbetween each other."
            return FormatSpec(displayName: "DCP SMPTE ST 428-7 (DCDM)",
                              maxCharsPerLine: 52,
                              minDurationFrames: 15,
                              minGapFrames: 2)
        case .dcp_interop:
            // Same cinema delivery norms as SMPTE (InterOp is also a DCP
            // subtitle track); plus the InterOp 24-fps-only frame-rate check.
            return FormatSpec(displayName: "DLP Cinema InterOp (CineCanvas)",
                              maxCharsPerLine: 52,
                              minDurationFrames: 15,
                              minGapFrames: 2)
        default:
            return nil   // SRT/ASS/TXT/AVID/Premiere/DCP: no strict line spec checked here
        }
    }
}
