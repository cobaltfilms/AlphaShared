import SwiftUI
import AppKit
import AlphaSubCore       // FrameRate
import AlphaSubLanguage   // SubtitleDeliveryContext, SubtitleContentClass

public struct SubtitleAppearance: Equatable, Codable {
    public var fontName: String = "Helvetica Neue"
    public var fontSize: Double = 22
    public var isBold: Bool = false
    private var textColorData: Data = Self.nsColorData(from: .white)
    private var backgroundColorData: Data = Self.nsColorData(from: .black)
    private var borderColorData: Data = Self.nsColorData(from: .black)
    public var backgroundOpacity: Double = 0.7
    public var showBackground: Bool = true
    public var showBorder: Bool = true
    /// Outline width in pixels of the reference frame. Fractional values are
    /// allowed because DCP XML EffectSize is fractional (1.5 is the norm) and
    /// the appearance panel lets the user match it (issue #64).
    public var borderWidth: Double = 1
    public var borderBlur: Bool = false
    /// When true the outline is drawn only outside the glyph fill; the fill
    /// itself keeps its original size. This mirrors DaVinci Resolve's
    /// "outside only" outline option.
    public var borderOutsideOnly: Bool = true

    public var textColor: Color {
        get { Self.color(from: textColorData) }
        set { textColorData = Self.nsColorData(from: newValue) }
    }
    public var backgroundColor: Color {
        get { Self.color(from: backgroundColorData) }
        set { backgroundColorData = Self.nsColorData(from: newValue) }
    }
    public var borderColor: Color {
        get { Self.color(from: borderColorData) }
        set { borderColorData = Self.nsColorData(from: newValue) }
    }

    private static func nsColorData(from color: Color) -> Data {
        guard let nsColor = NSColor(color).usingColorSpace(.sRGB) else { return Data() }
        return (try? NSKeyedArchiver.archivedData(withRootObject: nsColor, requiringSecureCoding: true)) ?? Data()
    }

    private static func color(from data: Data) -> Color {
        guard !data.isEmpty,
              let nsColor = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data)
        else { return .white }
        return Color(nsColor)
    }

    /// Older builds stored borderWidth as whole pixels (Int) or, pre-0.8, as
    /// a Double in points (0.5–6.0). Both decode as Double; just clamp to the
    /// 0…8 the UI allows. Fractions are kept — DCP EffectSize is fractional.
    static func migrateBorderWidth(_ old: Double?) -> Double {
        guard let old else { return 1 }
        if old <= 0 { return 0 }
        return min(8, old)
    }

    enum CodingKeys: String, CodingKey {
        case fontName, fontSize, isBold, textColorData, backgroundColorData, borderColorData
        case backgroundOpacity, showBackground, showBorder, borderWidth, borderBlur, borderOutsideOnly
    }

    public init(fontName: String = "Helvetica Neue", fontSize: Double = 22, isBold: Bool = false, textColor: Color = .white,
         backgroundColor: Color = .black, backgroundOpacity: Double = 0.7,
         showBackground: Bool = true, showBorder: Bool = true, borderWidth: Double = 1, borderBlur: Bool = false,
         borderOutsideOnly: Bool = true, borderColor: Color = .black) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.isBold = isBold
        self.textColorData = Self.nsColorData(from: textColor)
        self.backgroundColorData = Self.nsColorData(from: backgroundColor)
        self.borderColorData = Self.nsColorData(from: borderColor)
        self.backgroundOpacity = backgroundOpacity
        self.showBackground = showBackground
        self.showBorder = showBorder
        self.borderWidth = borderWidth
        self.borderBlur = borderBlur
        self.borderOutsideOnly = borderOutsideOnly
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fontName = try c.decodeIfPresent(String.self, forKey: .fontName) ?? "Helvetica Neue"
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? 22
        isBold = try c.decodeIfPresent(Bool.self, forKey: .isBold) ?? false
        textColorData = try c.decodeIfPresent(Data.self, forKey: .textColorData) ?? Self.nsColorData(from: .white)
        backgroundColorData = try c.decodeIfPresent(Data.self, forKey: .backgroundColorData) ?? Self.nsColorData(from: .black)
        borderColorData = try c.decodeIfPresent(Data.self, forKey: .borderColorData) ?? Self.nsColorData(from: .black)
        backgroundOpacity = try c.decodeIfPresent(Double.self, forKey: .backgroundOpacity) ?? 0.7
        showBackground = try c.decodeIfPresent(Bool.self, forKey: .showBackground) ?? true
        showBorder = try c.decodeIfPresent(Bool.self, forKey: .showBorder) ?? true
        borderWidth = Self.migrateBorderWidth(try c.decodeIfPresent(Double.self, forKey: .borderWidth))
        borderBlur = try c.decodeIfPresent(Bool.self, forKey: .borderBlur) ?? false
        borderOutsideOnly = try c.decodeIfPresent(Bool.self, forKey: .borderOutsideOnly) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(fontName, forKey: .fontName)
        try c.encode(fontSize, forKey: .fontSize)
        try c.encode(isBold, forKey: .isBold)
        try c.encode(textColorData, forKey: .textColorData)
        try c.encode(backgroundColorData, forKey: .backgroundColorData)
        try c.encode(borderColorData, forKey: .borderColorData)
        try c.encode(backgroundOpacity, forKey: .backgroundOpacity)
        try c.encode(showBackground, forKey: .showBackground)
        try c.encode(showBorder, forKey: .showBorder)
        try c.encode(borderWidth, forKey: .borderWidth)
        try c.encode(borderBlur, forKey: .borderBlur)
        try c.encode(borderOutsideOnly, forKey: .borderOutsideOnly)
    }
}

