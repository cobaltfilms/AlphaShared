import XCTest
import SwiftUI
@testable import AlphaSubUI

// MARK: - Framing guides and subtitle-safe lines
//
// The numbers behind the viewer's guides, tested away from the view: a guide
// that disagrees with where the subtitles actually land is worse than no guide,
// and "it looked right on my screen" is not a check.

final class ViewerGuidesGeometryTests: XCTestCase {

    /// A DCI flat picture as the viewer lays it out: 1998×1080 → 1.85.
    private let flat = CGRect(x: 0, y: 0, width: 1850, height: 1000)

    func testAWiderPictureGetsSideBars() {
        // 2.39 inside a 1.85 frame: full height is impossible, so the guide
        // keeps the height and narrows.
        let scope = CGRect(x: 0, y: 0, width: 2390, height: 1000)
        let target = ViewerGuidesGeometry.ratioRect(in: scope, ratio: 1.85)
        XCTAssertEqual(target.height, 1000, accuracy: 0.01)
        XCTAssertEqual(target.width, 1850, accuracy: 0.01)
        XCTAssertEqual(target.midX, scope.midX, accuracy: 0.01, "the guide is centred")
    }

    func testATallerPictureGetsTopAndBottomBars() {
        let target = ViewerGuidesGeometry.ratioRect(in: flat, ratio: 2.39)
        XCTAssertEqual(target.width, 1850, accuracy: 0.01)
        XCTAssertEqual(target.height, 1850 / 2.39, accuracy: 0.01)
        XCTAssertEqual(target.midY, flat.midY, accuracy: 0.01)
    }

    /// The one Resolve does not offer, and the reason the list is ours.
    func testTheEuropeanRatioIsInThePresets() {
        let sixtySix = ViewerRatioGuide.preset(labelled: "1.66")
        XCTAssertNotNil(sixtySix, "1.66 is a standard European delivery")
        XCTAssertEqual(sixtySix?.ratio ?? 0, 1.66, accuracy: 0.0001)

        let target = ViewerGuidesGeometry.ratioRect(in: flat, ratio: 1.66)
        XCTAssertEqual(target.height, 1000, accuracy: 0.01, "1.66 is taller than 1.85: full height")
        XCTAssertEqual(target.width, 1660, accuracy: 0.01)
    }

    func testNoRatioMeansThePictureItself() {
        XCTAssertEqual(ViewerGuidesGeometry.ratioRect(in: flat, ratio: nil), flat)
    }

    func testADegenerateRatioIsIgnoredRatherThanDividedBy() {
        XCTAssertEqual(ViewerGuidesGeometry.ratioRect(in: flat, ratio: 0), flat)
        XCTAssertEqual(ViewerGuidesGeometry.ratioRect(in: flat, ratio: -1.85), flat)
    }

    // MARK: Masking

    func testMasksCoverExactlyWhatFallsOutside() {
        let target = ViewerGuidesGeometry.ratioRect(in: flat, ratio: 2.39)
        let masks = ViewerGuidesGeometry.masks(picture: flat, target: target)
        XCTAssertEqual(masks.count, 2, "a letterboxed guide masks top and bottom only")
        let masked = masks.reduce(0) { $0 + $1.width * $1.height }
        XCTAssertEqual(masked + target.width * target.height,
                       flat.width * flat.height, accuracy: 1,
                       "mask + guide must be the whole picture, with no overlap")
    }

    func testAMatchingRatioMasksNothing() {
        let target = ViewerGuidesGeometry.ratioRect(in: flat, ratio: 1.85)
        XCTAssertTrue(ViewerGuidesGeometry.masks(picture: flat, target: target).isEmpty,
                      "a guide the same shape as the picture must not dim it")
    }

    // MARK: Subtitle lines
    //
    // Not margins: the two places the subtitle LINES land. Both are measured up
    // from the bottom, because that is how a subtitle document states Vposition
    // against Valign="bottom" — the guide and the XML have to mean one thing.

    func testBothLinesAreMeasuredUpFromTheBottom() {
        let lines = ViewerGuidesGeometry.subtitleLines(in: flat,
                                                       firstLinePercent: 8,
                                                       lineHeightPercent: 6.5)
        XCTAssertEqual(lines.first, 1000 - 80, accuracy: 0.01, "8 % up from the bottom")
        XCTAssertEqual(lines.second, 1000 - 80 - 65, accuracy: 0.01,
                       "the second line sits one line-height ABOVE the first")
        XCTAssertLessThan(lines.second, lines.first)
    }

    /// A cue's Vposition is the first line's; the second is derived, so a
    /// guide drawn at "first + line height" is the only one that can agree
    /// with a two-line cue on screen.
    func testTheSecondLineIsTheFirstPlusOneLineHeight() {
        let lines = ViewerGuidesGeometry.subtitleLines(in: flat,
                                                       firstLinePercent: 10,
                                                       lineHeightPercent: 5)
        let asOnePercentage = ViewerGuidesGeometry.subtitleLines(in: flat,
                                                                 firstLinePercent: 15,
                                                                 lineHeightPercent: 0)
        XCTAssertEqual(lines.second, asOnePercentage.first, accuracy: 0.01)
    }

    /// With a framing guide set, the lines belong to the framed rectangle — a
    /// cue 8 % up from the bottom of a 2.39 frame is nowhere near 8 % up from
    /// the bottom of the 1.85 container holding it.
    func testTheLinesFollowTheFramingGuide() {
        let framed = ViewerGuidesGeometry.ratioRect(in: flat, ratio: 2.39)
        let lines = ViewerGuidesGeometry.subtitleLines(in: framed,
                                                       firstLinePercent: 8,
                                                       lineHeightPercent: 6.5)
        XCTAssertEqual(lines.first, framed.maxY - framed.height * 0.08, accuracy: 0.01)
        XCTAssertLessThan(lines.first, flat.maxY - 80,
                          "the framed first line is above the container's own")
    }

    func testAZeroFirstLineSitsOnTheBottomEdge() {
        let lines = ViewerGuidesGeometry.subtitleLines(in: flat,
                                                       firstLinePercent: 0,
                                                       lineHeightPercent: 0)
        XCTAssertEqual(lines.first, flat.maxY, accuracy: 0.01)
        XCTAssertEqual(lines.second, flat.maxY, accuracy: 0.01)
    }
}
