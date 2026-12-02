import XCTest
import CoreGraphics
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubUI

/// Placement and sizing for burned-in DCP subtitles. The rules are shared with
/// the on-screen overlay; these guard the ones that look deliberate when wrong.
final class DCPOverlayRendererTests: XCTestCase {

    private let picture = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    private func line(_ text: String = "Line",
                      v: VerticalPosition = .safeArea(.bottom),
                      h: HorizontalPosition = .centered,
                      a: AlphaSubCore.TextAlignment = .center) -> DCPLinePosition {
        DCPLinePosition(text: text, vertical: v, horizontal: h, alignment: a)
    }

    // MARK: Font size

    /// A DCP point is 1/792 of the picture height, not a pixel of the raster.
    /// Read as pixels, a 42 pt subtitle renders ~27 % small and looks like a
    /// styling choice.
    func testFontSizeIsPointsAgainstThe792PointScreen() {
        let size = DCPOverlayGeometry.fontPixelSize(dcpPoints: 42, pictureHeight: 1080)
        XCTAssertEqual(size, 1080 * 42 / 792, accuracy: 0.001)
        XCTAssertGreaterThan(size, 42, "42 pt on a 1080-line picture is larger than 42 px")
    }

    // MARK: Vertical placement

    func testBottomSafeAreaSitsAboveTheBottomEdge() {
        let frame = DCPOverlayRenderer.lineFrame(for: line(),
                                                 textSize: CGSize(width: 400, height: 60),
                                                 pictureRect: picture)
        XCTAssertEqual(frame.maxY, 1080 - 1080 * 0.08, accuracy: 0.5)
    }

    /// A DCP cue at 14 % is bottom-edge-at-14 %, the way a projector shows it.
    func testLowPercentageIsBottomAnchored() {
        let frame = DCPOverlayRenderer.lineFrame(for: line(v: .percentage(14)),
                                                 textSize: CGSize(width: 400, height: 60),
                                                 pictureRect: picture)
        XCTAssertEqual(frame.maxY, 1080 - 1080 * 0.14, accuracy: 0.5)
    }

    /// Above 50 % the anchor flips to the top: 80 % up from the bottom is
    /// 20 % down from the top.
    func testHighPercentageIsTopAnchored() {
        let frame = DCPOverlayRenderer.lineFrame(for: line(v: .percentage(80)),
                                                 textSize: CGSize(width: 400, height: 60),
                                                 pictureRect: picture)
        XCTAssertEqual(frame.minY, 1080 * 0.20, accuracy: 0.5)
    }

    // MARK: Horizontal placement

    /// Hposition is a place on the screen; the alignment says which edge of the
    /// text goes there. Reading the percentage alone centres a left-aligned
    /// line on its own Hposition and hangs most of it off the picture.
    func testLeftAlignedPercentagePutsTheTextsLeftEdgeThere() {
        let frame = DCPOverlayRenderer.lineFrame(for: line(h: .percentage(5), a: .left),
                                                 textSize: CGSize(width: 600, height: 60),
                                                 pictureRect: picture)
        XCTAssertEqual(frame.minX, 1920 * 0.05, accuracy: 0.5)
    }

    func testRightAlignedPercentagePutsTheTextsRightEdgeThere() {
        let frame = DCPOverlayRenderer.lineFrame(for: line(h: .percentage(90), a: .right),
                                                 textSize: CGSize(width: 600, height: 60),
                                                 pictureRect: picture)
        XCTAssertEqual(frame.maxX, 1920 * 0.90, accuracy: 0.5)
    }

    func testCentredPercentageCentresOnIt() {
        let frame = DCPOverlayRenderer.lineFrame(for: line(h: .percentage(25), a: .center),
                                                 textSize: CGSize(width: 600, height: 60),
                                                 pictureRect: picture)
        XCTAssertEqual(frame.midX, 1920 * 0.25, accuracy: 0.5)
    }

    /// Percentages are measured against the picture a projector maps, so a
    /// pillarboxed picture inside a wider raster does not shift every cue.
    func testPlacementFollowsThePictureRectNotTheRaster() {
        let pillarboxed = CGRect(x: 100, y: 0, width: 1720, height: 1080)
        let frame = DCPOverlayRenderer.lineFrame(for: line(h: .percentage(50), a: .center),
                                                 textSize: CGSize(width: 200, height: 60),
                                                 pictureRect: pillarboxed)
        XCTAssertEqual(frame.midX, pillarboxed.midX, accuracy: 0.5)
    }