public extension SubtitleAppearance {
    /// SMPTE 428-7 look mirroring DCPSMPTEFormat export defaults:
    /// #F2F2F2 text, size 42, 2 px black border, no background box.
    static let cinema = SubtitleAppearance(
        fontName: "Helvetica Neue",
        fontSize: 42,
        isBold: false,
        textColor: Color(.sRGB, red: 0xF2/255.0, green: 0xF2/255.0, blue: 0xF2/255.0, opacity: 1),
        backgroundColor: .black,
        backgroundOpacity: 0,
        showBackground: false,
        showBorder: true,
        borderWidth: 2,
        borderBlur: false,
        borderOutsideOnly: true,
        borderColor: .black
    )

    /// True while the appearance matches the Cinema preset. Computed, so any
    /// manual edit silently leaves "cinema mode" — by design.
    var isCinema: Bool {
        fontSize == 42 && !showBackground && showBorder && borderWidth == 2 && !borderBlur && borderOutsideOnly
            && !isBold
            && Self.colorsClose(textColor, Self.cinema.textColor)
            && Self.colorsClose(borderColor, .black)
    }

    /// Compare via sRGB components — NEVER compare the archived Data blobs,
    /// NSKeyedArchiver output is not canonical.
    static func colorsClose(_ a: Color, _ b: Color, tolerance: CGFloat = 0.004) -> Bool {
        guard let ca = NSColor(a).usingColorSpace(.sRGB),
              let cb = NSColor(b).usingColorSpace(.sRGB) else { return false }
        return abs(ca.redComponent - cb.redComponent) < tolerance
            && abs(ca.greenComponent - cb.greenComponent) < tolerance
            && abs(ca.blueComponent - cb.blueComponent) < tolerance
    }
}

/// Which unit the MIN / MAX duration fields of the settings bar are typed and
/// shown in (#59). Purely presentational: `SubtitleDisplaySettings` always
/// stores durations in seconds, because a project can hold tracks at different
/// frame rates and the linter, the presets and the timing pass all reason in
/// seconds. Frames are derived on the way in and out, against the current
/// track's rate.
public enum SubtitleDurationUnit: String, CaseIterable, Codable, Equatable, Identifiable {
    case seconds
    case frames

    public var id: String { rawValue }

    /// The one- or two-character tag shown in the read-only field.
    public var suffix: String {
        switch self {
        case .seconds: return "s"
        case .frames:  return "f"
        }
    }
}

public struct SubtitleDisplaySettings: Equatable, Codable {
    public var gapFrames: Int = 4
    public var minDurationSeconds: Double = 1.0
    /// The minimum as a frame count, when the rule is one: cinema asks for
    /// 15 frames at whatever rate the reel runs, which no number of seconds
    /// says (15/24 s is 15.6 frames at 25 fps). When set it is the minimum;
    /// `minDurationSeconds` then only records what it was at 24 fps. Read the
    /// minimum through `minimumSeconds(fps:)` / `minimumFrames(fps:)`.
    public var minDurationFrames: Int? = nil
    public var maxDurationSeconds: Double = 12.0
    public var cplLimit: Int = 42
    public var cpsLimit: Double = 20.0
    public var cplWarning: Bool = true
    public var cpsDisplay: Bool = true
    /// Lay generated cues out on a single line whenever the text can be split
    /// to fit one. Vertical (9:16) video is the case this exists for: the
    /// picture is narrow and a two-line cue eats a big share of the frame, so
    /// social edits want short one-liners even if that means more cues.
    public var preferSingleLine: Bool = false
    public var vPosition: Double = 8.0
    public var lineSpacing: Double = 6.0
    /// Global horizontal offset in percent of picture width, −50…+50,
    /// 0 = centered. Per-subtitle `HorizontalPosition.percentage` overrides it.
    public var hPosition: Double = 0

    /// Per-track delivery target. Together with the track's language this picks
    /// a `SubtitleProfile` (CPL/CPS/min-duration/gap defaults). Defaults to
    /// `.streaming` because most projects target Netflix/Amazon/Apple TV+.
    public var deliveryContext: SubtitleDeliveryContext = .streaming
    /// Whether the track is children's content — halves the CPS budget.
    public var contentClass: SubtitleContentClass = .adult
    /// When true, derived linter/line-wrapper defaults are taken from the
    /// active `SubtitleProfile` for the track's language + context. When
    /// false, the values above (cplLimit, cpsLimit, etc.) are used as-is.
    public var useProfileDefaults: Bool = true

