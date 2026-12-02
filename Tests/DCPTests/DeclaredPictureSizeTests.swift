import XCTest
import AlphaSubCore
import AlphaSubDCPNaming
@testable import AlphaSubDCPRead

// MARK: - How big is the picture, before a frame has been decoded
//
// The subtitle overlay has to know, and it cannot ask AVFoundation: in DCP
// playback the master clock is the extracted WAV, which has no video track, so
// `displaySize` stays zero and the aspect falls back to 16:9. The overlay was
// laid out in a 16:9 rectangle over a 2.39:1 picture — which moves every
// positioned cue, by an amount that depends on the window, so it reads as a
// rounding error rather than the wrong rectangle.
//
// The CPL declares it. This is where that is read.

final class DeclaredPictureSizeTests: XCTestCase {

    private func composition(active: (Int, Int)? = nil,
                             stored: (Int, Int)? = nil,
                             aspectRaw: String? = nil) -> DCPComposition {
        var picture = DCPAssetRef(uuid: UUID(), kind: .picture, editRateNum: 24,
                                  intrinsicDuration: 240, duration: 240)
        picture.aspectRaw = aspectRaw
        var meta = DCPCompositionMetadata()
        meta.mainPictureActiveWidth = active?.0
        meta.mainPictureActiveHeight = active?.1
        meta.mainPictureStoredWidth = stored?.0
        meta.mainPictureStoredHeight = stored?.1
        return DCPComposition(uuid: UUID(), standard: .smpte, title: "OV",
                              reels: [DCPReel(picture: picture)], metadata: meta)
    }

    private func aspect(_ size: (width: Double, height: Double)?) -> Double? {
        guard let size, size.height > 0 else { return nil }
        return size.width / size.height
    }

    /// Scope, the common cinema container: 2.39:1, nowhere near 16:9.
    func testActiveAreaWins() {
        let size = composition(active: (2048, 858), stored: (2048, 1080)).declaredPictureSize
        XCTAssertEqual(size?.width, 2048)
        XCTAssertEqual(size?.height, 858)
        XCTAssertEqual(try XCTUnwrap(aspect(size)), 2.387, accuracy: 0.005)
    }

    /// ActiveArea is what an audience sees and what DCP positions are relative
    /// to; StoredArea can be taller (a Scope image stored in a Full container).
    /// Preferring Stored would letterbox the overlay against the wrong height.
    func testStoredAreaIsOnlyTheFallback() {
        let size = composition(stored: (2048, 1080)).declaredPictureSize
        XCTAssertEqual(size?.height, 1080)
    }

    /// A CPL need not declare either area; the picture asset's aspect does.
    func testTheAssetAspectIsTheLastResort() {
        let size = composition(aspectRaw: "2048 858").declaredPictureSize
        XCTAssertEqual(try XCTUnwrap(aspect(size)), 2.387, accuracy: 0.005)
    }

    /// Some packages write the ratio with a slash.
    func testASlashSeparatedAspectParses() {
        XCTAssertEqual(try XCTUnwrap(aspect(composition(aspectRaw: "1998/1080").declaredPictureSize)),
                       1.85, accuracy: 0.005)
    }

    /// Interop states the ratio as one decimal. A 2.39 Interop package was
    /// left at the 16:9 fallback, which put its subtitles under the picture.
    func testAnInteropDecimalRatioGivesTheContainer() {
        let scope = composition(aspectRaw: "2.39").declaredPictureSize
        XCTAssertEqual(scope?.width, 2048)
        XCTAssertEqual(scope?.height, 858)
        let flat = composition(aspectRaw: "1.85").declaredPictureSize
        XCTAssertEqual(flat?.width, 1998)
        XCTAssertEqual(flat?.height, 1080)
        XCTAssertEqual(try XCTUnwrap(aspect(composition(aspectRaw: "2.20").declaredPictureSize)),
                       2.20, accuracy: 0.005)
        XCTAssertEqual(try XCTUnwrap(aspect(composition(aspectRaw: "1.66").declaredPictureSize)),
                       1.66, accuracy: 0.005)
        XCTAssertNil(composition(aspectRaw: "0.5").declaredPictureSize)
        XCTAssertNil(composition(aspectRaw: "12").declaredPictureSize)
    }

    /// Nothing declared is nil, not a guess. The caller then keeps whatever it
    /// had — inventing 16:9 here is the bug this exists to avoid, and doing it
    /// silently would be worse than doing it visibly upstream.
    func testNothingDeclaredIsNil() {
        XCTAssertNil(composition().declaredPictureSize)
    }

    func testZeroesAreNotAccepted() {
        XCTAssertNil(composition(active: (0, 0), stored: (0, 0)).declaredPictureSize)
        XCTAssertNil(composition(aspectRaw: "0 0").declaredPictureSize)
    }

    func testAMalformedAspectIsIgnored() {
        XCTAssertNil(composition(aspectRaw: "scope").declaredPictureSize)
    }

    /// Flat, the other Bv2.1 container — to prove the reader is not just
    /// echoing one number it was tested on.
    func testFlat() {
        XCTAssertEqual(try XCTUnwrap(aspect(composition(active: (1998, 1080)).declaredPictureSize)),
                       1.85, accuracy: 0.005)
    }
}
