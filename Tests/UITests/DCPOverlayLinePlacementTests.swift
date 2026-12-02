import XCTest
import CoreGraphics
import AlphaSubCore
@testable import AlphaSubFormats
@testable import AlphaSubUI

/// Where a two-line DCP cue's lines actually land, measured off the rendered
/// bitmap rather than argued from Core Text's metrics.
final class DCPOverlayLinePlacementTests: XCTestCase {

    /// Rows of the rendered image that carry any ink, top-down.
    private func inkRows(_ image: CGImage) -> [Int] {
        let w = image.width, h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                              | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var rows: [Int] = []
        for y in 0..<h {
            var n = 0
            for x in 0..<w where buf[(y * w + x) * 4 + 3] > 40 { n += 1 }
            if n > 3 { rows.append(y) }
        }
        return rows
    }

    /// Consecutive runs of inked rows — one per drawn line of text.
    private func bands(_ rows: [Int]) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        for y in rows {
            if let last = out.last, y - last.1 <= 2 { out[out.count - 1].1 = y }
            else { out.append((y, y)) }
        }
        return out
    }

    private func line(_ text: String, vpos: Double) -> DCPLinePosition {
        DCPLinePosition(segments: [TextSegment(text: text, style: [])],
                        vertical: .percentage(vpos),
                        horizontal: .centered,
                        alignment: .center)
    }

    /// Two lines 6% apart must be drawn 6% apart. A cue at Vposition 15 and
    /// 9: the guides say 6% of picture height and the picture must agree.
    func testTwoPositionedLinesAreDrawnExactlyTheirVpositionApart() throws {
        let picture = CGRect(x: 0, y: 60, width: 1000, height: 600)
        let canvas = CGSize(width: 1000, height: 720)
        let style = DCPOverlayStyle()

        let image = try XCTUnwrap(DCPOverlayRenderer.render(
            lines: [line("The weather is calmer.", vpos: 15),
                    line("We have enough rope now.", vpos: 9)],
            style: style, canvasSize: canvas, pictureRect: picture))

        let b = bands(inkRows(image))
        XCTAssertEqual(b.count, 2, "expected two drawn lines, got \(b)")
        guard b.count == 2 else { return }

        // Same font, same size: the two bands are congruent, so top-to-top is
        // the baseline separation.
        let separation = Double(b[1].0 - b[0].0)
        let expected = picture.height * 0.06        // 15% − 9%
        XCTAssertEqual(separation, Double(expected), accuracy: 1.5,
                       "lines drawn \(separation)pt apart, Vposition says \(expected)pt")
    }

    /// The mirror: a cue flattened to ONE block carrying a newline is placed
    /// by the font's line spacing, not by Vposition. Several editing paths
    /// rebuild cues as `[TextBlock(plainText:)]` and would land here, so the
    /// difference is pinned in CI rather than discovered on a 12-metre screen.
    func testAFlattenedCueNoLongerFollowsItsVposition() throws {
        let picture = CGRect(x: 0, y: 60, width: 1000, height: 602)
        let canvas = CGSize(width: 1000, height: 720)

        let joined = DCPLinePosition(
            segments: [TextSegment(text: "The weather is calmer.\nWe have enough rope now.", style: [])],
            vertical: .percentage(9), horizontal: .centered, alignment: .center)
        let image = try XCTUnwrap(DCPOverlayRenderer.render(
            lines: [joined], style: DCPOverlayStyle(),
            canvasSize: canvas, pictureRect: picture))
        let b = bands(inkRows(image))
        XCTAssertEqual(b.count, 2)
        guard b.count == 2 else { return }
        let separation = Double(b[1].0 - b[0].0)
        XCTAssertNotEqual(separation, Double(picture.height * 0.06), accuracy: 0.5,
                          "a flattened cue happens to match here — the fixture no longer demonstrates the bug")
    }
}
