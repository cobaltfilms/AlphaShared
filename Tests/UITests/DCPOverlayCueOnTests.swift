import XCTest
import AlphaSubCore
@testable import AlphaSubUI

/// Which cues the player's overlay draws at a clock reading.
final class DCPOverlayCueOnTests: XCTestCase {

    private func cue(_ start: Int64, _ end: Int64, _ text: String) -> Subtitle {
        Subtitle(startTime: Timecode(totalFrames: start, frameRate: .fps24),
                 endTime: Timecode(totalFrames: end, frameRate: .fps24),
                 textBlocks: [TextBlock(plainText: text)])
    }

    /// AlphaDCP, 2026-11-23: a reel-local track on reel 2, which starts at
    /// frame 1597. Parked on the first frame of cue #6 or #7 the overlay drew
    /// nothing; on #5's it drew #5.
    func testAReelLocalCueIsDrawnOnItsFirstFrame() {
        let cues = [cue(72 * 24 + 19, 75 * 24 + 7, "#5"),
                    cue(75 * 24 + 12, 77 * 24 + 12, "#6"),
                    cue(77 * 24 + 15, 80 * 24 + 5, "#7")]
        let reelOffset = 1597.0 / 24
        for c in cues {
            let first = Double(1597 + Int(c.startTime.totalFrames)) / 24
            let on = DCPRenderedSubtitleOverlay.cuesOn(cues, at: first, timeOffset: reelOffset)
            XCTAssertEqual(on.map(\.plainText), [c.plainText], "parked on the first frame of \(c.plainText)")
            let before = DCPRenderedSubtitleOverlay.cuesOn(cues, at: first - 1.0 / 24, timeOffset: reelOffset)
            XCTAssertFalse(before.map(\.plainText).contains(c.plainText), "\(c.plainText) a frame early")
            let out = Double(1597 + Int(c.endTime.totalFrames)) / 24
            XCTAssertFalse(DCPRenderedSubtitleOverlay.cuesOn(cues, at: out, timeOffset: reelOffset)
                .map(\.plainText).contains(c.plainText), "\(c.plainText) on the frame it ends on")
        }
    }

    /// Back-to-back cues never share a frame, and never leave one empty.
    func testBackToBackCuesHandOverOnOneFrame() {
        let cues = [cue(100, 150, "A"), cue(150, 200, "B")]
        for reelStart in [0, 1597, 43_211] {
            let offset = Double(reelStart) / 24
            for frame in 100..<200 {
                let on = DCPRenderedSubtitleOverlay.cuesOn(cues, at: Double(reelStart + frame) / 24, timeOffset: offset)
                XCTAssertEqual(on.map(\.plainText), [frame < 150 ? "A" : "B"], "frame \(frame), reel at \(reelStart)")
            }
        }
    }
}
