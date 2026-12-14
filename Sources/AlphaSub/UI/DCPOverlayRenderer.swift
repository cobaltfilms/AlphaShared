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
    static let referenceHeight: CGFloat = DCPLineLayout.referenceHeight
    /// SubtitleFrameCompositor.outerHPadding.
    static let horizontalMargin: CGFloat = DCPLineLayout.horizontalMargin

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
        // The arithmetic lives in `DCPLineLayout`, beside the measuring, so
        // the on-screen overlap check places a line exactly as it is drawn.
        DCPLineLayout.lineFrame(for: line, textSize: textSize, pictureRect: pictureRect,
                                safeAreaBottomFraction: safeAreaBottomFraction,
                                baselineDrop: baselineDrop)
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
        let fontSize = DCPLineLayout.drawnFontSize(dcpPoints: style.fontPoints,
                                                   pictureHeight: pictureRect.height)
        let bold = DCPLineLayout.rendererFont(size: fontSize, isBold: style.isBold)
        let effectWidth = max(0.75, CGFloat(style.effectWidth) * sf)

        // Core Graphics is bottom-up and the layout above is top-down, so each
        // box is converted as it is drawn (`height - maxY`). The context itself
        // is deliberately NOT flipped: Core Text lays glyphs out for a y-up
        // context, so flipping the CTM draws every glyph upside down — and
        // doing both, as this first did, mirrors the position as well and the
        // result reads as a 180° rotation.
        for line in drawable {
            // Measured and placed by `DCPLineLayout` — the same call the
            // on-screen overlap check makes, so it sees these boxes.
            let (frame, fill) = DCPLineLayout.layout(line, font: bold, color: style.fillColor,
                                                     pictureRect: pictureRect,
                                                     safeAreaBottomFraction: safeAreaBottomFraction)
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

    /// One line as styled runs — `DCPLineLayout.attributed`, which measuring
    /// uses too.
    private static func attributed(_ segments: [TextSegment], font: CTFont, color: CGColor,
                                   alignment: AlphaSubCore.TextAlignment,
                                   applyRunColors: Bool) -> NSAttributedString {
        DCPLineLayout.attributed(segments, font: font, color: color,
                                 alignment: alignment, applyRunColors: applyRunColors)
    }

    /// See `DCPLineLayout.baselineOffset`.
    static func baselineOffset(_ string: NSAttributedString, in size: CGSize) -> CGFloat {
        DCPLineLayout.baselineOffset(string, in: size)
    }

    private static func draw(_ string: NSAttributedString, in rect: CGRect, context: CGContext) {
        let framesetter = CTFramesetterCreateWithAttributedString(string)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(frame, context)
    }
}