    /// ID of the last `DurationPreset` applied via the settings-bar menu or
    /// the New Project sheet. Persists across app launches so the bar shows
    /// the right preset name even when the preset's values coincide with
    /// the Generic defaults (e.g. Amazon, WebVTT, DCP). Set to `"custom"`
    /// when the user edits a field manually, or `nil` on legacy blobs
    /// (treated as "Generic" for display).
    public var presetID: String? = "generic"

    /// Unit for the MIN / MAX fields in the settings bar. Display only —
    /// `minDurationSeconds` / `maxDurationSeconds` stay in seconds.
    public var durationUnit: SubtitleDurationUnit = .seconds

    public init(gapFrames: Int = 4, minDurationSeconds: Double = 1.0, maxDurationSeconds: Double = 12.0,
                cplLimit: Int = 42, cpsLimit: Double = 20.0, cplWarning: Bool = true, cpsDisplay: Bool = true,
                vPosition: Double = 8.0, lineSpacing: Double = 6.0,
                hPosition: Double = 0,
                deliveryContext: SubtitleDeliveryContext = .streaming,
                contentClass: SubtitleContentClass = .adult,
                useProfileDefaults: Bool = true,
                presetID: String? = "generic",
                preferSingleLine: Bool = false,
                durationUnit: SubtitleDurationUnit = .seconds) {
        self.gapFrames = gapFrames; self.minDurationSeconds = minDurationSeconds
        self.maxDurationSeconds = maxDurationSeconds; self.cplLimit = cplLimit; self.cpsLimit = cpsLimit
        self.cplWarning = cplWarning; self.cpsDisplay = cpsDisplay
        self.preferSingleLine = preferSingleLine
        self.vPosition = vPosition; self.lineSpacing = lineSpacing
        self.hPosition = hPosition
        self.deliveryContext = deliveryContext; self.contentClass = contentClass
        self.useProfileDefaults = useProfileDefaults
        self.presetID = presetID
        self.durationUnit = durationUnit
    }

    enum CodingKeys: String, CodingKey {
        case gapFrames, minDurationSeconds, minDurationFrames, maxDurationSeconds
        case cplLimit, cpsLimit, cplWarning, cpsDisplay
        case vPosition, lineSpacing, hPosition
        case deliveryContext, contentClass, useProfileDefaults
        case presetID, preferSingleLine, durationUnit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gapFrames          = try c.decodeIfPresent(Int.self,    forKey: .gapFrames) ?? 4
        minDurationSeconds = try c.decodeIfPresent(Double.self, forKey: .minDurationSeconds) ?? 1.0
        minDurationFrames  = try c.decodeIfPresent(Int.self,    forKey: .minDurationFrames)
        maxDurationSeconds = try c.decodeIfPresent(Double.self, forKey: .maxDurationSeconds) ?? 12.0
        cplLimit           = try c.decodeIfPresent(Int.self,    forKey: .cplLimit) ?? 42
        cpsLimit           = try c.decodeIfPresent(Double.self, forKey: .cpsLimit) ?? 20.0
        cplWarning         = try c.decodeIfPresent(Bool.self,   forKey: .cplWarning) ?? true
        cpsDisplay         = try c.decodeIfPresent(Bool.self,   forKey: .cpsDisplay) ?? true
        vPosition          = try c.decodeIfPresent(Double.self, forKey: .vPosition) ?? 8.0
        lineSpacing        = try c.decodeIfPresent(Double.self, forKey: .lineSpacing) ?? 6.0
        hPosition          = try c.decodeIfPresent(Double.self, forKey: .hPosition) ?? 0
        deliveryContext    = try c.decodeIfPresent(SubtitleDeliveryContext.self, forKey: .deliveryContext) ?? .streaming
        contentClass       = try c.decodeIfPresent(SubtitleContentClass.self,    forKey: .contentClass) ?? .adult
        useProfileDefaults = try c.decodeIfPresent(Bool.self,   forKey: .useProfileDefaults) ?? true
        presetID           = try c.decodeIfPresent(String.self, forKey: .presetID) ?? "generic"
        preferSingleLine   = try c.decodeIfPresent(Bool.self,   forKey: .preferSingleLine) ?? false
        durationUnit       = try c.decodeIfPresent(SubtitleDurationUnit.self, forKey: .durationUnit) ?? .seconds
    }
}

public extension SubtitleDisplaySettings {
    /// The shortest a cue may be, in frames at `fps`. A minimum given in
    /// seconds rounds *up*: 0.83 s at 25 fps is 21 frames, because 20 would
    /// be 0.80 s and too short.
    func minimumFrames(fps: Double) -> Int64 {
        if let frames = minDurationFrames { return Int64(max(1, frames)) }
        return Int64(max(1, (minDurationSeconds * DurationField.safeFPS(fps) - 1e-6).rounded(.up)))
    }