    // MARK: Rendering

    func testRenderProducesAnImageAtTheOutputSize() throws {
        let image = try XCTUnwrap(DCPOverlayRenderer.render(
            lines: [line("Hello")], style: DCPOverlayStyle(),
            canvasSize: CGSize(width: 1920, height: 1080), pictureRect: picture))
        XCTAssertEqual(image.width, 1920)
        XCTAssertEqual(image.height, 1080)
    }

    func testNothingToDrawRendersNothing() {
        XCTAssertNil(DCPOverlayRenderer.render(lines: [], style: DCPOverlayStyle(),
                                               canvasSize: CGSize(width: 1920, height: 1080),
                                               pictureRect: picture))
        XCTAssertNil(DCPOverlayRenderer.render(lines: [line("   ")], style: DCPOverlayStyle(),
                                               canvasSize: CGSize(width: 1920, height: 1080),
                                               pictureRect: picture))
    }

    func testADegenerateCanvasIsRefusedRatherThanCrashing() {
        XCTAssertNil(DCPOverlayRenderer.render(lines: [line("Hello")], style: DCPOverlayStyle(),
                                               canvasSize: .zero, pictureRect: picture))
        XCTAssertNil(DCPOverlayRenderer.render(lines: [line("Hello")], style: DCPOverlayStyle(),
                                               canvasSize: CGSize(width: 1920, height: 1080),
                                               pictureRect: .zero))
    }

    // MARK: Orientation
    //
    // The geometry tests above are pure arithmetic and passed while the output
    // was rotated 180° on a real card: the renderer flipped the context AND
    // converted the rectangle, so the box was mirrored and Core Text drew every
    // glyph upside down. These read the pixels back, which is the only way to
    // see it without a monitor.

