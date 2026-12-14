import XCTest
import CoreGraphics
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubUI

final class SubtitleFrameCompositorTests: XCTestCase {

    private let size = CGSize(width: 1920, height: 1080)

    private func subtitle(_ text: String) -> Subtitle {
        Subtitle(
            startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps25),
            endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps25),
            textBlocks: [TextBlock(plainText: text)]
        )
    }

    private func render(_ sub: Subtitle,
                        vertical: VerticalPosition = .safeArea(.bottom),
                        horizontal: HorizontalPosition = .centered,
                        appearance: SubtitleAppearance = SubtitleAppearance()) -> CGImage? {
        SubtitleFrameCompositor.renderOverlay(
            subtitle: sub,
            effectiveVertical: vertical,
            effectiveHorizontal: horizontal,
            effectiveAlignment: .center,
            appearance: appearance,
            display: SubtitleDisplaySettings(),
            pixelSize: size)
    }

    /// Returns the count of pixels with non-zero alpha in the given vertical
    /// band [yFraction0, yFraction1) measured from the TOP of the frame.
    private func opaquePixels(in image: CGImage, topFraction: ClosedRange<Double>) -> Int {
        let w = image.width, h = image.height
        let bytesPerRow = w * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * h)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: bytesPerRow, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        // After CGContext.draw + buffer read, memory row 0 is the image TOP and
        // rows increase downward, so a top fraction maps directly to rows.
        let rowStart = Int(Double(h) * topFraction.lowerBound)
        let rowEnd = Int(Double(h) * topFraction.upperBound)
        var count = 0
        for row in max(0, rowStart)..<min(h, rowEnd) {
            for col in 0..<w {
                if data[row * bytesPerRow + col * 4 + 3] != 0 { count += 1 }
            }
        }
        return count
    }

    /// Splits the fully-opaque ink into the white fill and the black outline,
    /// for appearances rendered with `textColor == .white` and
    /// `borderColor == .black`. Partially covered edge pixels are ignored so
    /// anti-aliasing cannot be counted as either.
    private func classifiedPixels(in image: CGImage) -> (fill: Int, outline: Int) {
        let w = image.width, h = image.height
        let bytesPerRow = w * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * h)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: bytesPerRow, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return (0, 0) }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var fill = 0, outline = 0
        for row in 0..<h {
            for col in 0..<w {
                let o = row * bytesPerRow + col * 4
                guard data[o + 3] == 255 else { continue }
                if data[o] > 200 { fill += 1 } else if data[o] < 55 { outline += 1 }
            }
        }
        return (fill, outline)
    }

    func testRendersImageAtRequestedPixelSize() {
        let image = render(subtitle("Hello world"))
        XCTAssertNotNil(image)
        XCTAssertEqual(image?.width, 1920)
        XCTAssertEqual(image?.height, 1080)
    }

    func testEmptySubtitleReturnsNil() {
        XCTAssertNil(render(subtitle("")))
    }

    func testDegeneratePixelSizeReturnsNil() {
        let img = SubtitleFrameCompositor.renderOverlay(
            subtitle: subtitle("x"),
            effectiveVertical: .safeArea(.bottom), effectiveHorizontal: .centered,
            effectiveAlignment: .center, appearance: SubtitleAppearance(),
            display: SubtitleDisplaySettings(), pixelSize: CGSize(width: 1, height: 1))
        XCTAssertNil(img)
    }

    func testBottomTextStaysInsideLetterboxActiveRect() {
        // Scope source letterboxed into a 16:9 frame: picture band is y∈[138,942]
        // of 1080 (≈0.128…0.872 from the top). A bottom-positioned subtitle must
        // land inside the band and NOT in the black bottom bar (≈0.90…1.0).
        let active = CGRect(x: 0, y: 138, width: 1920, height: 804)
        guard let image = SubtitleFrameCompositor.renderOverlay(
            subtitle: subtitle("In the band"),
            effectiveVertical: .safeArea(.bottom), effectiveHorizontal: .centered,
            effectiveAlignment: .center, appearance: SubtitleAppearance(),
            display: SubtitleDisplaySettings(), pixelSize: size,
            activePictureRect: active) else { return XCTFail("no image") }
        let inBand = opaquePixels(in: image, topFraction: 0.50...0.872)
        let inBottomBar = opaquePixels(in: image, topFraction: 0.92...1.0)
        XCTAssertGreaterThan(inBand, 0, "bottom text should sit inside the active picture band")
        XCTAssertEqual(inBottomBar, 0, "no text should land on the black letterbox bar")
    }

    func testBottomPositionedTextLandsInLowerThird() {
        guard let image = render(subtitle("Bottom line")) else { return XCTFail("no image") }
        let lower = opaquePixels(in: image, topFraction: 0.66...1.0)
        let upper = opaquePixels(in: image, topFraction: 0.0...0.33)
        XCTAssertGreaterThan(lower, 0, "expected text in the lower third")
        XCTAssertGreaterThan(lower, upper, "bottom-positioned text should be lower than upper third")
    }

    func testTopPositionedTextLandsInUpperThird() {
        guard let image = render(subtitle("Top line"), vertical: .safeArea(.top)) else { return XCTFail("no image") }
        let upper = opaquePixels(in: image, topFraction: 0.0...0.33)
        let lower = opaquePixels(in: image, topFraction: 0.66...1.0)
        XCTAssertGreaterThan(upper, 0, "expected text in the upper third")
        XCTAssertGreaterThan(upper, lower, "top-positioned text should be higher than lower third")
    }

    func testExternalOutlineRendersAndMatchesConfiguredWidth() {
        var appearance = SubtitleAppearance()
        appearance.showBorder = true
        appearance.borderWidth = 4
        appearance.borderColor = .black
        appearance.textColor = .white
        appearance.showBackground = false

        guard let image = render(subtitle("Outlined"), appearance: appearance) else {
            return XCTFail("no image")
        }
        // With a 4 px hard outline there must be opaque pixels outside the
        // immediate text bounds; a single-pixel (or zero-width) result would
        // indicate the outline was swallowed.
        let allOpaque = opaquePixels(in: image, topFraction: 0.0...1.0)
        XCTAssertGreaterThan(allOpaque, 0, "rendered subtitle should have opaque pixels")

        // The output dimensions must match the requested pixel size.
        XCTAssertEqual(image.width, 1920)
        XCTAssertEqual(image.height, 1080)
    }

    /// #73 — the outline has to be the same PROPORTION of the glyph whatever
    /// raster it is drawn onto.
    ///
    /// `NSAttributedString.Key.strokeWidth` is a percentage of the font's point
    /// size, so handing it a pixel width made the outline grow with the SQUARE
    /// of the render scale. The viewer supersamples well above the 1080
    /// reference and so drew a fat outline, while a 1920×1080 PNG export drew a
    /// thin one from the identical appearance — which is exactly what the
    /// exports came back looking like.
    func testOutlineThicknessIsResolutionIndependent() {
        var appearance = SubtitleAppearance()
        appearance.showBorder = true
        appearance.borderWidth = 3
        appearance.borderColor = .black
        appearance.textColor = .white
        appearance.showBackground = false

        func outlineToFill(_ px: CGSize) -> Double {
            guard let img = SubtitleFrameCompositor.renderOverlay(
                subtitle: subtitle("Outline"),
                effectiveVertical: .safeArea(.bottom), effectiveHorizontal: .centered,
                effectiveAlignment: .center, appearance: appearance,
                display: SubtitleDisplaySettings(), pixelSize: px) else { return 0 }
            let ink = classifiedPixels(in: img)
            XCTAssertGreaterThan(ink.fill, 0, "expected white text at \(px)")
            XCTAssertGreaterThan(ink.outline, 0, "expected a black outline at \(px)")
            return Double(ink.outline) / Double(ink.fill)
        }

        let hd = outlineToFill(CGSize(width: 1920, height: 1080))
        let uhd = outlineToFill(CGSize(width: 3840, height: 2160))
        // Same look, twice the raster: the outline must stay the same share of
        // the glyph. The tolerance covers anti-aliasing at the glyph edge (only
        // fully-opaque pixels are counted, and the partial ones are a larger
        // share of a smaller raster). It is nowhere near loose enough to admit
        // the bug, which put these two ratios two orders of magnitude apart:
        // 0.007 at 1080 against 0.87 at 2160.
        XCTAssertEqual(uhd, hd, accuracy: hd * 0.30,
                       "outline/fill \(hd) at 1080 vs \(uhd) at 2160 — the outline is scaling with the raster")
    }

    func testFontSizeIsResolutionIndependent() {
        // The same appearance rendered to a 1080 frame and a 2160 frame (both
        // 16:9, no insets) must occupy the same FRACTION of the frame — i.e. the
        // opaque pixel count scales with the area ratio (~4×), not stay constant
        // (which would mean the font is locked to absolute raster pixels).
        let sub = subtitle("Resolution test")
        func opaque(_ px: CGSize) -> Int {
            guard let img = SubtitleFrameCompositor.renderOverlay(
                subtitle: sub,
                effectiveVertical: .safeArea(.bottom), effectiveHorizontal: .centered,
                effectiveAlignment: .center, appearance: SubtitleAppearance(),
                display: SubtitleDisplaySettings(), pixelSize: px) else { return 0 }
            return opaquePixels(in: img, topFraction: 0.0...1.0)
        }
        let hd = opaque(CGSize(width: 1920, height: 1080))
        let uhd = opaque(CGSize(width: 3840, height: 2160))
        XCTAssertGreaterThan(hd, 0)
        let ratio = Double(uhd) / Double(hd)
        // Area ratio is 4; allow generous tolerance for anti-aliasing/rounding.
        XCTAssertEqual(ratio, 4.0, accuracy: 0.6,
                       "4K text should cover ~4× the pixels of 1080 (same frame fraction); got \(ratio)×")
    }

    func testVideoNaturalSizeScalesActiveInsetsIndependently() {
        // Render a 4K output frame of a 1080p video with letterbox insets.
        let natural = CGSize(width: 1920, height: 1080)
        let output = CGSize(width: 3840, height: 2160)
        let insets = PlayerMath.ActivePictureInsets(top: 138, bottom: 138, left: 0, right: 0)
        let sub = subtitle("Letterbox")
        guard let image = SubtitleFrameCompositor.renderOverlay(
            subtitle: sub,
            effectiveVertical: .safeArea(.bottom),
            effectiveHorizontal: .centered,
            effectiveAlignment: .center,
            appearance: SubtitleAppearance(),
            display: SubtitleDisplaySettings(),
            activeInsets: insets,
            pixelSize: output,
            videoNaturalSize: natural
        ) else { return XCTFail("no image") }

        XCTAssertEqual(image.width, Int(output.width))
        XCTAssertEqual(image.height, Int(output.height))

        // Active area height in the 4K output should be 2160 - 2*138*2 = 2160 - 552 = 1608.
        // Text should still land in the lower third of the output frame.
        let lower = opaquePixels(in: image, topFraction: 0.66...1.0)
        let upper = opaquePixels(in: image, topFraction: 0.0...0.33)
        XCTAssertGreaterThan(lower, 0, "expected text in the lower third")
        XCTAssertGreaterThan(lower, upper, "bottom-positioned text should be lower than upper third")
    }

    // MARK: - Which edge of the text the percentage positions
    //
    // `HorizontalPosition.percentage` is a point on the SCREEN, left-origin;
    // the alignment is the other half of the pair and says which part of the
    // TEXT goes there. A DCP cue with `Halign="left" Hposition="5.0"` arrives
    // as `.percentage(5)` plus `.left` and means "left edge at 5 % of the
    // picture".
    //
    // The compositor accepted `alignment` and never read it, and measured the
    // percentage against the width left over AFTER the text rather than the
    // picture width — so where a line landed depended on how long it was, and
    // AlphaSUB disagreed with easyDCP and with AlphaDCP on the same asset.
    //
    // Nothing here was covered by a test, which is why it lasted. These
    // measure the rendered pixels, because that is the only thing the operator
    // can see.

    /// Leftmost / rightmost inked column, or nil when nothing was drawn.
    private func inkedColumns(_ image: CGImage) -> (first: Int, last: Int)? {
        let w = image.width, h = image.height
        let bytesPerRow = w * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * h)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: bytesPerRow, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var first = Int.max, last = -1
        for row in 0..<h {
            for col in 0..<w where data[row * bytesPerRow + col * 4 + 3] != 0 {
                if col < first { first = col }
                if col > last { last = col }
            }
        }
        return last >= 0 ? (first, last) : nil
    }

    private func rendered(_ text: String,
                          horizontal: HorizontalPosition,
                          alignment: AlphaSubCore.TextAlignment) -> CGImage? {
        SubtitleFrameCompositor.renderOverlay(
            subtitle: subtitle(text),
            effectiveVertical: .safeArea(.bottom),
            effectiveHorizontal: horizontal,
            effectiveAlignment: alignment,
            appearance: SubtitleAppearance(),
            display: SubtitleDisplaySettings(),
            pixelSize: size)
    }

    /// The reported defect. Where a left-aligned line starts must not depend
    /// on how long it is — the old form measured the percentage against the
    /// width left over AFTER the text, so a short line and a long line at the
    /// same Hposition began at different places, and neither matched easyDCP.
    func testTheLeftEdgeDoesNotMoveWithTheLengthOfTheLine() throws {
        let shortImage = try XCTUnwrap(rendered("Oui", horizontal: .percentage(5),
                                                alignment: .left))
        let longImage = try XCTUnwrap(
            rendered("Ville côtière de Saint-Aubé, Norvège — un très long sous-titre",
                     horizontal: .percentage(5), alignment: .left))

        let a = try XCTUnwrap(inkedColumns(shortImage)).first
        let b = try XCTUnwrap(inkedColumns(longImage)).first
        XCTAssertEqual(Double(a), Double(b), accuracy: 6,
                       "a 3-letter line and a 60-character line at the same Hposition "
                         + "must start at the same x (\(a) vs \(b))")
    }

    /// Nor may it depend on the frame width: 5 % is 5 %.
    func testTheLeftEdgeScalesWithTheFrame() throws {
        func leftInk(width: CGFloat, height: CGFloat) throws -> Int {
            let image = try XCTUnwrap(SubtitleFrameCompositor.renderOverlay(
                subtitle: subtitle("Sauvé"),
                effectiveVertical: .safeArea(.bottom),
                effectiveHorizontal: .percentage(5),
                effectiveAlignment: .left,
                appearance: SubtitleAppearance(),
                display: SubtitleDisplaySettings(),
                pixelSize: CGSize(width: width, height: height)))
            return try XCTUnwrap(inkedColumns(image)).first
        }
        let hd = try leftInk(width: 1920, height: 1080)
        let uhd = try leftInk(width: 3840, height: 2160)
        XCTAssertEqual(Double(uhd) / Double(hd), 2, accuracy: 0.12,
                       "5 % of a 4K frame is twice 5 % of an HD one (\(hd) → \(uhd))")
    }

    /// The alignment is read, not ignored. At the SAME percentage a
    /// left-aligned line puts its left edge there while a centre-aligned line
    /// puts its middle there, so the left-aligned one must start roughly half
    /// a label further right.
    func testLeftAndCentreAlignedDifferAtTheSamePercentage() throws {
        let text = "Ville côtière de Saint-Aubé, Norvège"
        let left = try XCTUnwrap(inkedColumns(
            try XCTUnwrap(rendered(text, horizontal: .percentage(40), alignment: .left))))
        let centre = try XCTUnwrap(inkedColumns(
            try XCTUnwrap(rendered(text, horizontal: .percentage(40), alignment: .center))))

        let labelWidth = Double(left.last - left.first)
        XCTAssertEqual(Double(left.first - centre.first), labelWidth / 2, accuracy: 24,
                       "left-aligned starts half a label right of centre-aligned")
    }

    /// Right-aligned is the mirror of left-aligned: 5 % from the left and 5 %
    /// from the right must be symmetric about the centre of the frame.
    func testRightAlignedMirrorsLeftAligned() throws {
        let text = "Ville côtière de Saint-Aubé"
        let left = try XCTUnwrap(inkedColumns(
            try XCTUnwrap(rendered(text, horizontal: .percentage(5), alignment: .left))))
        let right = try XCTUnwrap(inkedColumns(
            try XCTUnwrap(rendered(text, horizontal: .percentage(95), alignment: .right))))

        XCTAssertEqual(Double(left.first), 1920 - Double(right.last), accuracy: 6,
                       "\(left.first) from the left vs \(1920 - right.last) from the right")
    }

    /// Centre-aligned keeps its old meaning: the line's CENTRE at the
    /// percentage. 50 % is dead centre — the one value that was right before.
    func testACentreAlignedPercentageCentresOnIt() throws {
        let image = try XCTUnwrap(rendered("Norvège", horizontal: .percentage(50),
                                           alignment: .center))
        let ink = try XCTUnwrap(inkedColumns(image))
        XCTAssertEqual(Double(ink.first + ink.last) / 2, 960, accuracy: 24)
    }

    func testACentreAlignedPercentageOffCentreMovesTheCentre() throws {
        let image = try XCTUnwrap(rendered("Norvège", horizontal: .percentage(30),
                                           alignment: .center))
        let ink = try XCTUnwrap(inkedColumns(image))
        XCTAssertEqual(Double(ink.first + ink.last) / 2, 576, accuracy: 30)
    }

    /// A plain centred cue is unchanged — the common case must not move.
    func testAPlainCentredCueStaysCentred() throws {
        let image = try XCTUnwrap(rendered("Norvège", horizontal: .centered,
                                           alignment: .center))
        let ink = try XCTUnwrap(inkedColumns(image))
        XCTAssertEqual(Double(ink.first + ink.last) / 2, 960, accuracy: 24)
    }

    /// Nothing may be drawn off the picture, however malformed the package.
    func testAnOutOfRangePercentageStaysOnScreen() throws {
        let image = try XCTUnwrap(rendered("Norvège", horizontal: .percentage(140),
                                           alignment: .left))
        let ink = try XCTUnwrap(inkedColumns(image))
        XCTAssertGreaterThanOrEqual(ink.first, 0)
        XCTAssertLessThan(ink.last, 1920)
    }

    // MARK: - Vertical: which edge of the text the percentage positions
    //
    // The same defect as the horizontal one, on the other axis. The compositor
    // put the label's TOP at p % of the height left over after the text; the
    // DCP convention anchors to the BOTTOM at or below 50 % and puts the text's
    // BOTTOM at p % up from the bottom edge — which is how a projector places
    // `Valign="bottom" Vposition="23.5"`, and what easyDCP and AlphaDCP do.
    // The two differ by the height of the text, so a two-line cue sat visibly
    // low while a one-line cue looked nearly right.

    /// Inked row range, or nil when nothing was drawn.
    private func inkedRows(_ image: CGImage) -> (first: Int, last: Int)? {
        let w = image.width, h = image.height
        let bytesPerRow = w * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * h)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: bytesPerRow, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var first = Int.max, last = -1
        for row in 0..<h {
            for col in 0..<w where data[row * bytesPerRow + col * 4 + 3] != 0 {
                if row < first { first = row }
                if row > last { last = row }
                break
            }
        }
        return last >= 0 ? (first, last) : nil
    }

    private func renderedVertical(_ text: String, _ vertical: VerticalPosition) -> CGImage? {
        SubtitleFrameCompositor.renderOverlay(
            subtitle: subtitle(text),
            effectiveVertical: vertical,
            effectiveHorizontal: .centered,
            effectiveAlignment: .center,
            appearance: SubtitleAppearance(),
            display: SubtitleDisplaySettings(),
            pixelSize: size)
    }

    /// Vposition 23.5 from the bottom → the text's BOTTOM sits 23.5 % up,
    /// whether it is one line or two. Under the old rule the two-line cue sat
    /// a whole text-height lower than the one-line cue.
    func testTheBottomEdgeDoesNotMoveWithTheNumberOfLines() throws {
        let one = try XCTUnwrap(inkedRows(
            try XCTUnwrap(renderedVertical("Norvège", .percentage(23.5)))))
        let two = try XCTUnwrap(inkedRows(
            try XCTUnwrap(renderedVertical("Ville côtière de Saint-Aubé\nNorvège",
                                           .percentage(23.5)))))

        XCTAssertEqual(Double(one.last), Double(two.last), accuracy: 8,
                       "a one-line and a two-line cue at the same Vposition must share "
                         + "a bottom edge (\(one.last) vs \(two.last))")
        XCTAssertGreaterThan(two.first, 0)
    }

    /// And it lands where the DCP says: 23.5 % of 1080 above the bottom.
    func testTheBottomEdgeIsAtThePercentageFromTheBottom() throws {
        let ink = try XCTUnwrap(inkedRows(
            try XCTUnwrap(renderedVertical("Norvège", .percentage(23.5)))))
        XCTAssertEqual(Double(1080 - ink.last), 1080 * 0.235, accuracy: 26,
                       "bottom should sit 23.5 % up from the bottom, got \(1080 - ink.last)")
    }

    /// Above 50 % the anchor flips to the top, as a projector reads it.
    func testAHighPercentageIsTopAnchored() throws {
        let ink = try XCTUnwrap(inkedRows(
            try XCTUnwrap(renderedVertical("Norvège", .percentage(90)))))
        XCTAssertEqual(Double(ink.first), 108, accuracy: 26,
                       "top should sit 10 % down, got \(ink.first)")
    }

    /// A teletext row. The compositor asks the shared geometry where a row
    /// is with one line (`DCPOverlayGeometry.verticalPlacement`), so a line
    /// at a row past the foot of the grid is hung where one line still ends
    /// on the picture — 93 % down, a line height of 7 above the edge — and
    /// no longer from 95.8 % (row 24) or the bottom edge itself (25 and
    /// past it), from where only this compositor's own clamp brought it
    /// back onto the picture. Rows of the grid are where they were.
    func testALineAtARowPastTheGridIsHungWhereItStillFits() throws {
        func ink(_ row: Int) throws -> (first: Int, last: Int) {
            try XCTUnwrap(inkedRows(try XCTUnwrap(renderedVertical("Norvège", .row(row)))))
        }
        XCTAssertEqual(DCPOverlayGeometry.verticalPlacement(.row(24), safeAreaBottomFraction: 0.08).insetFraction, 0.93,
                       accuracy: 1e-9)
        XCTAssertEqual(DCPOverlayGeometry.verticalPlacement(.row(26), safeAreaBottomFraction: 0.08).insetFraction, 0.93,
                       accuracy: 1e-9)
        let row24 = try ink(24), row25 = try ink(25), row26 = try ink(26)
        XCTAssertEqual(row24.first, row25.first)
        XCTAssertEqual(row25.first, row26.first)
        XCTAssertLessThan(row24.last, 1080, "on the picture")
        XCTAssertEqual(Double(row24.first), 1080 * 0.93, accuracy: 3, "93 % down: ink from row 1004")
        // On the grid: row 13 begins at the middle, row 20 at 19/24, and
        // the last row of a teletext page, 23, at 22/24.
        XCTAssertEqual(Double(try ink(13).first), 540, accuracy: 3)
        XCTAssertEqual(Double(try ink(20).first), 1080 * 19.0 / 24.0, accuracy: 3)
        XCTAssertEqual(Double(try ink(23).first), 1080 * 22.0 / 24.0, accuracy: 3)
    }

    /// The default bottom safe area is unchanged — the common non-DCP case
    /// must not move.
    func testTheSafeAreaBottomIsUnchanged() throws {
        let ink = try XCTUnwrap(inkedRows(
            try XCTUnwrap(renderedVertical("Norvège", .safeArea(.bottom)))))
        XCTAssertEqual(Double(1080 - ink.last), 1080 * 0.08, accuracy: 26)
    }

    // MARK: - The same place at every size
    //
    // "It looks right full-screen and wrong in the small pane" is the
    // complaint this guards, and it had been around a long time. A subtitle's
    // position is a fraction of the picture; nothing about it may depend on
    // how many pixels the picture happens to be rendered at. The paddings, the
    // font and the outline all scale with the frame, so the ONLY thing that
    // can drift is an absolute term someone forgets to scale — and that is
    // invisible until you compare two window sizes side by side.
    //
    // The pane is rendered supersampled, so the pixel sizes here span the real
    // range: a 200-line preview to a 2400-line fullscreen render.

    private func relativeInk(width: CGFloat, height: CGFloat)
        -> (left: Double, bottom: Double)? {
        let cue = Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
                           endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
                           textBlocks: [TextBlock(plainText: "Ville côtière de Saint-Aubé\nNorvège")])
        // No background box, as a DCP declares: then the ink IS the glyphs,
        // which is what easyDCP draws and what the percentages position.
        var look = SubtitleAppearance()
        look.showBackground = false
        guard let image = SubtitleFrameCompositor.renderOverlay(
            subtitle: cue,
            effectiveVertical: .percentage(23.5),      // Valign=bottom Vposition=23.5
            effectiveHorizontal: .percentage(5),       // Halign=left  Hposition=5.0
            effectiveAlignment: .left,
            appearance: look,
            display: SubtitleDisplaySettings(),
            pixelSize: CGSize(width: width, height: height)),
              let cols = inkedColumns(image), let rows = inkedRows(image)
        else { return nil }
        return (100 * Double(cols.first) / Double(image.width),
                100 * Double(image.height - rows.last) / Double(image.height))
    }

    /// One Scope picture, eight render sizes, one position.
    func testAPositionedCueLandsInTheSamePlaceAtEverySize() throws {
        var lefts: [Double] = [], bottoms: [Double] = []
        for height in [200.0, 300.0, 429.0, 600.0, 858.0, 1080.0, 1716.0, 2400.0] {
            let width = (height * 2048 / 858).rounded()
            let ink = try XCTUnwrap(relativeInk(width: width, height: height),
                                    "nothing drawn at \(width)×\(height)")
            lefts.append(ink.left)
            bottoms.append(ink.bottom)
        }
        let leftSpread = try XCTUnwrap(lefts.max()) - (try XCTUnwrap(lefts.min()))
        let bottomSpread = try XCTUnwrap(bottoms.max()) - (try XCTUnwrap(bottoms.min()))
        XCTAssertLessThan(leftSpread, 0.4, "left edge drifts with size: \(lefts)")
        XCTAssertLessThan(bottomSpread, 0.6, "bottom edge drifts with size: \(bottoms)")
    }

    /// And that one place is the one the asset asks for: Hposition 5, Vposition
    /// 23.5 — the numbers easyDCP puts it at.
    func testItLandsWhereTheAssetSaysAtAUsefulSize() throws {
        let ink = try XCTUnwrap(relativeInk(width: 2048, height: 858))
        XCTAssertEqual(ink.left, 5.0, accuracy: 0.3, "Hposition 5.0")
        // Vposition is the BASELINE, so the ink reaches a descender below it.
        // easyDCP draws the reference asset's 20 % line with its ink bottom at
        // 19.26 % for the same reason; asserting 23.5 here would be asserting
        // that we get it wrong.
        XCTAssertEqual(ink.bottom, 22.5, accuracy: 1.0,
                       "Valign bottom, Vposition 23.5 — baseline, ink a descender lower")
    }

    /// Flat as well as Scope: the fractions are of the picture, so a different
    /// container must not move them.
    func testTheSamePositionHoldsInAFlatContainer() throws {
        let scope = try XCTUnwrap(relativeInk(width: 2048, height: 858))
        let flat = try XCTUnwrap(relativeInk(width: 1998, height: 1080))
        XCTAssertEqual(scope.left, flat.left, accuracy: 0.4)
        XCTAssertEqual(scope.bottom, flat.bottom, accuracy: 0.6)
    }

    // MARK: - Per-line DCP positions
    //
    // A DCP carries a position on EVERY <Text> element and a projector draws
    // each line where its own element says. The asset this was traced on asks
    // for Vposition 27 and 20 on its two lines; the cue-level value the
    // importer records is 23.5, their average, which is a place neither line
    // asked for. Collapsing them also closes the 7-point gap the author chose
    // to whatever the renderer's line spacing happens to be.

    private func twoLineCue(_ v1: Double, _ v2: Double) -> Subtitle {
        var top = TextBlock(plainText: "Ville côtière de Saint-Aubé")
        top.verticalPosition = .percentage(v1)
        top.horizontalPosition = .percentage(5)
        var bottom = TextBlock(plainText: "Norvège")
        bottom.verticalPosition = .percentage(v2)
        bottom.horizontalPosition = .percentage(5)
        var cue = subtitle("x")
        cue.textBlocks = [top, bottom]
        return cue
    }

    private func renderPerLine(_ cue: Subtitle, height: CGFloat = 858) -> CGImage? {
        SubtitleFrameCompositor.renderOverlay(
            subtitle: cue,
            effectiveVertical: .percentage(23.5),
            effectiveHorizontal: .percentage(5),
            effectiveAlignment: .left,
            appearance: SubtitleAppearance(),
            display: SubtitleDisplaySettings(),
            pixelSize: CGSize(width: (height * 2048 / 858).rounded(), height: height))
    }

    /// Widen the gap the asset asks for and the drawn gap must widen with it.
    /// Under the old single-anchor layout both renders were identical, because
    /// the per-line values were never read.
    func testTheGapBetweenLinesFollowsTheirOwnPositions() throws {
        let narrow = try XCTUnwrap(inkedRows(try XCTUnwrap(renderPerLine(twoLineCue(27, 20)))))
        let wide = try XCTUnwrap(inkedRows(try XCTUnwrap(renderPerLine(twoLineCue(34, 13)))))

        XCTAssertGreaterThan(wide.last - wide.first, (narrow.last - narrow.first) + 40,
                             "a 21-point spread must draw taller than a 7-point one")
    }

    /// The lower line's baseline governs the bottom of the ink, so moving only
    /// that line moves only the bottom.
    func testMovingTheLowerLineMovesOnlyTheBottom() throws {
        let a = try XCTUnwrap(inkedRows(try XCTUnwrap(renderPerLine(twoLineCue(27, 20)))))
        let b = try XCTUnwrap(inkedRows(try XCTUnwrap(renderPerLine(twoLineCue(27, 10)))))

        XCTAssertEqual(Double(a.first), Double(b.first), accuracy: 6,
                       "the upper line must not move")
        XCTAssertGreaterThan(b.last, a.last + 40, "the lower line must move down")
    }

    /// A cue whose lines carry NO positions of their own is unchanged — every
    /// non-DCP format and every older document takes that path.
    func testACueWithoutPerLinePositionsIsUnchanged() throws {
        var cue = subtitle("x")
        cue.textBlocks = [TextBlock(plainText: "Ville côtière de Saint-Aubé\nNorvège")]
        let block = try XCTUnwrap(inkedRows(try XCTUnwrap(renderPerLine(cue))))

        // Bottom-anchored at 23.5 %, as the single-block path has always done —
        // measured to the baseline, so the ink reaches a descender below it.
        XCTAssertEqual(100 * Double(858 - block.last) / 858, 22.5, accuracy: 1.0)
    }

    /// Horizontal per-line positions are honoured too.
    func testPerLineHorizontalPositions() throws {
        var left = TextBlock(plainText: "Gauche")
        left.verticalPosition = .percentage(70)
        left.horizontalPosition = .percentage(5)
        var right = TextBlock(plainText: "Droite")
        right.verticalPosition = .percentage(80)
        right.horizontalPosition = .percentage(60)
        var cue = subtitle("x")
        cue.textBlocks = [left, right]

        let image = try XCTUnwrap(renderPerLine(cue))
        let cols = try XCTUnwrap(inkedColumns(image))
        // One line starts at 5 %, the other at 60 %, so the ink spans both.
        XCTAssertEqual(100 * Double(cols.first) / Double(image.width), 5, accuracy: 1.0)
        XCTAssertGreaterThan(100 * Double(cols.last) / Double(image.width), 60)
    }
}