    /// The shortest a cue may be, in seconds at `fps`.
    func minimumSeconds(fps: Double) -> Double {
        guard let frames = minDurationFrames else { return minDurationSeconds }
        return Double(max(1, frames)) / DurationField.safeFPS(fps)
    }

    /// The longest a cue may be, in frames at `fps`. Rounds *down*: 7 s at
    /// 23.976 fps is 167 frames, because 168 would be 7.007 s.
    func maximumFrames(fps: Double) -> Int64 {
        Int64((maxDurationSeconds * DurationField.safeFPS(fps) + 1e-6).rounded(.down))
    }

    /// Matches DCPSMPTEFormat: baseVPosition 8.0 %, lineHeight 7.0 %.
    mutating func applyCinemaPositioning() {
        vPosition = 8.0
        lineSpacing = 7.0
    }
    var hasCinemaPositioning: Bool { vPosition == 8.0 && lineSpacing == 7.0 }
}

// MARK: - MIN / MAX duration fields

/// Formatting, parsing and clamping for the settings bar's MIN and MAX fields
/// when they are shown in frames rather than seconds (#59).
///
/// The whole point of keeping this out of the view is that the two units have
/// different *grains*, not just different numbers. In seconds the floor is a
/// tenth of a second and MAX must clear MIN by half a second; in frames the
/// floor is one frame and MAX must clear MIN by one frame. Rounding a clamp
/// meant for one grain into the other is how a "minimum 1 frame" field ends up
/// refusing to go below 3 at 25 fps.
public enum DurationField {
    /// A frame rate can be zero on a malformed track; every conversion goes
    /// through here so none of them divides by it.
    static func safeFPS(_ fps: Double) -> Double { fps > 0 ? fps : 25.0 }

    /// The number shown in the field for `seconds`.
    public static func display(seconds: Double, unit: SubtitleDurationUnit, fps: Double) -> Double {
        switch unit {
        case .seconds: return seconds
        case .frames:  return (seconds * safeFPS(fps)).rounded()
        }
    }

    /// The read-only label for an already-converted display value, unit
    /// suffix included.
    public static func label(display: Double, unit: SubtitleDurationUnit) -> String {
        switch unit {
        case .seconds: return String(format: "%.2fs", display)
        case .frames:  return "\(Int(display.rounded()))f"
        }
    }

    /// Seconds for a value the user typed or nudged in `unit`.
    public static func seconds(display: Double, unit: SubtitleDurationUnit, fps: Double) -> Double {
        switch unit {
        case .seconds: return display
        case .frames:  return display.rounded() / safeFPS(fps)
        }
    }

    /// Parse a typed field. Seconds keep the tolerant `m:ss` form; frames are a
    /// whole count, with a trailing "f" allowed so the displayed value pastes
    /// back in unchanged.
    public static func parse(_ text: String, unit: SubtitleDurationUnit) -> Double? {
        switch unit {
        case .seconds:
            return parseDurationSeconds(text)
        case .frames:
            var trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
            if trimmed.hasSuffix("f") { trimmed = String(trimmed.dropLast()) }
            trimmed = trimmed.trimmingCharacters(in: .whitespaces)
            guard let v = Double(trimmed.replacingOccurrences(of: ",", with: ".")), v >= 0 else { return nil }
            return v.rounded()
        }
    }

    /// One nudge of the scroll wheel, expressed in `unit`.
    public static func step(unit: SubtitleDurationUnit, isMaximum: Bool) -> Double {
        switch unit {
        case .seconds: return isMaximum ? 1.0 : 0.5
        case .frames:  return 1
        }
    }

    /// Smallest allowed MIN, in seconds.
    public static func floorSeconds(unit: SubtitleDurationUnit, fps: Double) -> Double {
        switch unit {
        case .seconds: return 0.1
        case .frames:  return 1 / safeFPS(fps)
        }
    }

    /// How far MAX must clear MIN, in seconds.
    public static func headroomSeconds(unit: SubtitleDurationUnit, fps: Double) -> Double {
        switch unit {
        case .seconds: return 0.5
        case .frames:  return 1 / safeFPS(fps)
        }
    }

    /// Apply a new MIN, pushing MAX up if it would no longer clear it.
    public static func commitMinimum(_ newSeconds: Double,
                                     unit: SubtitleDurationUnit,
                                     fps: Double,
                                     into settings: inout SubtitleDisplaySettings) {
        let clamped = max(floorSeconds(unit: unit, fps: fps), newSeconds)
        settings.minDurationSeconds = clamped
        // Typed in frames, it is a frame count and stays one at any rate;
        // typed in seconds, it is a duration.
        settings.minDurationFrames = unit == .frames
            ? Int((clamped * safeFPS(fps)).rounded()) : nil
        let headroom = headroomSeconds(unit: unit, fps: fps)
        if settings.maxDurationSeconds < clamped + headroom {
            settings.maxDurationSeconds = clamped + headroom
        }
        settings.presetID = "custom"
    }

