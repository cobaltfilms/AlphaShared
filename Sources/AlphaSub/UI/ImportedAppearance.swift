import SwiftUI
import AppKit
import AlphaSubCore

/// Builds a viewer appearance from the display attributes an imported DCP
/// subtitle file declares (issue #51).
///
/// A DCP XML states exactly how a cinema server will draw the cues: which font,
/// at what size, in what colour, with which outline. AlphaSub already parses all
/// of that into the track's `dcp_font_*` metadata for lossless round-tripping,
/// but the preview went on using the user's own appearance settings — so the
/// window showed one thing and the projector another. This turns that metadata
/// into a `SubtitleAppearance` so the preview can match the delivery.
public enum ImportedAppearance {

    /// The D-Cinema screen height the `Font Size` point value is relative to:
    /// the subtitle specs (TI CineCanvas / SMPTE ST 428-7) render the picture
    /// as an 11-inch screen, and a point is 1/72 inch — 11 × 72 = 792 pt.
    static let dcpScreenHeightPoints: Double = 792

    /// Converts a DCP `Font Size` value (points) into the viewer's sizing
    /// space (pixels on a 1080-line reference frame — see
    /// `SubtitleFrameCompositor`). A 42 pt font covers 42/792 of the picture
    /// height, i.e. 42 × 1080/792 ≈ 57 px on the reference frame. Mapping the
    /// raw point value 1:1 rendered imported DCP subtitles ~27% too small
    /// (issue #63).
    static func viewerFontSize(dcpPoints: Double) -> Double {
        dcpPoints * (Double(SubtitleFrameCompositor.referenceFrameHeight) / dcpScreenHeightPoints)
    }

    /// What a DCP declares about drawing its text, independent of where it was
    /// read from.
    ///
    /// The same six facts arrive two ways: as `dcp_font_*` metadata on an
    /// imported track, and as a `DCPSubtitleStyle` on a project a DCP mastering
    /// tool is authoring. They must produce the same appearance — a burn-in
    /// that disagrees with the preview is a bug the operator only discovers on
    /// a screen — so both funnel through this one struct.
    public struct DCPFontAttributes {
        /// AARRGGBB, alpha first, as DCP metadata writes it.
        public var colorAARRGGBB: String?
        /// Points against the 792 pt virtual screen.
        public var sizePoints: Double?
        public var isBold: Bool?
        /// "none", "border" or "shadow".
        public var effect: String?
        public var effectSize: Double?
        public var effectColorAARRGGBB: String?
        /// Font id / URN / URI, any of which may name a real family.
        public var fontReferences: [String]

        public init(colorAARRGGBB: String? = nil, sizePoints: Double? = nil,
                    isBold: Bool? = nil, effect: String? = nil, effectSize: Double? = nil,
                    effectColorAARRGGBB: String? = nil, fontReferences: [String] = []) {
            self.colorAARRGGBB = colorAARRGGBB
            self.sizePoints = sizePoints
            self.isBold = isBold
            self.effect = effect
            self.effectSize = effectSize
            self.effectColorAARRGGBB = effectColorAARRGGBB
            self.fontReferences = fontReferences
        }

        /// False when nothing was declared. A style that states nothing must
        /// not reset the user's own settings to defaults.
        public var declaresAnything: Bool {
            colorAARRGGBB != nil || sizePoints != nil || isBold != nil
                || effect != nil || effectSize != nil || effectColorAARRGGBB != nil
        }
    }

    /// The display attributes an imported file declared, or nil when the track
    /// carries none (SRT, VTT and friends state nothing about appearance).
    ///
    /// DCP font sizes are points against an 11-inch screen (792 pt); they are
    /// converted to the compositor's 1080-reference pixels so the preview
    /// matches what a cinema server draws.
    public static func appearance(for track: Track,
                                  base: SubtitleAppearance = SubtitleAppearance()) -> SubtitleAppearance? {
        let m = track.metadata
        // Only DCP formats declare this. Requiring at least one attribute keeps
        // a track that merely *originated* as DCP but carries nothing useful
        // from resetting the user's settings to defaults.
        let attributes = DCPFontAttributes(
            colorAARRGGBB: m["dcp_font_color"],
            sizePoints: m["dcp_font_size"].flatMap(Double.init),
            isBold: m["dcp_font_weight"].map { $0.lowercased() == "bold" },
            effect: m["dcp_font_effect"],
            effectSize: m["dcp_font_effectSize"].flatMap(Double.init),
            effectColorAARRGGBB: m["dcp_font_effectColor"],
            fontReferences: [m["dcp_font_id"], m["dcp_font_uri"], m["dcp_font_urn"]].compactMap { $0 })
        guard attributes.declaresAnything else { return nil }
        return appearance(dcp: attributes, base: base)
    }

