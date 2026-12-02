import AppKit
import CoreText
import CoreGraphics
import AlphaSubCore
import AlphaSubFormats

/// Renders a subtitle's styled overlay into a transparent `CGImage` sized to
/// the full video frame, for burning into output frames (e.g. Blackmagic
/// DeckLink SDI/HDMI output, or a future burn-in export).
///
/// This is the Core Text counterpart of the on-screen SwiftUI `SubtitleOverlayView`.
/// It reuses the same value types — `SubtitleAppearance`, `SubtitleDisplaySettings`,
/// `TextStyle`, and the pure positioning math in `PlayerMath` — so the burned
/// frame matches the preview. There is no UI/SwiftUI dependency, so it is fully
/// unit-testable.
///
/// Coordinate convention: all layout is computed top-down (y = 0 at the top of
/// the frame, matching the SwiftUI `VStack` model) and flipped to Core
/// Graphics' bottom-left origin only at draw time.
///
/// Sizing convention: `appearance.fontSize`, `borderWidth`, and the fixed
/// paddings are authored against a **1080-line reference frame** and scaled to
/// the output raster by `pixelSize.height / referenceFrameHeight`. This makes
/// the size *resolution-independent*: a font size of 42 keeps the same on-screen
/// proportion whether the source/output is 720p, 1080p or 4K — matching how
/// DaVinci Resolve treats font sizes as relative values, rather than locking the
/// number to absolute raster pixels. (Positioning is already percent-based.)
public enum SubtitleFrameCompositor {

    /// Reference frame height the authored sizes are relative to. A size of N
    /// means "N pixels tall on a 1080p frame", scaling proportionally elsewhere.
    static let referenceFrameHeight: CGFloat = 1080

    // Fixed paddings, in 1080-reference pixels — mirrors SubtitleOverlayView.
    private static let innerHPadding: CGFloat = 16
    private static let innerVPadding: CGFloat = 8
    private static let outerHPadding: CGFloat = 16
    private static let topSafePadding: CGFloat = 20
    private static let cornerRadius: CGFloat = 4
    /// Extra bottom offset per `lineShift` step — matches the 26 px in the preview.
    private static let lineShiftStep: CGFloat = 26