    /// Apply a new MAX, held above MIN.
    public static func commitMaximum(_ newSeconds: Double,
                                     unit: SubtitleDurationUnit,
                                     fps: Double,
                                     into settings: inout SubtitleDisplaySettings) {
        settings.maxDurationSeconds = max(settings.minimumSeconds(fps: fps) + headroomSeconds(unit: unit, fps: fps),
                                          newSeconds)
        settings.presetID = "custom"
    }

    /// Nudge MIN by one step in the active unit. Nudging in frames walks whole
    /// frames even when the stored value came from a preset expressed in
    /// seconds, so 1.00 s at 25 fps steps to 26 frames, not to 25.5.
    public static func nudgeMinimum(up: Bool,
                                    unit: SubtitleDurationUnit,
                                    fps: Double,
                                    into settings: inout SubtitleDisplaySettings) {
        let shown = display(seconds: settings.minimumSeconds(fps: fps), unit: unit, fps: fps)
        let moved = shown + (up ? 1 : -1) * step(unit: unit, isMaximum: false)
        commitMinimum(seconds(display: moved, unit: unit, fps: fps), unit: unit, fps: fps, into: &settings)
    }

    /// Nudge MAX by one step in the active unit.
    public static func nudgeMaximum(up: Bool,
                                    unit: SubtitleDurationUnit,
                                    fps: Double,
                                    into settings: inout SubtitleDisplaySettings) {
        let shown = display(seconds: settings.maxDurationSeconds, unit: unit, fps: fps)
        let moved = shown + (up ? 1 : -1) * step(unit: unit, isMaximum: true)
        commitMaximum(seconds(display: moved, unit: unit, fps: fps), unit: unit, fps: fps, into: &settings)
    }
}

// MARK: - Duration parsing

/// Parse a user-typed duration string into seconds. Accepts:
///   - Plain decimal seconds: `"0.833"`, `"7"`, `"7.5"`
///   - `m:ss` / `m:ss.fff` / `h:mm:ss` / `h:mm:ss.fff`
/// Returns `nil` on parse failure. The result is not clamped — the caller
/// is responsible for applying its own min/max bounds.
public func parseDurationSeconds(_ text: String) -> Double? {
    var trimmed = text.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }

    // Strip a trailing unit suffix ("s", "sec", "seconds") so values
    // produced by the formatter (e.g. "0.83s") round-trip cleanly when
    // the user clicks away without editing.
    let lowercased = trimmed.lowercased()
    for suffix in ["seconds", "second", "secs", "sec", "s"] {
        if lowercased.hasSuffix(suffix) {
            trimmed = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
    }
    guard !trimmed.isEmpty else { return nil }

    // Decimal seconds: "0.833", "7", "7.5"
    if let v = Double(trimmed.replacingOccurrences(of: ",", with: ".")), v >= 0 {
        return v
    }

    // Time form: h:mm:ss[.fff] / m:ss[.fff] / m:ss
    let parts = trimmed.split(separator: ":").map(String.init)
    guard parts.count == 2 || parts.count == 3 else { return nil }
    let comps = parts.compactMap { Double($0) }
    guard comps.count == parts.count, comps.allSatisfy({ $0 >= 0 }) else { return nil }

    var seconds = 0.0
    if parts.count == 2 {
        // m:ss[.fff]
        seconds = comps[0] * 60 + comps[1]
    } else {
        // h:mm:ss[.fff]
        seconds = comps[0] * 3600 + comps[1] * 60 + comps[2]
    }
    return seconds
}

// MARK: - Duration presets

/// A named set of display-settings values the user can apply in one click.
/// `nil` fields mean "no value defined by this spec" — when a preset is
/// applied, `nil` fields fall back to the `Generic` preset's values, so the
/// whole settings blob is always reset to a known state (never a partial
/// override).
public struct DurationPreset: Identifiable, Hashable {
    public enum Category: String, Hashable, Codable {
        case deliveryFormat
        case languageProfile
        case generic
        case user
    }

    public let id: String
    public let displayName: String
    public let category: Category
    public let minDurationSeconds: Double?
    /// The minimum as a frame count, for specs that state it that way (DCP:
    /// 15 frames). Takes precedence over `minDurationSeconds`.
    public let minDurationFrames: Int?
    public let maxDurationSeconds: Double?
    public let cplLimit: Int?
    public let cpsLimit: Double?
    public let gapFrames: Int?
    /// Prefer one-line cues (see `SubtitleDisplaySettings.preferSingleLine`).
    /// `nil` means "no opinion" and resolves to `false`.
    public let preferSingleLine: Bool?

    public init(id: String, displayName: String, category: Category,
                minDurationSeconds: Double?, maxDurationSeconds: Double?,
                cplLimit: Int?, cpsLimit: Double?, gapFrames: Int?,
                preferSingleLine: Bool? = nil, minDurationFrames: Int? = nil) {
        self.preferSingleLine = preferSingleLine
        self.minDurationFrames = minDurationFrames
        self.id = id
        self.displayName = displayName
        self.category = category
        self.minDurationSeconds = minDurationSeconds
        self.maxDurationSeconds = maxDurationSeconds
        self.cplLimit = cplLimit
        self.cpsLimit = cpsLimit
        self.gapFrames = gapFrames
    }