    /// The same conversion, from values rather than from track metadata.
    ///
    /// This is what makes a DCP mastering tool's burn-in match its own preview:
    /// the project's `DCPSubtitleStyle` carries these six facts directly, and
    /// scaling them by hand at the call site is how the two drift apart.
    public static func appearance(dcp: DCPFontAttributes,
                                  base: SubtitleAppearance = SubtitleAppearance()) -> SubtitleAppearance {
        var appearance = base

        if let hex = dcp.colorAARRGGBB, let c = DCPColorBridge.textColor(fromHex: hex) {
            appearance.textColor = Color(nsColor: nsColor(c))
        }
        if let size = dcp.sizePoints, size > 0 {
            appearance.fontSize = viewerFontSize(dcpPoints: size)
        }
        appearance.isBold = dcp.isBold ?? false

        // Effect="none" means the server draws no outline at all; "border" and
        // "shadow" both draw one, and EffectSize is its thickness.
        switch dcp.effect?.lowercased() {
        case "none":
            appearance.showBorder = false
        case .some:
            appearance.showBorder = true
            if let size = dcp.effectSize {
                // EffectSize is fractional (1.5 is the norm) and the viewer's
                // border accepts fractional pixels (issue #64) — keep it as-is.
                appearance.borderWidth = min(8, max(1, size))
            }
        case nil:
            break
        }
        if let hex = dcp.effectColorAARRGGBB, let c = DCPColorBridge.textColor(fromHex: hex) {
            appearance.borderColor = Color(nsColor: nsColor(c))
        }
        // A DCP has no background box — the projector composites the text over
        // the picture directly. Showing one in the preview misrepresents it.
        appearance.showBackground = false

        // The DCP references its font by Id / file URI, not by family name,
        // but InterOp files commonly use the real name ("Arial", URI
        // "Arial.ttf"). Adopt it when it names an installed family, so the
        // preview uses the same typeface the projector would (issue #59).
        if let family = installedFamily(among: dcp.fontReferences) {
            appearance.fontName = family
        }

        return appearance
    }

    /// The installed font family the file's font reference names, or nil when
    /// nothing matches (the Id is opaque, or the font isn't installed — in
    /// which case the preview keeps the user's own font).
    static func declaredFontFamily(metadata: [String: String]) -> String? {
        installedFamily(among: [metadata["dcp_font_id"],
                                metadata["dcp_font_uri"],
                                metadata["dcp_font_urn"]].compactMap { $0 })
    }

    /// The first reference that names an installed family, stripped of any file
    /// extension. nil when none matches — the Id is opaque, or the font is not
    /// installed, in which case the caller keeps whatever font it had.
    static func installedFamily(among references: [String]) -> String? {
        let installed = NSFontManager.shared.availableFontFamilies
        for reference in references {
            let candidates = [
                reference,
                (reference as NSString).lastPathComponent
                    .replacingOccurrences(of: #"\.[A-Za-z0-9]+$"#, with: "",
                                          options: .regularExpression),
            ]
            for candidate in candidates where !candidate.isEmpty {
                if let match = installed.first(where: {
                    $0.compare(candidate, options: .caseInsensitive) == .orderedSame
                }) {
                    return match
                }
            }
        }
        return nil
    }

    /// A short human summary of what would change, for the prompt that offers
    /// to adopt it. Empty when the file declares nothing recognisable.
    public static func summary(for track: Track) -> String {
        let m = track.metadata
        var parts: [String] = []
        if let size = m["dcp_font_size"] { parts.append("size \(size)") }
        if let color = m["dcp_font_color"],
           let c = DCPColorBridge.textColor(fromHex: color) {
            parts.append(c.hexString)
        }
        if let effect = m["dcp_font_effect"] {
            let size = m["dcp_font_effectSize"].map { " \($0)" } ?? ""
            parts.append("\(effect)\(size)")
        }
        if m["dcp_font_weight"]?.lowercased() == "bold" { parts.append("bold") }
        return parts.joined(separator: ", ")
    }

    private static func nsColor(_ c: TextColor) -> NSColor {
        NSColor(srgbRed: CGFloat(c.r) / 255.0,
                green: CGFloat(c.g) / 255.0,
                blue: CGFloat(c.b) / 255.0,
                alpha: 1)
    }
}

/// DCP writes `AARRGGBB` — alpha first, the reverse of `TextColor(hex:)`.
/// `AlphaSubFormats.DCPColor` does this too, but AlphaSubUI must not depend on
/// the formats module, so the four lines are repeated rather than the dependency.
enum DCPColorBridge {
    static func textColor(fromHex hex: String) -> TextColor? {
        let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# \n\t\r"))
        guard !clean.isEmpty, clean.allSatisfy({ $0.isHexDigit }) else { return nil }
        switch clean.count {
        case 8: return TextColor(hex: String(clean.dropFirst(2)))
        case 6: return TextColor(hex: clean)
        default: return nil
        }
    }
}
