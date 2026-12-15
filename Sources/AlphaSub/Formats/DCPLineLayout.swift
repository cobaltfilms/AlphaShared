import Foundation
import CoreGraphics
import CoreText
import AlphaSubCore

// MARK: - Where a DCP line's text lands, measured the way it is drawn
//
// This is the measuring and placing half of `DCPOverlayRenderer` (AlphaSubUI),
// moved here unchanged so that something other than a renderer can ask the
// same question: the on-screen overlap check (`SubtitleOverlapCheck`) needs
// the boxes the player draws, and a second text-layout rule written for it
// would sooner or later disagree with the picture. The renderer now calls
// these functions for its own layout, so the two cannot drift.

public enum DCPLineLayout {

    /// Font paddings are authored against a 1080-line reference, matching
    /// SubtitleFrameCompositor. The font size is not — see `fontPixelSize`.
    public static let referenceHeight: CGFloat = 1080
    /// SubtitleFrameCompositor.outerHPadding.
    public static let horizontalMargin: CGFloat = 16

    /// Where one line's text box lands, in TOP-DOWN canvas coordinates.
    ///
    /// Given a picture rect and a measured text size, this is the whole of
    /// what "Vposition 86, Halign left, Hposition 5" means.
    /// - Parameter baselineDrop: how far the ink falls BELOW the baseline in
    ///   the measured box — the font's descent, plus whatever leading the
    ///   layout put under it. A DCP's `Vposition` is the BASELINE, not the
    ///   bottom of a text box: CST-RT-028 §5.7 states every position as a
    ///   "ligne de base". See `DCPOverlayRenderer.lineFrame` for the history.
    public static func lineFrame(for line: DCPLinePosition,
                                 textSize: CGSize,
                                 pictureRect: CGRect,
                                 safeAreaBottomFraction: Double = 0.08,
                                 baselineDrop: CGFloat = 0) -> CGRect {
        let sf = max(pictureRect.height / referenceHeight, 0.01)
        let hPad = horizontalMargin * sf

        let vertical = DCPOverlayGeometry.verticalPlacement(
            line.vertical, safeAreaBottomFraction: safeAreaBottomFraction, lines: line.lineCount)
        let y: CGFloat
        switch vertical.anchor {
        case .top:
            y = pictureRect.minY + pictureRect.height * CGFloat(vertical.insetFraction)
        case .center:
            y = pictureRect.midY - textSize.height / 2
        case .bottom:
            // EVERY bottom-anchored position is a baseline, not a box edge.
            // CST-RT-028 §5.7 states subtitle positions as a "ligne de base",
            // and it does not carve out an exception for the ones this app
            // generates itself. Measuring the safe-area and line-shift cases to
            // the box instead left the track's own V pos sitting a descender
            // and a padding above where the viewer guides — which have always
            // drawn baselines — said it would be, so an operator had to set the
            // guide to about 4 % to match a track set to 2 %.
            y = pictureRect.maxY - pictureRect.height * CGFloat(vertical.insetFraction)
                - textSize.height + baselineDrop
        }

        let horizontal = DCPOverlayGeometry.horizontalPlacement(line.horizontal,
                                                                alignment: line.alignment)
        let x: CGFloat
        switch horizontal.anchor {
        case .leading:
            // A flush edge still gets the reading margin; a positioned one is
            // where the author put it and must not be nudged.
            let inset = horizontal.insetFraction == 0
                ? hPad : pictureRect.width * CGFloat(horizontal.insetFraction)
            x = pictureRect.minX + inset
        case .trailing:
            let inset = horizontal.insetFraction == 0
                ? hPad : pictureRect.width * CGFloat(horizontal.insetFraction)
            x = pictureRect.maxX - inset - textSize.width
        case .center:
            x = pictureRect.midX - textSize.width / 2
                + pictureRect.width * CGFloat(horizontal.centreOffsetFraction)
        }

        return CGRect(x: x, y: y, width: textSize.width, height: textSize.height)
    }

    // MARK: Font

    /// The pixel size the renderer draws a `dcpPoints` font at on a picture
    /// `pictureHeight` tall — never below 9, so a thumbnail stays legible.
    public static func drawnFontSize(dcpPoints: Double, pictureHeight: CGFloat) -> CGFloat {
        max(9, DCPOverlayGeometry.fontPixelSize(dcpPoints: dcpPoints, pictureHeight: pictureHeight))
    }

    /// The font the renderer draws with: the system UI font at `size`, bold
    /// when the appearance asks for it.
    public static func rendererFont(size: CGFloat, isBold: Bool) -> CTFont {
        let font = CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        return isBold
            ? CTFontCreateCopyWithSymbolicTraits(font, size, nil, .traitBold, .traitBold) ?? font
            : font
    }

    /// The widest a line may be before Core Text wraps it.
    public static func maxTextWidth(pictureRect: CGRect) -> CGFloat {
        let sf = max(pictureRect.height / referenceHeight, 0.01)
        return max(1, pictureRect.width - 2 * horizontalMargin * sf)
    }

    // MARK: Text

