import Foundation
import CoreGraphics
import CoreText
import AlphaSubCore
import AlphaSubFormats

// Burning DCP subtitles into a frame.
//
// The on-screen overlay is SwiftUI, which can only be built on the main actor
// — useless for SDI output, where every frame is composed on a private queue at
// frame rate. This draws the same layout with Core Text into a CGImage, off
// main, from the same pure geometry (`DCPOverlayGeometry`, `DCPLineResolver`)
// the on-screen overlay uses. The rules therefore cannot drift between what the
// operator sees in the app and what leaves the card; only the drawing does.
//
// Two DCP specifics that are easy to get wrong, and both look deliberate when
// wrong:
//
//   * A font size is POINTS against a virtual 792-point screen, not pixels of
//     the raster. Treating 42 as pixels on a 1080-line output renders ~27 %
//     small, which reads as a style choice rather than a bug.
//   * Position is PER LINE. ST 428-7 carries Vposition on every <Text>, and a
//     projector draws each line where it says — it does not stack a cue's
//     lines from one anchor.

/// Appearance for burned-in DCP subtitles, in the terms the renderer needs.
///
/// Plain values rather than the authoring app's style type: the renderer lives
/// in shared code, and a renderer that insists on one app's model cannot be
/// shared.
public struct DCPOverlayStyle: Equatable {
    /// DCP font size in points against the 792-point virtual screen.
    public var fontPoints: Double
    public var isBold: Bool
    public var fillColor: CGColor
    public var effectColor: CGColor
    /// Outline width (or shadow radius) authored against a 1080-line picture.
    public var effectWidth: Double
    /// Soft drop shadow instead of an outline.
    public var useShadow: Bool

    public init(fontPoints: Double = 42,
                isBold: Bool = false,
                fillColor: CGColor = CGColor(red: 1, green: 1, blue: 1, alpha: 1),
                effectColor: CGColor = CGColor(red: 0, green: 0, blue: 0, alpha: 1),
                effectWidth: Double = 1.5,
                useShadow: Bool = false) {
        self.fontPoints = fontPoints
        self.isBold = isBold
        self.fillColor = fillColor
        self.effectColor = effectColor
        self.effectWidth = effectWidth
        self.useShadow = useShadow
    }
}

public enum DCPOverlayRenderer {

    /// Font paddings are authored against a 1080-line reference, matching
    /// SubtitleFrameCompositor. The font size is not — see `fontPixelSize`.
    static let referenceHeight: CGFloat = 1080
    /// SubtitleFrameCompositor.outerHPadding.
    static let horizontalMargin: CGFloat = 16

