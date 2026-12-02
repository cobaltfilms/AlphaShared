import XCTest
import CoreGraphics
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubUI

/// Where the ink actually lands, measured in the rendered bitmap.
///
/// The arithmetic tests (OverlayBaselineTests) take the text box to be exactly
/// ascent + descent + leading tall. The renderer draws into a box Core Text
/// measured — rounded up and padded — so the two can disagree and only a real
/// render shows by how much. Reported 2026-09-10: in the AlphaDCP player a
/// cue at Vposition 8 sat visibly off the 8 % line guide.
final class OverlayInkBaselineTests: XCTestCase {

    /// The lowest row holding the white fill of "HHHH" — which has no
    /// descenders, so it is the baseline — in top-down pixel rows.
    private func inkBaseline(vposition: Double, canvas: CGSize) throws -> Int {
        let line = DCPLinePosition(text: "HHHH", vertical: .percentage(vposition),
                                   horizontal: .percentage(50), alignment: .center)
        let picture = CGRect(origin: .zero, size: canvas)
        let image = try XCTUnwrap(DCPOverlayRenderer.render(lines: [line], style: DCPOverlayStyle(fontPoints: 40),
                                                            canvasSize: canvas, pictureRect: picture))
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // CGContext memory is top row first.
        for row in stride(from: height - 1, through: 0, by: -1) {
            for x in 0..<width {
                let o = (row * width + x) * 4
                if pixels[o] > 200, pixels[o + 1] > 200, pixels[o + 2] > 200, pixels[o + 3] > 200 {
                    return row
                }
            }
        }
        XCTFail("no ink")
        return -1
    }

    private func check(vposition: Double, canvas: CGSize, file: StaticString = #filePath, line: UInt = #line) throws {
        let guide = canvas.height - canvas.height * CGFloat(vposition) / 100
        let ink = try inkBaseline(vposition: vposition, canvas: canvas)
        // The last ink row sits just above the guide line: within one pixel.
        XCTAssertEqual(Double(ink) + 1, Double(guide), accuracy: 1.0,
                       "Vposition \(vposition) at \(Int(canvas.width))×\(Int(canvas.height)): ink bottom row \(ink), guide at \(guide)",
                       file: file, line: line)
    }

    func testTheBaselineSitsOnTheGuideInAPlayerSizedScopePicture() throws {
        try check(vposition: 8, canvas: CGSize(width: 640, height: 268))
        try check(vposition: 14, canvas: CGSize(width: 640, height: 268))
    }

    func testTheBaselineSitsOnTheGuideAt2KScope() throws {
        try check(vposition: 8, canvas: CGSize(width: 2048, height: 858))
        try check(vposition: 14, canvas: CGSize(width: 2048, height: 858))
    }
}
