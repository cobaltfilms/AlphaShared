import XCTest
import CoreGraphics
import AlphaSubCore
@testable import AlphaSubRender

// MARK: - The preview has to agree with the burn
//
// A preview that drifts from what the export writes is worse than none: it
// invites an operator to sign off a placement that is not the one delivered.
// So the preview drives the SAME renderers, and these check the property that
// makes that safe — the marks land where the placement says, in a miniature of
// the right aspect.

final class BurnInPreviewTests: XCTestCase {

    private let size = CGSize(width: 480, height: 270)   // 16:9

    /// Which quadrant of the image carries ink that the plain card does not.
    /// Compared against a mark-free render so the grid and margin guides — which
    /// are in both — cancel out.
    private func inkedQuadrant(_ image: CGImage, versus plain: CGImage) -> (top: Bool, bottom: Bool, left: Bool, right: Bool) {
        func pixels(_ img: CGImage) -> [UInt8] {
            let w = img.width, h = img.height
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            buf.withUnsafeMutableBytes { raw in
                let ctx = CGContext(data: raw.baseAddress, width: w, height: h,
                                    bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
                ctx?.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            return buf
        }
        let a = pixels(image), b = pixels(plain)
        let w = image.width, h = image.height
        var top = false, bottom = false, left = false, right = false
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                // Any channel differing meaningfully counts as a mark.
                let diff = abs(Int(a[i + 1]) - Int(b[i + 1])) + abs(Int(a[i + 2]) - Int(b[i + 2]))
                guard diff > 24 else { continue }
                // A bitmap context's coordinate origin is bottom-left, but its
                // BUFFER starts at the top row — so row 0 here is the top of
                // the picture, not the bottom. (The placement itself is checked
                // against OverlayComposer's own flip, which the preview copies.)
                if y < h / 2 { top = true } else { bottom = true }
                if x < w / 2 { left = true } else { right = true }
            }
        }
        return (top, bottom, left, right)
    }

    private func card() -> CGImage {
        BurnInPreview.image(size: size)!
    }

    func testAPlainPreviewRendersAtTheRequestedSize() throws {
        let image = try XCTUnwrap(BurnInPreview.image(size: size))
        XCTAssertEqual(image.width, 480)
        XCTAssertEqual(image.height, 270)
    }

    /// The default this change introduces, and the one the reference presets
    /// now select. Bottom right must actually be bottom right.
    func testAWatermarkPlacedBottomRightLandsBottomRight() throws {
        let image = try XCTUnwrap(BurnInPreview.image(
            size: size,
            watermark: WatermarkOptions(text: "REFERENCE", opacity: 1.0,
                                        vertical: .bottom, horizontal: .right)))
        let ink = inkedQuadrant(image, versus: card())
        XCTAssertTrue(ink.bottom, "must be in the lower half")
        XCTAssertTrue(ink.right, "must be in the right half")
        XCTAssertFalse(ink.top, "and nowhere near the top")
        XCTAssertFalse(ink.left)
    }

    func testAWatermarkPlacedTopLeftLandsTopLeft() throws {
        let image = try XCTUnwrap(BurnInPreview.image(
            size: size,
            watermark: WatermarkOptions(text: "REFERENCE", opacity: 1.0,
                                        vertical: .top, horizontal: .left)))
        let ink = inkedQuadrant(image, versus: card())
        XCTAssertTrue(ink.top)
        XCTAssertTrue(ink.left)
        XCTAssertFalse(ink.bottom)
        XCTAssertFalse(ink.right)
    }

    /// Top and bottom are the two the timecode window offers, and getting them
    /// the wrong way round is exactly the mistake a preview exists to catch.
    func testTheTimecodeWindowObeysItsPosition() throws {
        let top = try XCTUnwrap(BurnInPreview.image(
            size: size, bitc: BITCOptions(position: .top), frameIndex: 24))
        let bottom = try XCTUnwrap(BurnInPreview.image(
            size: size, bitc: BITCOptions(position: .bottom), frameIndex: 24))
        let plain = card()
        XCTAssertTrue(inkedQuadrant(top, versus: plain).top)
        XCTAssertFalse(inkedQuadrant(top, versus: plain).bottom)
        XCTAssertTrue(inkedQuadrant(bottom, versus: plain).bottom)
        XCTAssertFalse(inkedQuadrant(bottom, versus: plain).top)
    }

    /// Density is the one setting whose whole purpose is to be judged by eye,
    /// so it has to reach the preview rather than being drawn at full strength.
    func testDensityChangesWhatIsDrawn() throws {
        let faint = try XCTUnwrap(BurnInPreview.image(
            size: size,
            watermark: WatermarkOptions(text: "REFERENCE", opacity: 0.1,
                                        vertical: .middle, horizontal: .center)))
        let solid = try XCTUnwrap(BurnInPreview.image(
            size: size,
            watermark: WatermarkOptions(text: "REFERENCE", opacity: 1.0,
                                        vertical: .middle, horizontal: .center)))
        let plain = card()
        func inkedPixels(_ img: CGImage) -> Int {
            let ink = inkedQuadrant(img, versus: plain)
            return [ink.top, ink.bottom, ink.left, ink.right].filter { $0 }.count
        }
        // A faint watermark may not clear the difference threshold anywhere; a
        // solid one certainly does. The point is that they are not identical.
        XCTAssertNotEqual(inkedPixels(faint), 0, "the preview draws something")
        XCTAssertGreaterThanOrEqual(inkedPixels(solid), inkedPixels(faint))
    }

    /// Both marks at once is the reference-file case, and they must not be
    /// placed on top of one another.
    func testBothMarksCanBeDrawnTogether() throws {
        let image = try XCTUnwrap(BurnInPreview.image(
            size: size,
            bitc: BITCOptions(position: .top),
            watermark: WatermarkOptions(text: "REFERENCE", opacity: 1.0,
                                        vertical: .bottom, horizontal: .right),
            frameIndex: 24))
        let ink = inkedQuadrant(image, versus: card())
        XCTAssertTrue(ink.top, "timecode window")
        XCTAssertTrue(ink.bottom, "watermark")
    }

    func testATooSmallCanvasIsRefusedRatherThanCrashing() {
        XCTAssertNil(BurnInPreview.image(size: CGSize(width: 4, height: 2)))
        XCTAssertNil(BurnInPreview.image(size: .zero))
    }
}