    /// Build one line as styled runs.
    ///
    /// `font` is the line's base font, already carrying the appearance's
    /// document-wide weight; each run adds its own italic/bold on top, which is
    /// how a DCP that italicises a single word inside a `<Text>` renders. Run
    /// colours apply to the fill pass only (`applyRunColors`).
    public static func attributed(_ segments: [TextSegment], font: CTFont, color: CGColor,
                                  alignment: AlphaSubCore.TextAlignment,
                                  applyRunColors: Bool) -> NSAttributedString {
        var ctAlign: CTTextAlignment
        switch alignment {
        case .left, .start: ctAlign = .left
        case .right, .end:  ctAlign = .right
        case .center:       ctAlign = .center
        }
        var settings = [CTParagraphStyleSetting(
            spec: .alignment,
            valueSize: MemoryLayout<CTTextAlignment>.size,
            value: &ctAlign)]
        let paragraph = CTParagraphStyleCreate(&settings, settings.count)

        let result = NSMutableAttributedString()
        for segment in segments where !segment.text.isEmpty {
            var attrs: [NSAttributedString.Key: Any] = [
                Key.font: styled(font, style: segment.style),
                Key.foregroundColor: runColor(segment, base: color, apply: applyRunColors),
                Key.paragraphStyle: paragraph,
            ]
            if segment.style.contains(.underline) {
                attrs[Key.underlineStyle] = 1
            }
            if segment.style.contains(.strikethrough) {
                attrs[Key.strikethroughStyle] = 1
            }
            result.append(NSAttributedString(string: segment.text, attributes: attrs))
        }
        return result
    }

    /// AppKit's attribute keys (`.font`, `.foregroundColor`…), spelled by
    /// their raw values: they are AppKit's to declare and this target does
    /// not import AppKit, but they are the same keys, so Core Text reads the
    /// string exactly as it did when the renderer built it.
    enum Key {
        static let font = NSAttributedString.Key("NSFont")
        static let foregroundColor = NSAttributedString.Key("NSColor")
        static let paragraphStyle = NSAttributedString.Key("NSParagraphStyle")
        static let underlineStyle = NSAttributedString.Key("NSUnderline")
        static let strikethroughStyle = NSAttributedString.Key("NSStrikethrough")
    }

    /// Add a run's italic/bold to the line's font. `CTFontCreateCopyWithSymbolicTraits`
    /// only ever adds here — the mask is the traits being asked for — so a run
    /// in a bold document font stays bold and merely gains its slant.
    static func styled(_ font: CTFont, style: TextStyle) -> CTFont {
        var traits: CTFontSymbolicTraits = []
        if style.contains(.italic) { traits.insert(.traitItalic) }
        if style.contains(.bold)   { traits.insert(.traitBold) }
        guard !traits.isEmpty else { return font }
        let size = CTFontGetSize(font)
        return CTFontCreateCopyWithSymbolicTraits(font, size, nil, traits, traits) ?? font
    }

    static func runColor(_ segment: TextSegment, base: CGColor, apply: Bool) -> CGColor {
        guard apply, let c = segment.color else { return base }
        return CGColor(red: CGFloat(c.r) / 255.0, green: CGFloat(c.g) / 255.0,
                       blue: CGFloat(c.b) / 255.0, alpha: 1)
    }

    /// The box Core Text lays `string` out in, at most `maxWidth` wide.
    public static func measure(_ string: NSAttributedString, maxWidth: CGFloat) -> CGSize {
        let framesetter = CTFramesetterCreateWithAttributedString(string)
        let constraint = CGSize(width: maxWidth, height: .greatestFiniteMagnitude)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(location: 0, length: 0), nil, constraint, nil)
        // Suggested sizes round down often enough to clip a descender or the
        // last glyph; a pixel each way costs nothing and a clipped glyph is
        // visible on a 12-metre screen.
        return CGSize(width: ceil(size.width) + 2, height: ceil(size.height) + 2)
    }

    /// How far above the bottom of a `size` box Core Text puts the LAST line's
    /// baseline: the distance `lineFrame` drops by so the baseline, not the
    /// box, lands on the position.
    ///
    /// Read off the frame Core Text lays out in exactly that box — not worked
    /// out from the font's descent and leading. The box is rounded up and
    /// padded (`measure`), and a metric-based drop ignored the padding: every
    /// cue sat about two pixels above its line guide, at any size (measured,
    /// 2026-09-10: 1.6 px at 640×268, 2.4 px at 2048×858). The last line,
    /// because a bottom-anchored `<Text>` that wraps rests its LAST line on
    /// the position.
    public static func baselineOffset(_ string: NSAttributedString, in size: CGSize) -> CGFloat {
        let framesetter = CTFramesetterCreateWithAttributedString(string)
        let path = CGPath(rect: CGRect(origin: .zero, size: size), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
        guard !lines.isEmpty else { return 0 }
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        // Line origins are bottom-up, from the bottom of the path.
        return origins[origins.count - 1].y
    }

    /// The frame one line is drawn in, top-down: measured with `font`, placed
    /// by `lineFrame`. `fill` is returned too, so a renderer draws exactly the
    /// string that was measured.
    public static func layout(_ line: DCPLinePosition, font: CTFont, color: CGColor,
                              pictureRect: CGRect,
                              safeAreaBottomFraction: Double) -> (frame: CGRect, fill: NSAttributedString) {
        let fill = attributed(line.segments, font: font, color: color,
                              alignment: line.alignment, applyRunColors: true)
        let measured = measure(fill, maxWidth: maxTextWidth(pictureRect: pictureRect))
        // Where the baseline actually is in the box this line is drawn in —
        // see `baselineOffset`.
        let frame = lineFrame(for: line, textSize: measured, pictureRect: pictureRect,
                              safeAreaBottomFraction: safeAreaBottomFraction,
                              baselineDrop: baselineOffset(fill, in: measured))
        return (frame, fill)
    }
}
