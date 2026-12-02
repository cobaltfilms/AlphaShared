import XCTest
import AppKit
@testable import AlphaSubUI

/// The reel ramp is a cross-application contract: AlphaDCP's reel rows and
/// AlphaSUB's timeline bands read the same index and must land on the same
/// colour, or the two applications look like two tools rather than one.
final class ReelPaletteTests: XCTestCase {

    func testTheSameReelAlwaysGetsTheSameColour() {
        XCTAssertEqual(ReelPalette.components(2).r, ReelPalette.components(2).r)
        XCTAssertEqual(ReelPalette.components(2).g, ReelPalette.components(2).g)
    }

    func testTheRampCyclesAndNegativeIndicesAreSafe() {
        // A 6-reel feature wraps onto reel 1's colour, deliberately: the reel
        // number is always shown alongside.
        XCTAssertEqual(ReelPalette.components(5).b, ReelPalette.components(0).b)
        XCTAssertEqual(ReelPalette.components(-1).b, ReelPalette.components(4).b)
    }

    func testAdjacentReelsNeverShareAColour() {
        for index in 0..<12 {
            let a = ReelPalette.components(index)
            let b = ReelPalette.components(index + 1)
            XCTAssertFalse(a == b, "reels \(index) and \(index + 1) would be indistinguishable")
        }
    }

    /// The band drawn behind a reel is a wash of that reel's own colour, not a
    /// single violet for every reel (which is what AlphaSUB used to paint).
    func testBandColoursFollowTheReelHue() throws {
        let fill = ReelPalette.bandFill(1)
        let components = try XCTUnwrap(fill.components)
        let hue = ReelPalette.components(1)
        XCTAssertEqual(Double(components[0]), hue.r, accuracy: 0.001)
        XCTAssertEqual(Double(components[1]), hue.g, accuracy: 0.001)
        XCTAssertEqual(Double(components[2]), hue.b, accuracy: 0.001)
        XCTAssertEqual(Double(components[3]), 0.10, accuracy: 0.001, "a wash, not a fill")
        XCTAssertNotEqual(Double(ReelPalette.bandFill(2).components?[0] ?? 0),
                          Double(components[0]), accuracy: 0.001)
    }

    /// Dark appearance takes the ramp verbatim; light darkens it so a fill
    /// stays legible on white.
    func testDarkAppearanceUsesTheRampVerbatim() throws {
        let expected = ReelPalette.components(0)
        var measured: (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        appearance.performAsCurrentDrawingAppearance {
            let rgb = ReelPalette.nsColor(0).usingColorSpace(.deviceRGB)
            measured = (rgb?.redComponent ?? 0, rgb?.greenComponent ?? 0, rgb?.blueComponent ?? 0)
        }
        XCTAssertEqual(Double(measured.0), expected.r, accuracy: 0.01)
        XCTAssertEqual(Double(measured.1), expected.g, accuracy: 0.01)
        XCTAssertEqual(Double(measured.2), expected.b, accuracy: 0.01)
    }
}