    /// Rows of the rendered image that contain any ink, top-down.
    private func inkRows(_ image: CGImage) throws -> [Int] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = try XCTUnwrap(CGContext(data: &pixels, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                            | CGBitmapInfo.byteOrder32Little.rawValue))
        // Drawing into a fresh y-up context puts row 0 of `pixels` at the TOP,
        // which is the orientation the layout is expressed in.
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (0..<image.height).filter { row in
            (0..<image.width).contains { column in
                pixels[(row * image.width + column) * 4] != 0   // alpha
            }
        }
    }

    /// A cue in the bottom safe area must be inked at the BOTTOM of the frame.
    /// Mirror the y axis and this is where it shows.
    func testTheInkLandsWhereTheLayoutPutsIt() throws {
        let size = CGSize(width: 640, height: 360)
        let rect = CGRect(origin: .zero, size: size)
        let image = try XCTUnwrap(DCPOverlayRenderer.render(
            lines: [line("Bottom")], style: DCPOverlayStyle(),
            canvasSize: size, pictureRect: rect))
        let rows = try inkRows(image)
        XCTAssertFalse(rows.isEmpty)
        XCTAssertGreaterThan(try XCTUnwrap(rows.first), Int(size.height / 2),
                             "a bottom-safe-area cue rendered in the top half")

        let top = try XCTUnwrap(DCPOverlayRenderer.render(
            lines: [line("Top", v: .safeArea(.top))], style: DCPOverlayStyle(),
            canvasSize: size, pictureRect: rect))
        let topRows = try inkRows(top)
        XCTAssertLessThan(try XCTUnwrap(topRows.last), Int(size.height / 2),
                          "a top-safe-area cue rendered in the bottom half")
    }

    /// Glyphs must not be upside down. An apostrophe inks the top of the line
    /// box and a comma the bottom; flip the glyphs and they swap.
    func testGlyphsAreNotDrawnUpsideDown() throws {
        let size = CGSize(width: 640, height: 360)
        let rect = CGRect(origin: .zero, size: size)
        // No outline: an 8-direction ring is symmetric and would blunt the
        // difference these two glyphs exist to show.
        let plain = DCPOverlayStyle(effectWidth: 0, useShadow: true)

        func centroid(_ text: String) throws -> Double {
            let image = try XCTUnwrap(DCPOverlayRenderer.render(
                lines: [line(text, v: .percentage(50))], style: plain,
                canvasSize: size, pictureRect: rect))
            let rows = try inkRows(image)
            XCTAssertFalse(rows.isEmpty, "\"\(text)\" produced no ink")
            return Double(rows.reduce(0, +)) / Double(rows.count)
        }

        XCTAssertLessThan(try centroid("\u{2019}"), try centroid(","),
                          "the apostrophe should sit above the comma; the glyphs are flipped")
    }

    /// The pixels have to actually change — a renderer that returns a
    /// transparent image of the right size passes every other test here.
    func testTheTextIsActuallyDrawn() throws {
        let size = CGSize(width: 640, height: 360)
        let rect = CGRect(origin: .zero, size: size)
        let image = try XCTUnwrap(DCPOverlayRenderer.render(
            lines: [line("Hello")], style: DCPOverlayStyle(),
            canvasSize: size, pictureRect: rect))

        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = try XCTUnwrap(CGContext(data: &pixels, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                            | CGBitmapInfo.byteOrder32Little.rawValue))
        ctx.draw(image, in: rect)
        XCTAssertTrue(pixels.contains { $0 != 0 }, "the overlay is entirely transparent")
    }

    // MARK: Inline styling

    /// The renderer used to draw a line as one plain string with a single
    /// global weight, so a DCP that italicises one word — legal in both
    /// schemas, and how a foreign phrase is marked — rendered entirely plain
    /// in the player, on the second display and over SDI.
    private func pixels(_ line: DCPLinePosition) throws -> [UInt8] {
        let image = try XCTUnwrap(DCPOverlayRenderer.render(
            lines: [line],
            style: DCPOverlayStyle(),
            canvasSize: CGSize(width: 640, height: 360),
            pictureRect: CGRect(x: 0, y: 0, width: 640, height: 360)))
        let data = try XCTUnwrap(image.dataProvider?.data as Data?)
        return [UInt8](data)
    }

    func testAnItalicisedWordChangesWhatIsDrawn() throws {
        let plain = DCPLinePosition(segments: [
            TextSegment(text: "Il a dit ", style: []),
            TextSegment(text: "non", style: []),
            TextSegment(text: " hier.", style: []),
        ], vertical: .percentage(14), horizontal: .centered, alignment: .center)
        let italic = DCPLinePosition(segments: [
            TextSegment(text: "Il a dit ", style: []),
            TextSegment(text: "non", style: .italic),
            TextSegment(text: " hier.", style: []),
        ], vertical: .percentage(14), horizontal: .centered, alignment: .center)

        XCTAssertNotEqual(try pixels(plain), try pixels(italic),
                          "italicising one run must change the raster")
    }

    func testABoldWordChangesWhatIsDrawn() throws {
        let plain = DCPLinePosition(text: "Jamais plus",
                                    vertical: .percentage(14), horizontal: .centered, alignment: .center)
        let bold = DCPLinePosition(segments: [
            TextSegment(text: "Jamais ", style: []),
            TextSegment(text: "plus", style: .bold),
        ], vertical: .percentage(14), horizontal: .centered, alignment: .center)

        XCTAssertNotEqual(try pixels(plain), try pixels(bold),
                          "a bold run must change the raster")
    }

    /// A per-run colour reaches the fill; the outline stays the effect colour
    /// for every run, so a coloured word does not get a coloured halo.
    func testAColouredWordChangesWhatIsDrawn() throws {
        let plain = DCPLinePosition(text: "JOHN: Enfin.",
                                    vertical: .percentage(14), horizontal: .centered, alignment: .center)
        let coloured = DCPLinePosition(segments: [
            TextSegment(text: "JOHN:", style: [], color: .cyan),
            TextSegment(text: " Enfin.", style: []),
        ], vertical: .percentage(14), horizontal: .centered, alignment: .center)

        XCTAssertNotEqual(try pixels(plain), try pixels(coloured))
    }

    /// An unstyled line must render exactly as it did before runs existed —
    /// the string initialiser and a single unstyled segment are the same line.
    func testUnstyledLinesRenderUnchanged() throws {
        let viaString = DCPLinePosition(text: "Bonjour Anne,",
                                        vertical: .percentage(14), horizontal: .centered, alignment: .center)
        let viaSegments = DCPLinePosition(segments: [TextSegment(text: "Bonjour Anne,", style: [])],
                                          vertical: .percentage(14), horizontal: .centered, alignment: .center)
        XCTAssertEqual(try pixels(viaString), try pixels(viaSegments))
    }
}
