import XCTest
import AlphaSubCore

/// Finding the cues that depart from the project. Once a DCP import stops
/// marking every cue custom, the exceptions are the interesting ones — and on
/// a 2000-cue feature they are unfindable by scrolling.
final class CueFilterTests: XCTestCase {

    private func cue(custom: Bool = false, styled: Bool = false, coloured: Bool = false) -> Subtitle {
        var segment = TextSegment(text: "Cue", style: styled ? .italic : [])
        if coloured { segment.color = .yellow }
        return Subtitle(startTime: Timecode(h: 0, m: 0, s: 0, f: 0, frameRate: .fps24),
                        endTime: Timecode(h: 0, m: 0, s: 2, f: 0, frameRate: .fps24),
                        textBlocks: [TextBlock(segments: [segment])],
                        useCustomPosition: custom)
    }

    /// Formatting is derived from the runs themselves — italic, or a colour of
    /// the cue's own — so no stored flag can disagree with what is on screen.
    func testCustomFormattingIsDerivedFromTheRuns() {
        XCTAssertFalse(cue().hasCustomFormatting)
        XCTAssertTrue(cue(styled: true).hasCustomFormatting)
        XCTAssertTrue(cue(coloured: true).hasCustomFormatting)
    }

    func testEachFilterSelectsItsOwnKind() {
        let cues = [cue(),                          // 0 ordinary
                    cue(custom: true),              // 1 moved
                    cue(styled: true),              // 2 italicised
                    cue(custom: true, styled: true)]// 3 both
        XCTAssertEqual(CueFilter.all.rows(in: cues), [0, 1, 2, 3])
        XCTAssertEqual(CueFilter.customPosition.rows(in: cues), [1, 3])
        XCTAssertEqual(CueFilter.customFormatting.rows(in: cues), [2, 3])
        XCTAssertEqual(CueFilter.anyCustom.rows(in: cues), [1, 2, 3])
    }

    /// Rows are indices into the track, not a re-numbered list: the "#" column
    /// must still say 327, and the GAP colour must still be measured against
    /// the cue that really precedes it.
    func testRowsAreTrackIndices() {
        var cues = Array(repeating: cue(), count: 400)
        cues[326] = cue(styled: true)
        XCTAssertEqual(CueFilter.customFormatting.rows(in: cues), [326])
    }

    func testCountsAreReportedPerFilter() {
        let cues = [cue(), cue(custom: true), cue(styled: true), cue(custom: true, styled: true)]
        let counts = CueFilter.counts(in: cues)
        XCTAssertEqual(counts[.all], 4)
        XCTAssertEqual(counts[.customPosition], 2)
        XCTAssertEqual(counts[.customFormatting], 2)
        XCTAssertEqual(counts[.anyCustom], 3)
    }

    func testEmptyTrackFiltersToNothing() {
        XCTAssertEqual(CueFilter.anyCustom.rows(in: []), [])
        XCTAssertEqual(CueFilter.counts(in: [])[.all], 0)
    }
}