    /// Apply this preset to `settings`, resetting all five fields and
    /// recording the preset's ID in `settings.presetID` so the settings-bar
    /// menu can display the right name even when the values coincide with
    /// the Generic defaults (e.g. Amazon, WebVTT, DCP). `nil` fields fall
    /// back to the `Generic` preset's values so the result is always a
    /// fully-specified settings blob.
    ///
    /// Also sets `useProfileDefaults = false` so the live linter uses these
    /// manual values rather than the per-language `SubtitleProfile` defaults.
    /// (Without this, picking "Netflix" would set `minDurationSeconds` to
    /// 0.833 s but the linter would keep using the profile's 0.167 s ATAA
    /// minimum and flag short cues that should pass.)
    public func apply(to settings: inout SubtitleDisplaySettings) {
        let fallback = DurationPreset.generic
        settings.minDurationSeconds = minDurationSeconds ?? fallback.minDurationSeconds ?? 1.0
        settings.minDurationFrames  = minDurationFrames
        settings.maxDurationSeconds = maxDurationSeconds ?? fallback.maxDurationSeconds ?? 12.0
        settings.cplLimit           = cplLimit           ?? fallback.cplLimit           ?? 42
        settings.cpsLimit           = cpsLimit           ?? fallback.cpsLimit           ?? 20.0
        settings.gapFrames          = gapFrames          ?? fallback.gapFrames          ?? 4
        settings.preferSingleLine   = preferSingleLine   ?? false
        // Keep max ≥ min + 0.5 — a preset shouldn't yield a broken state.
        if settings.maxDurationSeconds < settings.minDurationSeconds + 0.5 {
            settings.maxDurationSeconds = settings.minDurationSeconds + 0.5
        }
        settings.presetID = id
        settings.useProfileDefaults = false
    }
}

public extension DurationPreset {

    /// The thresholds the "Fix Gaps & Timing" pass should use when the user
    /// picks this spec, resolved into the frame domain at `frameRate`.
    ///
    /// A preset's `nil` fields mean "this spec has no opinion" (Amazon states
    /// no minimum duration, iTunes states no gap). Those fall back to the
    /// project's own MIN/MAX/GAP bar rather than to nothing, so the pass always
    /// has a complete rule set and never silently skips a correction the user
    /// ticked.
    func timingThresholds(frameRate: FrameRate,
                          fallback: SubtitleDisplaySettings)
        -> (gapFrames: Int, minFrames: Int64, maxFrames: Int64,
            minSeconds: Double, maxSeconds: Double) {
        // Resolve through one settings value so the rounding rules live in
        // one place: a minimum rounds up, a maximum down, and a minimum given
        // in frames is that many frames at any rate.
        let fps = max(1.0, frameRate.value)
        var resolved = fallback
        if minDurationFrames != nil || minDurationSeconds != nil {
            resolved.minDurationFrames = minDurationFrames
            resolved.minDurationSeconds = minDurationSeconds ?? fallback.minDurationSeconds
        }
        resolved.maxDurationSeconds = maxDurationSeconds ?? fallback.maxDurationSeconds
        let gap  = gapFrames ?? fallback.gapFrames
        return (gapFrames: max(0, gap),
                minFrames: resolved.minimumFrames(fps: fps),
                maxFrames: resolved.maximumFrames(fps: fps),
                minSeconds: resolved.minimumSeconds(fps: fps),
                maxSeconds: resolved.maxDurationSeconds)
    }

    /// The reading-speed limit the "Fix Gaps & Timing" pass should use when
    /// the user picks this spec: its own, else the project's CPS bar — the
    /// same fallback `timingThresholds` makes for the durations and the gap.
    func readingSpeedLimit(fallback: SubtitleDisplaySettings) -> Double {
        cpsLimit ?? fallback.cpsLimit
    }

    /// The presets offered as a delivery target in the Fix Gaps & Timing sheet:
    /// the delivery formats and language profiles the app already knows, plus
    /// any the user saved. `Generic` stands in for "just use the MIN/MAX/GAP
    /// bar", so it stays at the top.
    static var timingTargets: [DurationPreset] {
        let bundledTargets = bundled.filter { $0.id != "generic" }
        return [.generic] + bundledTargets + UserPresetStore.shared.loadAll()
    }
}

public extension DurationPreset {
    /// The fallback / "no spec" preset. Mirrors `SubtitleDisplaySettings`
    /// defaults.
    static let generic = DurationPreset(
        id: "generic",
        displayName: "Generic",
        category: .generic,
        minDurationSeconds: 1.0,
        maxDurationSeconds: 12.0,
        cplLimit: 42,
        cpsLimit: 20.0,
        gapFrames: 4
    )

