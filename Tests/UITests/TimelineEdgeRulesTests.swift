import XCTest
import AlphaSubCore
@testable import AlphaSubUI

/// The timeline's cue-edge rules: a trim moves one cue and stops at the house
/// gap; only an explicit \u{2325} roll takes the neighbour with it.
final class TimelineEdgeRulesTests: XCTestCase {

    private let fr = FrameRate.fps25

    /// A cue occupying `[start, end)` in frames.
    private func cue(_ start: Int64, _ end: Int64) -> Subtitle {
        Subtitle(startTime: Timecode(totalFrames: start, frameRate: fr),
                 endTime: Timecode(totalFrames: end, frameRate: fr),
                 textBlocks: [TextBlock(plainText: "x")])
    }

    // MARK: - \u{2325} rolls a stitched joint

    func testStitchedInPointRollsPreviousOut() {
        // 100–200 | 200–300: butted together, so an \u{2325} drag on the second
        // cue's IN must take the first cue's OUT with it.
        let subs = [cue(100, 200), cue(200, 300)]
        let s = TimelineEdgeRules.session(subtitles: subs, index: 1, isStart: true,
                                          stitchToleranceFrames: 4, rollNeighbour: true)
        XCTAssertEqual(s.neighbourID, subs[0].id)
        XCTAssertEqual(s.gapFrames, 0)
        // The neighbour keeps at least one frame: start 100 + 1 + gap 0.
        XCTAssertEqual(s.lowerLimitFrames, 101)
    }

    func testStitchedOutPointRollsNextIn() {
        let subs = [cue(100, 200), cue(200, 300)]
        let s = TimelineEdgeRules.session(subtitles: subs, index: 0, isStart: false,
                                          stitchToleranceFrames: 4, rollNeighbour: true)
        XCTAssertEqual(s.neighbourID, subs[1].id)
        XCTAssertEqual(s.gapFrames, 0)
        XCTAssertEqual(s.upperLimitFrames, 299)   // next.end 300 − 1 − gap 0
    }

    func testHouseGapCountsAsStitchedAndIsPreserved() {
        // 100–200 | 204–300 with a 4-frame project gap: still one joint.
        let subs = [cue(100, 200), cue(204, 300)]
        let s = TimelineEdgeRules.session(subtitles: subs, index: 1, isStart: true,
                                          stitchToleranceFrames: 4, rollNeighbour: true)
        XCTAssertEqual(s.neighbourID, subs[0].id)
        XCTAssertEqual(s.gapFrames, 4)
        XCTAssertEqual(s.lowerLimitFrames, 105)   // prev.start 100 + 1 + gap 4
    }

    func testGapWiderThanToleranceIsNotStitched() {
        let subs = [cue(100, 200), cue(220, 300)]
        let s = TimelineEdgeRules.session(subtitles: subs, index: 1, isStart: true,
                                          stitchToleranceFrames: 4, rollNeighbour: true)
        XCTAssertNil(s.neighbourID)
        XCTAssertEqual(s.lowerLimitFrames, 204)   // prev.end 200 + house gap 4
    }

    /// The bug this replaced: trimming a stitched cue dragged its neighbour
    /// along, as if the two were welded. A plain drag moves one cue only — and
    /// stops the house gap short of the neighbour, so the trim can't put the
    /// pair back together.
    func testPlainTrimMovesOneCueAndKeepsTheHouseGap() {
        let subs = [cue(100, 200), cue(200, 300)]
        let inDrag = TimelineEdgeRules.session(subtitles: subs, index: 1, isStart: true,
                                               stitchToleranceFrames: 4, rollNeighbour: false)
        XCTAssertNil(inDrag.neighbourID)
        XCTAssertEqual(inDrag.lowerLimitFrames, 200,
                       "already stitched — the clamp holds it there, it doesn't shove it")

        // A cue with room keeps 4 frames clear of its neighbour.
        let roomy = [cue(100, 200), cue(240, 300)]
        let outDrag = TimelineEdgeRules.session(subtitles: roomy, index: 0, isStart: false,
                                                stitchToleranceFrames: 4, rollNeighbour: false)
        XCTAssertNil(outDrag.neighbourID)
        XCTAssertEqual(outDrag.upperLimitFrames, 236)   // next.start 240 − gap 4
    }

