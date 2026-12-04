import XCTest
import CoreGraphics
import DeckLinkBridge
@testable import AlphaSubCore

/// Where the SDI output puts a picture on its raster, fitting or filling.
/// The subtitle layout (`PlayerMath.outputPictureRect`) must agree with what
/// the bridge composes, or burned-in lines drift off the picture.
final class DeckLinkPictureFitTests: XCTestCase {

    private func place(_ cw: Int, _ ch: Int, out ow: Int, _ oh: Int, fill: Bool,
                       display: (Double, Double) = (0, 0)) -> ASDeckLinkPictureFitResult {
        ASDeckLinkPictureFit(Int32(cw), Int32(ch), display.0, display.1, Int32(ow), Int32(oh), fill)
    }

    /// The report: a Flat on 1080p had black above and below. Fitting, that is
    /// right — 1.85 is wider than 16:9 — and it is 21 px each, nothing more.
    func testFlatOn1080pFitsWith21PixelBars() {
        let r = place(1998, 1080, out: 1920, 1080, fill: false)
        XCTAssertEqual([r.srcX, r.srcY, r.srcWidth, r.srcHeight], [0, 0, 1998, 1080])
        XCTAssertEqual([r.dstX, r.dstY, r.dstWidth, r.dstHeight], [0, 21, 1920, 1038])
    }

    /// Filling, the bars go and 39 columns are cut from each side; the middle
    /// is copied 1:1, so no scaling at all.
    func testFlatOn1080pFillsWithItsMiddle1920Columns() {
        let r = place(1998, 1080, out: 1920, 1080, fill: true)
        XCTAssertEqual([r.srcX, r.srcY, r.srcWidth, r.srcHeight], [39, 0, 1920, 1080])
        XCTAssertEqual([r.dstX, r.dstY, r.dstWidth, r.dstHeight], [0, 0, 1920, 1080])
    }

    func testScopeOn1080pFillsByCroppingTheSides() {
        let r = place(2048, 858, out: 1920, 1080, fill: true)
        XCTAssertEqual(r.srcHeight, 858)
        XCTAssertEqual(r.srcWidth, 1525)               // 1920 / (1080/858)
        XCTAssertEqual(r.srcX, (2048 - 1525) / 2)
        XCTAssertEqual([r.dstX, r.dstY, r.dstWidth, r.dstHeight], [0, 0, 1920, 1080])
    }

    /// A picture narrower than the raster (4:3 on 16:9) fills by cropping
    /// top and bottom instead.
    func testNarrowPictureFillsByCroppingTopAndBottom() {
        let r = place(1440, 1080, out: 1920, 1080, fill: true)
        XCTAssertEqual([r.srcX, r.srcWidth], [0, 1440])
        XCTAssertEqual(r.srcHeight, 810)
        XCTAssertEqual(r.srcY, 135)
        XCTAssertEqual([r.dstWidth, r.dstHeight], [1920, 1080])
    }

    /// Same aspect as the raster: fill and fit are the same picture.
    func testMatchingAspectIsTheSameEitherWay() {
        let fit = place(3840, 2160, out: 1920, 1080, fill: false)
        let fill = place(3840, 2160, out: 1920, 1080, fill: true)
        XCTAssertEqual([fit.srcWidth, fit.srcHeight, fit.dstWidth, fit.dstHeight],
                       [fill.srcWidth, fill.srcHeight, fill.dstWidth, fill.dstHeight])
        XCTAssertEqual([fill.srcX, fill.srcY, fill.dstX, fill.dstY], [0, 0, 0, 0])
    }

    /// An anamorphic master is placed by its DISPLAY aspect; the crop is then
    /// taken in coded pixels. 2376×1080 shown 16:9 fills 1080p whole.
    func testAnamorphicUsesTheDisplayAspect() {
        let r = place(2376, 1080, out: 1920, 1080, fill: true, display: (1920, 1080))
        XCTAssertEqual([r.srcX, r.srcY, r.srcWidth, r.srcHeight], [0, 0, 2376, 1080])
        XCTAssertEqual([r.dstX, r.dstY, r.dstWidth, r.dstHeight], [0, 0, 1920, 1080])
    }

    /// The subtitle layout's picture rect is the composed picture: fitting, the
    /// same rect; filling, the whole scaled picture, overhanging the raster by
    /// exactly what the bridge crops.
    func testSubtitleLayoutAgreesWithTheBridge() {
        let out = CGSize(width: 1920, height: 1080)
        for (w, h) in [(1998, 1080), (2048, 858), (1440, 1080), (4096, 1716)] {
            let fit = place(w, h, out: 1920, 1080, fill: false)
            XCTAssertEqual(PlayerMath.outputPictureRect(sourceNatural: CGSize(width: w, height: h), outputSize: out),
                           CGRect(x: Int(fit.dstX), y: Int(fit.dstY), width: Int(fit.dstWidth), height: Int(fit.dstHeight)),
                           "\(w)×\(h) fit")
            let fill = place(w, h, out: 1920, 1080, fill: true)
            let rect = PlayerMath.outputPictureRect(sourceNatural: CGSize(width: w, height: h), outputSize: out, fills: true)
            // The visible part of the layout rect is the raster, and the share
            // of the picture it shows is the share the bridge copies.
            XCTAssertEqual(rect.intersection(CGRect(origin: .zero, size: out)), CGRect(origin: .zero, size: out), "\(w)×\(h)")
            XCTAssertEqual(Double(out.width / rect.width), Double(fill.srcWidth) / Double(w), accuracy: 0.002, "\(w)×\(h) width share")
            XCTAssertEqual(Double(out.height / rect.height), Double(fill.srcHeight) / Double(h), accuracy: 0.002, "\(w)×\(h) height share")
        }
    }
}
