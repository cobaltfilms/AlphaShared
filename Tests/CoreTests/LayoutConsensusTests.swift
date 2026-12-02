import XCTest
import AlphaSubCore

/// Reading a DCP's per-cue positions the way a human does: the layout most
/// cues share is the TRACK's layout, and only the cues that depart from it are
/// custom. Taking ST 428-7 literally — it states a position on every `<Text>`
/// — marked all 2000 cues of a feature custom, which made the track defaults
/// meaningless and turned "move the subtitles up" into 2000 edits.
final class LayoutConsensusTests: XCTestCase {

    private func cue(_ v: VerticalPosition,
                     _ h: HorizontalPosition = .centered,
                     _ a: TextAlignment = .center,
                     custom: Bool = true) -> Subtitle {
        Subtitle(startTime: Timecode(h: 0, m: 0, s: 0, f: 0, frameRate: .fps24),
                 endTime: Timecode(h: 0, m: 0, s: 2, f: 0, frameRate: .fps24),
                 textBlocks: [TextBlock(plainText: "Cue")],
                 verticalPosition: v,
                 horizontalPosition: h,
                 alignment: a,
                 useCustomPosition: custom)
    }

    private func track(_ cues: [Subtitle]) -> Track {
        Track(name: "T", subtitles: cues, formatOrigin: "dcp_smpte", frameRate: .fps24)
    }

    // MARK: majority

    func testMajorityIsTheMostCommonLayout() {
        let cues = [cue(.percentage(9)), cue(.percentage(9)), cue(.percentage(9)), cue(.percentage(50))]
        XCTAssertEqual(LayoutConsensus.majority(of: cues)?.vertical, VerticalPosition.percentage(9))
    }

    func testMajorityIsNilForNoCues() {
        XCTAssertNil(LayoutConsensus.majority(of: []))
    }

    /// Position is three values, not one: same Vposition but a different
    /// alignment is a different layout.
    func testAlignmentAndHorizontalCount() {
        let cues = [cue(.percentage(9), .centered, .center),
                    cue(.percentage(9), .centered, .center),
                    cue(.percentage(9), .leftAligned, .left)]
        let winner = LayoutConsensus.majority(of: cues)
        XCTAssertEqual(winner?.horizontal, HorizontalPosition.centered)
        XCTAssertEqual(winner?.alignment, TextAlignment.center)
    }

    // MARK: adopting it

    /// The headline behaviour: the film's normal position becomes the track's,
    /// and the cues sitting there stop being "custom".
    func testTheOrdinaryCuesStopBeingCustom() {
        var t = track([cue(.percentage(9)), cue(.percentage(9)), cue(.percentage(9)),
                       cue(.percentage(50))])
        LayoutConsensus.adoptMajorityAsTrackDefault(&t)

        XCTAssertEqual(t.defaultVerticalPosition, VerticalPosition.percentage(9))
        XCTAssertEqual(t.subtitles.prefix(3).map(\.useCustomPosition), [false, false, false])
    }

    /// The cue moved up off a lower third stays flagged, and keeps its own
    /// position — that is the one a subtitler wants to find.
    func testTheOutlierStaysCustomAndKeepsItsPosition() {
        var t = track([cue(.percentage(9)), cue(.percentage(9)), cue(.percentage(50))])
        LayoutConsensus.adoptMajorityAsTrackDefault(&t)

        XCTAssertTrue(t.subtitles[2].useCustomPosition)
        XCTAssertEqual(t.subtitles[2].verticalPosition, VerticalPosition.percentage(50))
    }

    /// Nothing may move on screen. A cue that stops being custom must resolve,
    /// through the track default, to exactly the position it carried.
    func testDroppingCustomDoesNotMoveTheCue() {
        let before = cue(.percentage(9), .leftAligned, .left)
        var t = track([before, cue(.percentage(9), .leftAligned, .left), cue(.percentage(80))])
        LayoutConsensus.adoptMajorityAsTrackDefault(&t)

        let effective = t.effectivePosition(for: t.subtitles[0])
        XCTAssertFalse(t.subtitles[0].useCustomPosition)
        XCTAssertEqual(effective.vertical, before.verticalPosition)
        XCTAssertEqual(effective.horizontal, before.horizontalPosition)
        XCTAssertEqual(effective.alignment, before.alignment)
    }