    func testFirstAndLastCuesAreUnconstrainedOnTheOpenSide() {
        let subs = [cue(100, 200), cue(300, 400)]
        let first = TimelineEdgeRules.session(subtitles: subs, index: 0, isStart: true,
                                              stitchToleranceFrames: 4, rollNeighbour: true)
        XCTAssertNil(first.lowerLimitFrames)
        let last = TimelineEdgeRules.session(subtitles: subs, index: 1, isStart: false,
                                            stitchToleranceFrames: 4, rollNeighbour: true)
        XCTAssertNil(last.upperLimitFrames)
    }

    /// An already-overlapping import must not be yanked apart by simply
    /// touching one of its edges — the clamp only stops it worsening.
    func testExistingOverlapIsNotForciblyRepaired() {
        let subs = [cue(100, 250), cue(200, 300)]   // 50 frames of overlap
        let s = TimelineEdgeRules.session(subtitles: subs, index: 1, isStart: true,
                                          stitchToleranceFrames: 4, rollNeighbour: true)
        XCTAssertNil(s.neighbourID)
        XCTAssertEqual(s.lowerLimitFrames, 200)     // where it already is
    }

    // MARK: - Clamps

    func testClampedStartStopsAtPreviousOutAndNeverInverts() {
        let subs = [cue(100, 200), cue(220, 300)]
        XCTAssertEqual(TimelineEdgeRules.clampedStart(150, subtitles: subs, index: 1), 200)
        XCTAssertEqual(TimelineEdgeRules.clampedStart(250, subtitles: subs, index: 1), 250)
        // Past its own OUT → one frame before it.
        XCTAssertEqual(TimelineEdgeRules.clampedStart(400, subtitles: subs, index: 1), 299)
        XCTAssertEqual(TimelineEdgeRules.clampedStart(-50, subtitles: subs, index: 0), 0)
    }

    func testClampedEndStopsAtNextInAndNeverInverts() {
        let subs = [cue(100, 200), cue(220, 300)]
        XCTAssertEqual(TimelineEdgeRules.clampedEnd(260, subtitles: subs, index: 0), 220)
        XCTAssertEqual(TimelineEdgeRules.clampedEnd(210, subtitles: subs, index: 0), 210)
        XCTAssertEqual(TimelineEdgeRules.clampedEnd(50, subtitles: subs, index: 0), 101)
    }

    // MARK: - Group moves

    func testMoveRoomIsBoundedByStaticNeighbours() {
        let subs = [cue(100, 200), cue(300, 400), cue(500, 600)]
        let room = TimelineEdgeRules.moveRoom(subtitles: subs, movingIDs: [subs[1].id])
        XCTAssertEqual(room.back, 100)      // 300 − 200
        XCTAssertEqual(room.forward, 100)   // 500 − 400
    }

    func testMovingEverythingIsUnconstrained() {
        let subs = [cue(100, 200), cue(300, 400)]
        let room = TimelineEdgeRules.moveRoom(subtitles: subs, movingIDs: Set(subs.map(\.id)))
        XCTAssertEqual(room.back, Int64.max)
        XCTAssertEqual(room.forward, Int64.max)
    }

    func testMoveRoomTakesTheTightestConstraintInTheGroup() {
        // Moving cues 0 and 2 around static cue 1: cue 2 has only 20 frames of
        // room backwards, cue 0 has 100 — the group is limited by the tighter.
        let subs = [cue(100, 200), cue(300, 400), cue(420, 500)]
        let room = TimelineEdgeRules.moveRoom(subtitles: subs,
                                              movingIDs: [subs[0].id, subs[2].id])
        XCTAssertEqual(room.back, 20)       // 420 − 400
        XCTAssertEqual(room.forward, 100)   // 300 − 200
    }
}
