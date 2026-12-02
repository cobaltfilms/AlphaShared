import XCTest
import CoreText
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubUI

// MARK: - A DCP's Vposition is the BASELINE
//
// CST-RT-028 §5.7 states every subtitle position as a "ligne de base", and its
// glossary defines that as "la ligne sur laquelle les lettres reposent et
// au-dessous de laquelle s'étendent les descendantes" — the line letters rest
// on, with descenders hanging below it. Its tables put the first baseline at
// 7 % of picture height and the second at 13 %.
//
// So a cue at Vposition 9 has the bottom of "abcdef" on the 9 % line, and the
// tails of g, p and y BELOW it. Placing the text box's bottom edge there
// instead hangs the descenders at the line and lifts the whole cue by a descent
// — which is what AlphaDCP showed while AlphaSUB showed the correct thing, from
// two implementations of the same rule.

final class OverlayBaselineTests: XCTestCase {

    /// A 1998×1080 flat picture filling the canvas.
    private let picture = CGRect(x: 0, y: 0, width: 1998, height: 1080)

    private func line(vposition: Double) -> DCPLinePosition {
        DCPLinePosition(text: "Apply glyph",
                        vertical: .percentage(vposition),
                        horizontal: .percentage(50),
                        alignment: .center)
    }

    /// Ascent/descent of the font the renderer actually uses, at the size it
    /// uses, so the expectation is the real metric rather than a guess.
    private func metrics(pictureHeight: CGFloat) -> (size: CGSize, drop: CGFloat) {
        let fontSize = max(9, DCPOverlayGeometry.fontPixelSize(dcpPoints: 42,
                                                               pictureHeight: pictureHeight))
        let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let leading = CTFontGetLeading(font)
        return (CGSize(width: 400, height: ascent + descent + leading), descent + leading)
    }

    /// Issues #69 and #70: the TRACK's own V pos is a baseline too.
    ///
    /// It reaches the renderer as `.safeArea(.bottom)` carrying the percentage
    /// as `safeAreaBottomFraction`, and that case used to be measured to the
    /// box while `.percentage` was measured to the baseline. The two therefore
    /// disagreed by a descender and a padding — about 2 % of a 1080 picture —
    /// so a track set to 2 % lined up with a viewer guide set to 4 %, and the
    /// operator who reported it had to keep two different numbers in mind.
    func testTheTrackDefaultIsABaselineLikeAnyOtherPosition() {
        let m = metrics(pictureHeight: picture.height)
        let fromTrack = DCPOverlayRenderer.lineFrame(
            for: DCPLinePosition(text: "Apply glyph",
                                 vertical: .safeArea(.bottom),
                                 horizontal: .percentage(50),
                                 alignment: .center),
            textSize: m.size, pictureRect: picture,
            safeAreaBottomFraction: 0.02, baselineDrop: m.drop)
        let ascent = m.size.height - m.drop
        let baseline = fromTrack.minY + ascent
        XCTAssertEqual(baseline, picture.maxY - picture.height * 0.02, accuracy: 0.5,
                       "a track V pos of 2 % must put the baseline on the 2 % line, "
                       + "the same line the viewer guide draws")
    }

    /// And it must land in exactly the same place as the equivalent per-cue
    /// percentage, which is what makes one guide serve both.
    func testTrackDefaultAndCuePercentageAgree() {
        let m = metrics(pictureHeight: picture.height)
        let viaTrack = DCPOverlayRenderer.lineFrame(
            for: DCPLinePosition(text: "Apply glyph", vertical: .safeArea(.bottom),
                                 horizontal: .percentage(50), alignment: .center),
            textSize: m.size, pictureRect: picture,
            safeAreaBottomFraction: 0.075, baselineDrop: m.drop)
        let viaCue = DCPOverlayRenderer.lineFrame(
            for: line(vposition: 7.5), textSize: m.size,
            pictureRect: picture, baselineDrop: m.drop)
        XCTAssertEqual(viaTrack.minY, viaCue.minY, accuracy: 0.5)
    }