    /// Where one line's text box lands, in TOP-DOWN canvas coordinates.
    ///
    /// Separated from the drawing so the placement can be tested without a
    /// bitmap: given a picture rect and a measured text size, this is the
    /// whole of what "Vposition 86, Halign left, Hposition 5" means.
    /// - Parameter baselineDrop: how far the ink falls BELOW the baseline in
    ///   the measured box — the font's descent, plus whatever leading the
    ///   layout put under it. A DCP's `Vposition` is the BASELINE, not the
    ///   bottom of a text box: CST-RT-028 §5.7 states every position as a
    ///   "ligne de base", and its glossary defines that as "la ligne sur
    ///   laquelle les lettres reposent et au-dessous de laquelle s'étendent les
    ///   descendantes". Subtracting the whole box height instead put the box's
    ///   BOTTOM on the position, which hangs the descenders of g, p and y at
    ///   the line and lifts the baseline a descent-and-a-leading above it.
    ///   AlphaSUB's compositor has always applied this (verified against an
    ///   easyDCP reference asset); this renderer — which the SDI burn-in uses,
    ///   and now the AlphaDCP player — did not, so the two apps disagreed on
    ///   screen about where the same cue belongs.
    public static func lineFrame(for line: DCPLinePosition,
                                 textSize: CGSize,
                                 pictureRect: CGRect,
                                 safeAreaBottomFraction: Double = 0.08,
                                 baselineDrop: CGFloat = 0) -> CGRect {
        let sf = max(pictureRect.height / referenceHeight, 0.01)
        let hPad = horizontalMargin * sf

        let vertical = DCPOverlayGeometry.verticalPlacement(
            line.vertical, safeAreaBottomFraction: safeAreaBottomFraction)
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

    /// Draws the given lines into a transparent image of `canvasSize`, or nil
    /// when there is nothing to draw.
    ///
    /// `pictureRect` is where the picture sits on that canvas, top-down —
    /// subtitle percentages are measured against the picture a projector maps,
    /// never against the whole raster, so a pillarboxed flat picture inside a
    /// 2K container does not shift every cue sideways.
    public static func render(lines: [DCPLinePosition],
                              style: DCPOverlayStyle,
                              canvasSize: CGSize,
                              pictureRect: CGRect,
                              safeAreaBottomFraction: Double = 0.08) -> CGImage? {
        let drawable = lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !drawable.isEmpty,
              canvasSize.width >= 1, canvasSize.height >= 1,
              pictureRect.height > 0, pictureRect.width > 0 else { return nil }

        let width = Int(canvasSize.width.rounded())
        let height = Int(canvasSize.height.rounded())
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                        | CGBitmapInfo.byteOrder32Little.rawValue) else {
            return nil
        }

        let sf = max(pictureRect.height / referenceHeight, 0.01)
        let fontSize = max(9, DCPOverlayGeometry.fontPixelSize(dcpPoints: style.fontPoints,
                                                               pictureHeight: pictureRect.height))
        let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let bold = style.isBold
            ? CTFontCreateCopyWithSymbolicTraits(font, fontSize, nil, .traitBold, .traitBold) ?? font
            : font
        let effectWidth = max(0.75, CGFloat(style.effectWidth) * sf)
        let maxWidth = max(1, pictureRect.width - 2 * horizontalMargin * sf)

        // Core Graphics is bottom-up and the layout above is top-down, so each
        // box is converted as it is drawn (`height - maxY`). The context itself
        // is deliberately NOT flipped: Core Text lays glyphs out for a y-up
        // context, so flipping the CTM draws every glyph upside down — and
        // doing both, as this first did, mirrors the position as well and the
        // result reads as a 180° rotation.
        for line in drawable {
            let fill = attributed(line.segments, font: bold, color: style.fillColor,
                                  alignment: line.alignment, applyRunColors: true)
            let measured = measure(fill, maxWidth: maxWidth)
            // Where the baseline actually is in the box this line is drawn in —
            // see `baselineOffset`.
            let frame = lineFrame(for: line, textSize: measured, pictureRect: pictureRect,
                                  safeAreaBottomFraction: safeAreaBottomFraction,
                                  baselineDrop: baselineOffset(fill, in: measured))
            // Top-down layout → bottom-up canvas.
            let box = CGRect(x: frame.minX,
                             y: CGFloat(height) - frame.maxY,
                             width: frame.width, height: frame.height)

            if style.useShadow {
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: -effectWidth),
                                  blur: effectWidth * 2, color: style.effectColor)
                draw(fill, in: box, context: context)
                context.restoreGState()
            } else {
                // Eight offset copies under the fill: cheap, crisp at any
                // scale, and legible over any picture — the same outline the
                // on-screen overlay draws.
                // The outline is drawn in the effect colour for every run —
                // a per-run text colour must not become a per-run outline.
                let outline = attributed(line.segments, font: bold, color: style.effectColor,
                                         alignment: line.alignment, applyRunColors: false)
                for i in 0..<8 {
                    let angle = Double(i) * .pi / 4
                    draw(outline,
                         in: box.offsetBy(dx: effectWidth * CGFloat(cos(angle)),
                                          dy: -effectWidth * CGFloat(sin(angle))),
                         context: context)
                }
                draw(fill, in: box, context: context)
            }
        }

        return context.makeImage()
    }

    // MARK: Text

    /// Build one line as styled runs.
    ///
    /// `font` is the line's base font, already carrying the appearance's
    /// document-wide weight; each run adds its own italic/bold on top, which is
    /// how a DCP that italicises a single word inside a `<Text>` renders. Run
    /// colours apply to the fill pass only — see the call site.
    private static func attributed(_ segments: [TextSegment], font: CTFont, color: CGColor,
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
                .font: styled(font, style: segment.style),
                .foregroundColor: runColor(segment, base: color, apply: applyRunColors),
                .paragraphStyle: paragraph,
            ]
            if segment.style.contains(.underline) {
                attrs[.underlineStyle] = 1
            }
            if segment.style.contains(.strikethrough) {
                attrs[.strikethroughStyle] = 1
            }
            result.append(NSAttributedString(string: segment.text, attributes: attrs))
        }
        return result
    }

    /// Add a run's italic/bold to the line's font. `CTFontCreateCopyWithSymbolicTraits`
    /// only ever adds here — the mask is the traits being asked for — so a run
    /// in a bold document font stays bold and merely gains its slant.
    private static func styled(_ font: CTFont, style: TextStyle) -> CTFont {
        var traits: CTFontSymbolicTraits = []
        if style.contains(.italic) { traits.insert(.traitItalic) }
        if style.contains(.bold)   { traits.insert(.traitBold) }
        guard !traits.isEmpty else { return font }
        let size = CTFontGetSize(font)
        return CTFontCreateCopyWithSymbolicTraits(font, size, nil, traits, traits) ?? font
    }

    private static func runColor(_ segment: TextSegment, base: CGColor, apply: Bool) -> CGColor {
        guard apply, let c = segment.color else { return base }
        return CGColor(red: CGFloat(c.r) / 255.0, green: CGFloat(c.g) / 255.0,
                       blue: CGFloat(c.b) / 255.0, alpha: 1)
    }

    private static func measure(_ string: NSAttributedString, maxWidth: CGFloat) -> CGSize {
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
    static func baselineOffset(_ string: NSAttributedString, in size: CGSize) -> CGFloat {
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

    private static func draw(_ string: NSAttributedString, in rect: CGRect, context: CGContext) {
        let framesetter = CTFramesetterCreateWithAttributedString(string)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(frame, context)
    }
}