    /// A track whose cues all sit differently has no consensus worth the name;
    /// the first-seen layout wins and everything else stays custom, which is
    /// honest rather than clever.
    func testAllDifferentLeavesEverythingButOneCustom() {
        var t = track([cue(.percentage(9)), cue(.percentage(20)), cue(.percentage(30))])
        LayoutConsensus.adoptMajorityAsTrackDefault(&t)

        XCTAssertEqual(t.defaultVerticalPosition, VerticalPosition.percentage(9))
        XCTAssertEqual(t.subtitles.map(\.useCustomPosition), [false, true, true])
    }

    func testEmptyTrackIsUntouched() {
        var t = track([])
        XCTAssertNil(LayoutConsensus.adoptMajorityAsTrackDefault(&t))
        XCTAssertEqual(t.defaultVerticalPosition, VerticalPosition.safeArea(.bottom))
    }

    // MARK: - Project positions

    private func twoLineCue(top: Double, bottom: Double) -> Subtitle {
        Subtitle(startTime: Timecode(h: 0, m: 0, s: 0, f: 0, frameRate: .fps24),
                 endTime: Timecode(h: 0, m: 0, s: 2, f: 0, frameRate: .fps24),
                 textBlocks: [TextBlock(plainText: "Haut", verticalPosition: .percentage(top)),
                              TextBlock(plainText: "Bas", verticalPosition: .percentage(bottom))],
                 verticalPosition: .percentage(bottom),
                 horizontalPosition: .centered,
                 alignment: .center,
                 useCustomPosition: true)
    }

    /// The project must be set to where the file actually puts its cues: the
    /// preview drew them at AlphaSUB's default 8 % while the file said 9 %.
    func testProjectVerticalComesFromTheConsensus() {
        let p = LayoutConsensus.projectPositions(of: [cue(.percentage(9)), cue(.percentage(9)), cue(.percentage(50))])
        XCTAssertEqual(try XCTUnwrap(p.verticalPercent), 9.0, accuracy: 0.001)
    }

    /// A DCP writes each line's own Vposition, so the line height is IN the
    /// file — 15 and 9 means a 6 % line, not the 7 % we used to assume.
    func testLineSpacingIsReadFromTheFile() {
        let cues = [twoLineCue(top: 15, bottom: 9), twoLineCue(top: 15, bottom: 9),
                    twoLineCue(top: 21, bottom: 9)]   // a three-line-ish outlier
        XCTAssertEqual(try XCTUnwrap(LayoutConsensus.lineSpacing(of: cues)), 6.0, accuracy: 0.001)
    }

    /// Centred is offset zero; the model's 0…100 horizontal and the project's
    /// −50…+50 offset differ by the 50 that means "centre".
    func testHorizontalOffsetIsCentreRelative() {
        XCTAssertEqual(LayoutConsensus.projectPositions(of: [cue(.percentage(9), .centered)]).horizontalOffsetPercent, 0)
        let shifted = LayoutConsensus.projectPositions(of: [cue(.percentage(9), .percentage(60), .center)])
        XCTAssertEqual(try XCTUnwrap(shifted.horizontalOffsetPercent), 10.0, accuracy: 0.001)
    }

    /// A flush-left cue is placed by its alignment. Folding that into a global
    /// offset would shift every cue in the project sideways.
    func testFlushAlignmentYieldsNoGlobalOffset() {
        XCTAssertNil(LayoutConsensus.projectPositions(of: [cue(.percentage(9), .leftAligned, .left)])
                        .horizontalOffsetPercent)
    }

    /// Silence is not a request to reset the user's settings: a file that
    /// states no percentage (SRT, or a safe-area DCP) must leave them alone.
    func testAFileThatSaysNothingProposesNothing() {
        let p = LayoutConsensus.projectPositions(of: [cue(.safeArea(.bottom))])
        XCTAssertNil(p.verticalPercent)
        XCTAssertNil(p.lineSpacingPercent)
    }

    func testSingleLineCuesGiveNoLineSpacing() {
        XCTAssertNil(LayoutConsensus.lineSpacing(of: [cue(.percentage(9)), cue(.percentage(9))]))
    }
}