    /// The regression, stated as the spec states it.
    func testTheBaselineLandsOnTheStatedPercentage() {
        let m = metrics(pictureHeight: picture.height)
        let frame = DCPOverlayRenderer.lineFrame(for: line(vposition: 9),
                                                 textSize: m.size,
                                                 pictureRect: picture,
                                                 baselineDrop: m.drop)
        // Top-down coordinates: the baseline is the box top plus the ascent.
        let ascent = m.size.height - m.drop
        let baseline = frame.minY + ascent
        let expected = picture.maxY - picture.height * 0.09
        XCTAssertEqual(baseline, expected, accuracy: 0.5,
                       "CST-RT-028 §5.7: the position IS the baseline")
    }

    /// The old behaviour, kept as a named contrast: with no drop supplied the
    /// box bottom lands on the line and the baseline floats above it.
    func testWithoutTheCorrectionTheDescendersHangAtTheLine() {
        let m = metrics(pictureHeight: picture.height)
        let frame = DCPOverlayRenderer.lineFrame(for: line(vposition: 9),
                                                 textSize: m.size,
                                                 pictureRect: picture)
        let expected = picture.maxY - picture.height * 0.09
        XCTAssertEqual(frame.maxY, expected, accuracy: 0.5)
        let ascent = m.size.height - m.drop
        XCTAssertLessThan(frame.minY + ascent, expected - 1,
                          "this is precisely the fault: the baseline sits a descent high")
    }

    /// CST's own numbers: first baseline 7 %, second 13 %, and the second sits
    /// higher on screen than the first.
    func testTheTwoBaselinesOfATwoLineCue() {
        let m = metrics(pictureHeight: picture.height)
        let ascent = m.size.height - m.drop
        func baseline(_ pct: Double) -> CGFloat {
            DCPOverlayRenderer.lineFrame(for: line(vposition: pct), textSize: m.size,
                                         pictureRect: picture, baselineDrop: m.drop).minY + ascent
        }
        XCTAssertEqual(baseline(7), picture.maxY - picture.height * 0.07, accuracy: 0.5)
        XCTAssertEqual(baseline(13), picture.maxY - picture.height * 0.13, accuracy: 0.5)
        XCTAssertLessThan(baseline(13), baseline(7), "line 2 sits above line 1")
    }

    /// This once asserted the opposite — that the safe-area and line-shift
    /// cases stayed measured to the BOX, on the grounds that correcting them
    /// "would move every subtitle that is not a DCP percentage".
    ///
    /// That was the blast radius, not a reason the box was right, and issues
    /// #69 and #70 are that consequence reported from the field: the viewer's
    /// line guides have always drawn baselines, so a track set to 2 % lined up
    /// with a guide set to about 4 %, and a per-cue 2 % landed somewhere else
    /// again. §5.7 makes no exception for positions the app generates itself,
    /// so there is now one rule and the numbers agree.
    func testEveryBottomAnchoredPositionIsABaseline() {
        let m = metrics(pictureHeight: picture.height)
        for vertical in [VerticalPosition.safeArea(.bottom), .lineShift(0)] {
            let line = DCPLinePosition(text: "Apply glyph", vertical: vertical,
                                       horizontal: .percentage(50), alignment: .center)
            let withDrop = DCPOverlayRenderer.lineFrame(for: line, textSize: m.size,
                                                        pictureRect: picture,
                                                        baselineDrop: m.drop)
            let without = DCPOverlayRenderer.lineFrame(for: line, textSize: m.size,
                                                       pictureRect: picture)
            XCTAssertEqual(withDrop.minY - without.minY, m.drop, accuracy: 0.5,
                           "\(vertical) must drop to its baseline like any other position")
        }
    }

    /// A top-anchored cue is measured from the top of the box either way.
    func testTopAnchoredLinesAreUnaffected() {
        let m = metrics(pictureHeight: picture.height)
        let top = DCPLinePosition(text: "Apply glyph",
                                  vertical: .percentage(90),
                                  horizontal: .percentage(50),
                                  alignment: .center)
        XCTAssertEqual(DCPOverlayRenderer.lineFrame(for: top, textSize: m.size,
                                                    pictureRect: picture, baselineDrop: m.drop),
                       DCPOverlayRenderer.lineFrame(for: top, textSize: m.size,
                                                    pictureRect: picture))
    }
}