    /// Renders the overlay for one subtitle. Returns `nil` when the subtitle
    /// has no visible text or `pixelSize` is degenerate.
    ///
    /// `effectiveVertical/Horizontal/Alignment` are the resolved positions the
    /// caller obtains the same way the editor and exporters do (a cue's custom
    /// position when enabled, else the track default). `activeInsets` excludes
    /// baked-in letterbox/pillarbox bars.
    ///
    /// `videoNaturalSize` is the original video raster size in pixels. When it
    /// differs from `pixelSize` (e.g. rendering a high-DPI preview), `activeInsets`
    /// are interpreted in natural pixels and scaled to the output `pixelSize`.
    public static func renderOverlay(
        subtitle: Subtitle,
        effectiveVertical: VerticalPosition,
        effectiveHorizontal: HorizontalPosition,
        effectiveAlignment: AlphaSubCore.TextAlignment,
        appearance: SubtitleAppearance,
        display: SubtitleDisplaySettings,
        activeInsets: PlayerMath.ActivePictureInsets = .init(),
        pixelSize: CGSize,
        videoNaturalSize: CGSize? = nil,
        activePictureRect: CGRect? = nil
    ) -> CGImage? {
        let pw = Int(pixelSize.width.rounded())
        let ph = Int(pixelSize.height.rounded())
        guard pw > 1, ph > 1 else { return nil }

        // A DCP carries a position on EVERY <Text> element, and a projector
        // draws each line where its own element says — it does not stack a
        // cue's lines from one anchor. The asset that exposed this asks for
        // Vposition 27 and 20 on its two lines; collapsing them to the cue's
        // 23.5 (their average) puts both lines in a place neither asked for,
        // and closes the 7-point gap the author chose to about 6.
        //
        // Only DCP imports carry per-line positions, so every other format and
        // every older document takes the single-block path below unchanged.
        let resolved = DCPResolvedPosition(vertical: effectiveVertical,
                                           horizontal: effectiveHorizontal,
                                           alignment: effectiveAlignment)
        let lines = DCPLineResolver.lines(for: subtitle, cuePosition: resolved)
        if lines.count > 1 {
            return renderPerLine(lines, subtitle: subtitle, appearance: appearance,
                                 display: display, activeInsets: activeInsets,
                                 pixelSize: pixelSize, videoNaturalSize: videoNaturalSize,
                                 activePictureRect: activePictureRect)
        }

        // Resolution-independent scale: authored (1080-reference) sizes mapped to
        // the output raster height. A 42 px font is 42 px on a 1080 frame, 84 px
        // on a 2160 frame — the same on-screen proportion regardless of the
        // source or output resolution (Resolve-style relative sizing).
        let sf = max(pixelSize.height / referenceFrameHeight, 0.01)
        let innerH = innerHPadding * sf
        let innerV = innerVPadding * sf
        let outerH = outerHPadding * sf
        let topSafe = topSafePadding * sf
        let corner = cornerRadius * sf
        let lineStep = lineShiftStep * sf

        let textColor = NSColor(appearance.textColor).usingColorSpace(.sRGB) ?? .white
        let borderColor = NSColor(appearance.borderColor).usingColorSpace(.sRGB) ?? .black
        let useBorder = appearance.showBorder && appearance.borderWidth > 0
        let borderW = CGFloat(appearance.borderWidth) * sf

        let natSize = videoNaturalSize ?? pixelSize

        let fillString = makeAttributedString(subtitle: subtitle, alignment: effectiveAlignment,
                                              appearance: appearance, display: display,
                                              scaleFactor: sf, foreground: textColor,
                                              mode: .fill)
        guard fillString.length > 0 else { return nil }

        // String used for the external outline pass: a centered stroke of
        // `2 × borderW` drawn in the border colour. The subsequent fill pass
        // covers the inner half, so exactly `borderW` pixels remain visible
        // outside the glyph.
        let strokeString = useBorder
            ? makeAttributedString(subtitle: subtitle, alignment: effectiveAlignment,
                                   appearance: appearance, display: display,
                                   scaleFactor: sf, foreground: borderColor,
                                   mode: .centeredStroke(width: 2 * borderW))
            : nil

        // Active picture rect (top-down). When the caller supplies an explicit
        // rect (DeckLink output: the real picture area on the SDI raster, after
        // letterbox/pillarbox fitting + source bars), lay out within it directly
        // so subtitles never land on a bar. Otherwise derive it from the full
        // frame inset by the user-marked bars (in-app preview path).
        let active: CGRect
        if let activePictureRect, activePictureRect.width > 0, activePictureRect.height > 0 {
            active = activePictureRect
        } else {
            let full = CGRect(x: 0, y: 0, width: pixelSize.width, height: pixelSize.height)
            active = PlayerMath.activeRect(picture: full, insets: activeInsets, videoNaturalSize: natSize)
        }
        guard active.width > 0, active.height > 0 else { return nil }

        // Measure the text inside the available text width.
        let maxTextWidth = max(1, active.width - 2 * outerH - 2 * innerH)
        let bounds = fillString.boundingRect(
            with: CGSize(width: maxTextWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        let textWidth = ceil(bounds.width)
        let textHeight = ceil(bounds.height)

        let boxWidth = textWidth + 2 * innerH
        let boxHeight = textHeight + 2 * innerV
        let labelWidth = boxWidth + 2 * outerH   // outer padding is horizontal only
        let labelHeight = boxHeight

        let availableHeight = max(0, active.height - labelHeight)

        // How far the ink drops below the baseline, plus the box padding under
        // it. A DCP's Vposition is the BASELINE — easyDCP puts line 2 of the
        // reference asset at 20 % and its descender below that — while the
        // layout here works in label boxes. Without this the text sits a
        // descender-and-a-padding high.
        let descender = abs(NSFont(name: appearance.fontName, size: CGFloat(appearance.fontSize) * sf)?.descender
                            ?? NSFont.systemFont(ofSize: CGFloat(appearance.fontSize) * sf).descender)
        let baselineDrop = descender + innerV

        // Vertical: label top from the active-picture top (top-down).
        let topY = verticalTop(vertical: effectiveVertical,
                               activeHeight: active.height,
                               labelHeight: labelHeight,
                               availableHeight: availableHeight,
                               vPositionPercent: display.vPosition,
                               topSafe: topSafe, lineStep: lineStep,
                               baselineDrop: baselineDrop)

        // Horizontal: label left from the active-picture left (top-down).
        let leftX = horizontalLeft(horizontal: effectiveHorizontal,
                                   alignment: effectiveAlignment,
                                   activeWidth: active.width,
                                   labelWidth: labelWidth,
                                   inkInset: outerH + innerH,
                                   hPositionPercent: display.hPosition)

        // Box origin in top-down picture coordinates (skip the outer padding).
        let boxLeft = active.minX + leftX + outerH
        let boxTop = active.minY + topY

        // Pixel-exact bitmap context (bottom-left origin), so top-down y is
        // converted as `ph - (top + height)`. Core Text draws upright glyphs in
        // this orientation. A CGContext avoids the Retina point-doubling of
        // NSImage and the flip ambiguity of NSStringDrawing.
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let cg = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8,
                                 bytesPerRow: 0, space: cs,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        cg.setShouldAntialias(true)
        cg.setShouldSmoothFonts(true)

        // Background box.
        if appearance.showBackground && appearance.backgroundOpacity > 0 {
            let boxBottomCG = CGFloat(ph) - (boxTop + boxHeight)
            let boxRect = CGRect(x: boxLeft, y: boxBottomCG, width: boxWidth, height: boxHeight)
            let bg = (NSColor(appearance.backgroundColor).usingColorSpace(.sRGB) ?? .black)
                .withAlphaComponent(CGFloat(appearance.backgroundOpacity))
            cg.addPath(CGPath(roundedRect: boxRect, cornerWidth: corner,
                              cornerHeight: corner, transform: nil))
            cg.setFillColor(bg.cgColor)
            cg.fillPath()
        }

        // Text laid out top-down within its rect via Core Text.
        let textBottomCG = CGFloat(ph) - (boxTop + boxHeight) + innerV
        let textRect = CGRect(x: boxLeft + innerH, y: textBottomCG,
                              width: textWidth, height: textHeight)
        cg.textMatrix = .identity

        // Core Text can silently DROP a line when the frame is a hair shorter
        // than its own line-height computation — which differs from
        // `boundingRect` (NSStringDrawing) for some fonts (Verdana at certain
        // sizes rendered nothing at all; issue #29). Draw into a rect with
        // generous extra height extending DOWNWARD: Core Text anchors the first
        // line to the top of the frame, so the visible text position is
        // unchanged while no line is ever clipped.
        let drawRect = CGRect(x: textRect.minX,
                              y: textRect.minY - textHeight,
                              width: textRect.width,
                              height: textRect.height + textHeight)

        func draw(_ string: NSAttributedString, at rect: CGRect) {
            let fs = CTFramesetterCreateWithAttributedString(string as CFAttributedString)
            let frame = CTFramesetterCreateFrame(fs, CFRangeMake(0, 0), CGPath(rect: rect, transform: nil), nil)
            CTFrameDraw(frame, cg)
        }



        // Border / outline — a real external stroke rather than the old
        // fake "8 shadow copies" approach.
        //
        // For a soft glow we keep the previous `CGContext` shadow path so the
        // blur radius is honoured.
        if useBorder && borderW > 0 && appearance.borderBlur {
            cg.saveGState()
            cg.setShadow(offset: .zero, blur: borderW, color: borderColor.cgColor)
            draw(fillString, at: drawRect)
            cg.restoreGState()
        }

        // External hard outline: a centered stroke of `2 × borderW` drawn in
        // the border colour, then the glyphs are filled in the text colour on
        // top. The fill covers the inner half of the stroke, so the visible
        // outline is exactly `borderW` pixels around the glyph and the glyph
        // fill is not eroded.
        if useBorder && borderW > 0 && !appearance.borderBlur,
           let strokeString = strokeString {
            draw(strokeString, at: drawRect)
        }

        // Fill the glyphs in the text colour.
        draw(fillString, at: drawRect)

        return cg.makeImage()
    }

    // MARK: - Attributed string

    private enum StrokeMode {
        case fill
        case centeredStroke(width: CGFloat)
    }

    private static func makeAttributedString(
        subtitle: Subtitle,
        alignment: AlphaSubCore.TextAlignment,
        appearance: SubtitleAppearance,
        display: SubtitleDisplaySettings,
        scaleFactor: CGFloat,
        foreground: NSColor,
        mode: StrokeMode
    ) -> NSAttributedString {
        let fontSize = CGFloat(appearance.fontSize) * scaleFactor
        let isStroke: Bool
        let strokeWidth: CGFloat
        switch mode {
        case .fill:
            isStroke = false
            strokeWidth = 0
        case .centeredStroke(let width):
            isStroke = true
            // We draw in the border colour so stroke and fill are both the
            // outline colour; a separate fill pass in the text colour follows.
            //
            // `.strokeWidth` is a PERCENTAGE of the font's point size, not a
            // width in points. Handing it a pixel width made the outline grow
            // with the SQUARE of the render scale: the viewer supersamples far
            // above the 1080 reference and drew a fat outline, while a
            // 1920×1080 PNG export drew a thin one from the very same setting
            // (#73). Convert the wanted pixel width into that percentage so the
            // outline stays the same proportion of the glyph at every raster
            // size — and so `borderWidth` means the pixels it says it does on a
            // 1080 frame.
            strokeWidth = fontSize > 0 ? width / fontSize * 100 : 0
        }

        let para = NSMutableParagraphStyle()
        switch alignment {
        case .left, .start: para.alignment = .left
        case .right, .end:  para.alignment = .right
        default:            para.alignment = .center
        }
        // Mirror the preview's lineSpacing( lineSpacing * 0.4 * scaleFactor ).
        para.lineSpacing = CGFloat(display.lineSpacing) * 0.4 * scaleFactor

        let result = NSMutableAttributedString()
        var firstBlock = true
        let blocks = subtitle.textBlocks.isEmpty
            ? [TextBlock(plainText: subtitle.plainText)]
            : subtitle.textBlocks
        for block in blocks {
            if !firstBlock { result.append(NSAttributedString(string: "\n")) }
            firstBlock = false
            let segments = block.segments.isEmpty
                ? [TextSegment(text: block.plainText, style: [])]
                : block.segments
            for seg in segments where !seg.text.isEmpty {
                var segStyle = seg.style
                if appearance.isBold { segStyle.insert(.bold) }
                let font = styledFont(name: appearance.fontName, size: fontSize, style: segStyle)
                // Per-segment colour applies to the fill pass only; the stroke
                // (outline) pass keeps the border colour for every segment.
                let segForeground: NSColor
                if case .fill = mode, let c = seg.color {
                    segForeground = NSColor(srgbRed: CGFloat(c.r) / 255.0,
                                            green: CGFloat(c.g) / 255.0,
                                            blue: CGFloat(c.b) / 255.0,
                                            alpha: 1)
                } else {
                    segForeground = foreground
                }
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: segForeground,
                    .paragraphStyle: para,
                ]
                if isStroke {
                    attrs[.strokeColor] = foreground
                    attrs[.strokeWidth] = strokeWidth
                }
                if seg.style.contains(.underline) {
                    attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                if seg.style.contains(.strikethrough) {
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                result.append(NSAttributedString(string: seg.text, attributes: attrs))
            }
        }
        return result
    }

    /// Builds the font with italic/bold symbolic traits applied. Uses
    /// `NSFontDescriptor` (not `NSFontManager`) so it is safe off the main thread.
    /// `NSFont(descriptor:size:)` may return `nil` for invalid names or traits;
    /// this method always returns a usable font so callers never insert `nil`
    /// into an attributes dictionary.
    private static func styledFont(name: String, size: CGFloat, style: TextStyle) -> NSFont {
        var traits: NSFontDescriptor.SymbolicTraits = []
        if style.contains(.italic) { traits.insert(.italic) }
        if style.contains(.bold)   { traits.insert(.bold) }
        let base = NSFontDescriptor(fontAttributes: [.name: name, .size: size])
        let desc = traits.isEmpty ? base : base.withSymbolicTraits(traits)
        if let font = NSFont(descriptor: desc, size: size) { return font }

        // Fallback to a guaranteed system font; apply traits if possible.
        let system = NSFont.systemFont(ofSize: size)
        guard !style.isEmpty else { return system }
        let manager = NSFontManager.shared
        if style.contains(.italic) && style.contains(.bold) {
            return manager.convert(system, toHaveTrait: [.boldFontMask, .italicFontMask])
        } else if style.contains(.bold) {
            return manager.convert(system, toHaveTrait: .boldFontMask)
        } else if style.contains(.italic) {
            return manager.convert(system, toHaveTrait: .italicFontMask)
        }
        return system
    }

    // MARK: - Layout helpers (mirror SubtitleOverlayView)

    /// Where the label's top edge goes, measured from the active picture's top.
    ///
    /// Delegates to `DCPOverlayGeometry.verticalPlacement`, the same rule the
    /// AlphaDCP overlay uses, so the two apps and the SDI burn-in put a cue in
    /// one place rather than three.
    ///
    /// It changes exactly one case, and it is the one that matters for a DCP.
    /// `.percentage` used to put the label's TOP at p % of the height left
    /// over after the text; the DCP convention anchors to the BOTTOM at or
    /// below 50 % and puts the text's BOTTOM at p % up from the bottom edge
    /// — which is how a projector places `Valign="bottom" Vposition="23.5"`.
    /// The two differ by the height of the text itself, so a two-line cue sat
    /// visibly low. Every other case maps to the same arithmetic it already
    /// had: the pixel constants (20 top-safe, 26 per line shift) are the same
    /// numbers expressed as fractions of the 1080-line reference.
    private static func verticalTop(
        vertical: VerticalPosition,
        activeHeight: CGFloat,
        labelHeight: CGFloat,
        availableHeight: CGFloat,
        vPositionPercent: Double,
        topSafe: CGFloat,
        lineStep: CGFloat,
        baselineDrop: CGFloat = 0
    ) -> CGFloat {
        let placement = DCPOverlayGeometry.verticalPlacement(
            vertical, safeAreaBottomFraction: vPositionPercent / 100)
        let top: CGFloat
        switch placement.anchor {
        case .top:
            top = activeHeight * CGFloat(placement.insetFraction)
        case .center:
            top = availableHeight / 2
        case .bottom:
            // Every bottom-anchored position is a baseline — see the note in
            // DCPOverlayRenderer.lineFrame. One rule, so the track's default
            // V pos, a cue's own percentage and the viewer's line guides all
            // mean the same thing by "2 %".
            top = activeHeight - labelHeight - activeHeight * CGFloat(placement.insetFraction)
                + baselineDrop
        }
        // Never off the picture: a row index or a percentage from a malformed
        // package can ask for anything.
        return min(max(top, 0), availableHeight)
    }

    /// Where the label's left edge goes, measured from the active picture's
    /// left edge.
    ///
    /// `alignment` was accepted here and never read — and it is the half of the
    /// pair that says WHAT the percentage positions. `HorizontalPosition
    /// .percentage` is a point on the screen, left-origin; the alignment says
    /// whether the text's left edge, centre or right edge belongs there. A DCP
    /// cue with `Halign="left" Hposition="5.0"` arrives as `.percentage(5)`
    /// plus `.left` and means "left edge at 5 % of the picture".
    ///
    /// The percentage is also of the ACTIVE WIDTH, not of the width left over
    /// after the text — the old form put a 5 % cue at 5 % of the free space,
    /// which drifts with the length of the line and disagreed with both
    /// easyDCP and AlphaDCP.
    ///
    /// `inkInset` is the distance from the value returned here to the first
    /// GLYPH — the outer padding plus the box's inner padding, both of which
    /// the caller adds before the text. Subtracting it is what puts the
    /// letters on the mark rather than the invisible margin around them.
    ///
    /// It positions the glyphs, not the background box, and that is the right
    /// choice for the case this has to match: a DCP declares no background,
    /// and a projector puts the first letter at Hposition. With a box turned
    /// on its left edge sits one inner padding further left, which is what a
    /// box is for.
    private static func horizontalLeft(
        horizontal: HorizontalPosition,
        alignment: AlphaSubCore.TextAlignment,
        activeWidth: CGFloat,
        labelWidth: CGFloat,
        inkInset: CGFloat,
        hPositionPercent: Double
    ) -> CGFloat {
        let placement = DCPOverlayGeometry.horizontalPlacement(horizontal, alignment: alignment)
        let x: CGFloat
        switch placement.anchor {
        case .leading:
            x = activeWidth * CGFloat(placement.insetFraction) - inkInset
        case .trailing:
            x = activeWidth * CGFloat(1 - placement.insetFraction) - labelWidth + inkInset
        case .center:
            // The global H-Pos control is a preference about where centred
            // subtitles sit; it must not fight a position the cue states for
            // itself, so it applies only when the cue has none.
            let slider: CGFloat
            if case .percentage = horizontal {
                slider = 0
            } else {
                slider = PlayerMath.centeredPercentOffset(
                    percent: hPositionPercent + 50,
                    available: max(0, activeWidth - labelWidth))
            }
            x = activeWidth * CGFloat(0.5 + placement.centreOffsetFraction)
                - labelWidth / 2 + slider
        }
        // Keep it on the picture: a malformed package can ask for anything, and
        // a subtitle drawn off the edge is worse than one nudged inside it.
        return min(max(x, 0), max(0, activeWidth - labelWidth))
    }

    // MARK: - Per-line DCP layout

    /// Draw each line at its own position and composite them into one image.
    ///
    /// Each line goes through the ordinary single-block path — same
    /// measurement, same padding, same outline — so the two routes cannot
    /// drift apart. Only the assembly is new.
    private static func renderPerLine(
        _ lines: [DCPLinePosition],
        subtitle: Subtitle,
        appearance: SubtitleAppearance,
        display: SubtitleDisplaySettings,
        activeInsets: PlayerMath.ActivePictureInsets,
        pixelSize: CGSize,
        videoNaturalSize: CGSize?,
        activePictureRect: CGRect?
    ) -> CGImage? {
        let pw = Int(pixelSize.width.rounded())
        let ph = Int(pixelSize.height.rounded())
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        var drewSomething = false
        for line in lines {
            // One cue per line, its own position promoted to the cue level, so
            // the recursive call takes the single-block path.
            //
            // Carry the SEGMENTS, not `line.text` — that property drops the
            // styling by design (it exists for measuring and emptiness checks).
            // Building the block from it made every per-line-positioned cue
            // render unstyled, so a word set in italics inside a two-line DCP
            // cue lost its italics in the preview while the same word in a
            // one-line cue kept them: the per-line path is taken only when a
            // line carries its own Vposition, which is every DCP import.
            var block = TextBlock(segments: line.segments)
            block.verticalPosition = nil
            block.horizontalPosition = nil
            var single = subtitle
            single.textBlocks = [block]

            guard let image = renderOverlay(
                subtitle: single,
                effectiveVertical: line.vertical,
                effectiveHorizontal: line.horizontal,
                effectiveAlignment: line.alignment,
                appearance: appearance,
                display: display,
                activeInsets: activeInsets,
                pixelSize: pixelSize,
                videoNaturalSize: videoNaturalSize,
                activePictureRect: activePictureRect)
            else { continue }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(pw), height: CGFloat(ph)))
            drewSomething = true
        }
        return drewSomething ? ctx.makeImage() : nil
    }

}