    /// Returns the preset recorded in `settings.presetID`, falling back to
    /// `generic` for legacy blobs (nil ID) and to a synthetic "Custom"
    /// entry when the stored ID is `"custom"` or doesn't match any bundled
    /// preset (e.g. the user edited a field manually after applying one).
    static func current(for settings: SubtitleDisplaySettings) -> DurationPreset {
        let id = settings.presetID ?? "generic"
        if id == "custom" {
            return DurationPreset(
                id: "custom",
                displayName: String(localized: "Custom"),
                category: .generic,
                minDurationSeconds: settings.minDurationSeconds,
                maxDurationSeconds: settings.maxDurationSeconds,
                cplLimit: settings.cplLimit,
                cpsLimit: settings.cpsLimit,
                gapFrames: settings.gapFrames,
                minDurationFrames: settings.minDurationFrames
            )
        }
        if let preset = all.first(where: { $0.id == id }) {
            return preset
        }
        return DurationPreset.generic
    }
}

// MARK: - User preset store

/// Persists user-saved custom `DurationPreset`s in UserDefaults so they're
/// available across projects and app launches. Each stored preset has a
/// stable UUID-based `id` (prefixed `user_`) and a user-chosen display name.
public final class UserPresetStore {
    public static let shared = UserPresetStore()

    private static let storageKey = "alphasub.userPresets"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: Load / save

    /// All user-saved presets, in the order they were added.
    public func loadAll() -> [DurationPreset] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let presets = try? JSONDecoder().decode([StoredPreset].self, from: data)
        else { return [] }
        return presets.map { $0.toPreset() }
    }

    /// Replace the entire stored list. Used by add/rename/delete operations.
    public func saveAll(_ presets: [DurationPreset]) {
        let stored = presets.map { StoredPreset(from: $0) }
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    // MARK: Mutations

    /// Save the current `settings` values as a new named preset. Returns the
    /// created preset so the caller can immediately select it.
    @discardableResult
    public func save(name: String, from settings: SubtitleDisplaySettings) -> DurationPreset {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let finalName = trimmed.isEmpty ? String(localized: "My Preset") : trimmed
        var all = loadAll()
        let preset = DurationPreset(
            id: "user_\(UUID().uuidString)",
            displayName: finalName,
            category: .user,
            minDurationSeconds: settings.minDurationSeconds,
            maxDurationSeconds: settings.maxDurationSeconds,
            cplLimit: settings.cplLimit,
            cpsLimit: settings.cpsLimit,
            gapFrames: settings.gapFrames,
            minDurationFrames: settings.minDurationFrames
        )
        all.append(preset)
        saveAll(all)
        return preset
    }

    /// Rename the preset with `id` to `newName`. Does nothing if not found.
    public func rename(id: String, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        var all = loadAll()
        guard let idx = all.firstIndex(where: { $0.id == id }) else { return }
        all[idx] = DurationPreset(
            id: all[idx].id,
            displayName: trimmed,
            category: .user,
            minDurationSeconds: all[idx].minDurationSeconds,
            maxDurationSeconds: all[idx].maxDurationSeconds,
            cplLimit: all[idx].cplLimit,
            cpsLimit: all[idx].cpsLimit,
            gapFrames: all[idx].gapFrames,
            minDurationFrames: all[idx].minDurationFrames
        )
        saveAll(all)
    }

    /// Delete the preset with `id`. Does nothing if not found.
    public func delete(id: String) {
        var all = loadAll()
        all.removeAll { $0.id == id }
        saveAll(all)
    }

    /// Look up a stored preset by ID. Returns nil for bundled presets.
    public func find(id: String) -> DurationPreset? {
        loadAll().first { $0.id == id }
    }

    // MARK: Internal Codable representation

    /// Codable wrapper so `DurationPreset` (which has non-Codable
    /// `LocalizedStringKey`-sourced displayName in some paths) round-trips
    /// cleanly. Stored presets always use plain String names.
    private struct StoredPreset: Codable {
        let id: String
        let displayName: String
        let minDurationSeconds: Double
        let maxDurationSeconds: Double
        let cplLimit: Int
        let cpsLimit: Double
        let gapFrames: Int
        let minDurationFrames: Int?

        init(from preset: DurationPreset) {
            self.minDurationFrames = preset.minDurationFrames
            self.id = preset.id
            self.displayName = preset.displayName
            self.minDurationSeconds = preset.minDurationSeconds ?? 1.0
            self.maxDurationSeconds = preset.maxDurationSeconds ?? 12.0
            self.cplLimit = preset.cplLimit ?? 42
            self.cpsLimit = preset.cpsLimit ?? 20.0
            self.gapFrames = preset.gapFrames ?? 4
        }

        func toPreset() -> DurationPreset {
            DurationPreset(
                id: id,
                displayName: displayName,
                category: .user,
                minDurationSeconds: minDurationSeconds,
                maxDurationSeconds: maxDurationSeconds,
                cplLimit: cplLimit,
                cpsLimit: cpsLimit,
                gapFrames: gapFrames,
                minDurationFrames: minDurationFrames
            )
        }
    }
}

public extension DurationPreset {
    /// All presets available for selection: bundled presets + user-saved
    /// custom presets (loaded from `UserPresetStore`). User presets appear
    /// in their own section at the end.
    static var all: [DurationPreset] {
        bundled + UserPresetStore.shared.loadAll()
    }

    /// Bundled (non-user) presets only. Used when we want to avoid
    /// hitting UserDefaults repeatedly (e.g. in tests).
    static let bundled: [DurationPreset] = [
        // Vertical / social (9:16). A narrow frame makes a two-line cue eat a
        // big share of the picture, so the rules are short lines, one line
        // wherever the text can be split to fit, and a shorter maximum so
        // cues turn over with the speech instead of hanging.
        .init(id: "vertical_social", displayName: "Vertical / Social (9:16)",
              category: .deliveryFormat,
              minDurationSeconds: 1.0, maxDurationSeconds: 6.0,
              cplLimit: 38, cpsLimit: 20.0, gapFrames: 4,
              preferSingleLine: true),
        // Delivery formats — values mirror ConformanceValidator.spec(for:)
        .init(id: "netflix", displayName: "Netflix", category: .deliveryFormat,
              minDurationSeconds: 5.0 / 6.0, maxDurationSeconds: 7.0,
              cplLimit: 42, cpsLimit: 20.0, gapFrames: 2),
        .init(id: "itunes", displayName: "iTunes / Apple", category: .deliveryFormat,
              minDurationSeconds: nil, maxDurationSeconds: 8.0,
              cplLimit: 42, cpsLimit: nil, gapFrames: nil),
        .init(id: "amazon", displayName: "Amazon Prime Video", category: .deliveryFormat,
              minDurationSeconds: nil, maxDurationSeconds: nil,
              cplLimit: 42, cpsLimit: nil, gapFrames: nil),
        .init(id: "ebu_stl", displayName: "EBU STL", category: .deliveryFormat,
              minDurationSeconds: nil, maxDurationSeconds: nil,
              cplLimit: 40, cpsLimit: nil, gapFrames: nil),
        .init(id: "scc", displayName: "SCC (CEA-608)", category: .deliveryFormat,
              minDurationSeconds: nil, maxDurationSeconds: nil,
              cplLimit: 32, cpsLimit: nil, gapFrames: nil),
        .init(id: "webvtt", displayName: "WebVTT", category: .deliveryFormat,
              minDurationSeconds: nil, maxDurationSeconds: nil,
              cplLimit: 42, cpsLimit: nil, gapFrames: nil),
        .init(id: "ttml", displayName: "TTML / IMSC", category: .deliveryFormat,
              minDurationSeconds: nil, maxDurationSeconds: nil,
              cplLimit: 42, cpsLimit: nil, gapFrames: nil),
        // Cinema DCP norms (ISDCF / DCP delivery specs): 52 chars/line, min 15
        // frames on screen, 2-frame gap. Mirrors ConformanceValidator's DCP
        // spec: the minimum is 15 *frames* at the reel's rate (the seconds
        // are what that is at 24 fps, for readers that only know seconds).
        .init(id: "dcp_smpte", displayName: "DCP SMPTE ST 428-7", category: .deliveryFormat,
              minDurationSeconds: 15.0 / 24.0, maxDurationSeconds: nil,
              cplLimit: 52, cpsLimit: nil, gapFrames: 2, minDurationFrames: 15),
        .init(id: "dcp_interop", displayName: "DLP Cinema InterOp (CineCanvas)", category: .deliveryFormat,
              minDurationSeconds: 15.0 / 24.0, maxDurationSeconds: nil,
              cplLimit: 52, cpsLimit: nil, gapFrames: 2, minDurationFrames: 15),

        // Language profiles — values mirror SubtitleProfile presets
        .init(id: "bbc", displayName: "BBC", category: .languageProfile,
              minDurationSeconds: 20.0 / 24.0,
              maxDurationSeconds: 6.0,
              cplLimit: 37, cpsLimit: 17.0, gapFrames: 2),
        // A preset named after a standard carries the standard's numbers
        // (ATAA, *Normes de sous-titrage français*: 16 frames minimum, 5 s
        // maximum, 4 frames between cues, 14–15 characters per second). The
        // lenient French values stay where they belong, in the unnamed
        // per-language default (`SubtitleProfile.frCinema` / `frStreaming`).
        .init(id: "ataa_cinema", displayName: "ATAA Cinema (FR)", category: .languageProfile,
              minDurationSeconds: 16.0 / 24.0,
              maxDurationSeconds: 5.0,
              cplLimit: 40, cpsLimit: 15.0, gapFrames: 4, minDurationFrames: 16),
        .init(id: "ataa_streaming", displayName: "ATAA Streaming (FR)", category: .languageProfile,
              minDurationSeconds: 16.0 / 24.0,
              maxDurationSeconds: 5.0,
              cplLimit: 42, cpsLimit: 15.0, gapFrames: 4, minDurationFrames: 16),

        // Generic
        .generic,
    ]
}
