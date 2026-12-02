import XCTest
@testable import AlphaSubLanguage
import AlphaSubCore

/// The `shotChangeProximity` rule (Netflix timing): a cue boundary should be
/// ON a shot change, 2 frames before it (out-points), or ≥12 frames away.
/// Boundaries 1–11 frames from a cut are flagged. The rule is silent unless
/// a non-empty shot list is passed to the linter.
final class ShotChangeLintTests: XCTestCase {

    private let fr = FrameRate.fps25   // 1 frame = 0.04 s

    /// Frame-precise cue construction (Double seconds → frames truncation in
    /// `Timecode.fromSeconds` would blur the 1-frame distinctions under test).
    private func cue(_ startFrames: Int64, _ endFrames: Int64) -> Subtitle {
        Subtitle(startTime: Timecode(totalFrames: startFrames, frameRate: fr),
                 endTime: Timecode(totalFrames: endFrames, frameRate: fr),
                 textBlocks: [TextBlock(plainText: "Hello there.")])
    }

    private func lint(_ subs: [Subtitle], shots: [Double]?) -> [CueIssue] {
        SubtitleLinter.lint(
            subtitles: subs, trackIndex: 0,
            thresholds: LintThresholds(), languageTag: "en",
            shotChanges: shots
        ).filter { $0.category == .shotChangeProximity }
    }

    // Cut at 10.0 s = frame 250 @ 25 fps.

    // MARK: End boundary

    func testEndFiveFramesBeforeCutIsFlagged() {
        // Cue ends at frame 245 — 5 frames before the cut at frame 250.
        let issues = lint([cue(125, 245)], shots: [10.0])
        XCTAssertEqual(issues.count, 1)
        XCTAssertTrue(issues[0].message.contains("Ends"))
    }

    func testEndExactlyTwoFramesBeforeCutIsClean() {
        // The Netflix convention: OUT two frames ahead of the cut (frame 248).
        let issues = lint([cue(125, 248)], shots: [10.0])
        XCTAssertTrue(issues.isEmpty)
    }

    func testEndOnTheCutIsClean() {
        let issues = lint([cue(125, 250)], shots: [10.0])
        XCTAssertTrue(issues.isEmpty)
    }

    func testEndTwelveFramesAwayIsClean() {
        // Frame 238 — 12 frames before the cut → outside the 1–11 danger zone.
        let issues = lint([cue(125, 238)], shots: [10.0])
        XCTAssertTrue(issues.isEmpty)
    }

    func testEndTwoFramesAfterCutIsFlagged() {
        // 2 frames AFTER the cut is not the convention — only 2 before is.
        let issues = lint([cue(125, 252)], shots: [10.0])
        XCTAssertEqual(issues.count, 1)
    }

    // MARK: Start boundary

    func testStartThreeFramesAfterCutIsFlagged() {
        let issues = lint([cue(253, 375)], shots: [10.0])
        XCTAssertEqual(issues.count, 1)
        XCTAssertTrue(issues[0].message.contains("Starts"))
    }

    func testStartTwoFramesBeforeCutIsFlagged() {
        // The 2-frame allowance applies to out-points only.
        let issues = lint([cue(248, 375)], shots: [10.0])
        XCTAssertEqual(issues.count, 1)
    }

    func testStartOnTheCutIsClean() {
        let issues = lint([cue(250, 375)], shots: [10.0])
        XCTAssertTrue(issues.isEmpty)
    }

    // MARK: Gating

    func testRuleSilentWithoutShotList() {
        XCTAssertTrue(lint([cue(125, 245)], shots: nil).isEmpty)
    }

    func testRuleSilentWithEmptyShotList() {
        XCTAssertTrue(lint([cue(125, 245)], shots: []).isEmpty)
    }

    func testBothBoundariesCanFlagIndependently() {
        // Starts 4 frames after the cut at 10 s AND ends 5 frames before
        // the cut at 20 s (frame 500).
        let issues = lint([cue(254, 495)], shots: [10.0, 20.0])
        XCTAssertEqual(issues.count, 2)
    }

    func testUnsortedShotListIsHandled() {
        let issues = lint([cue(125, 245)], shots: [42.0, 10.0, 30.0])
        XCTAssertEqual(issues.count, 1)
    }

    func testNearestShotChangeBinarySearch() {
        let shots = [1.0, 5.0, 9.0]
        XCTAssertEqual(SubtitleLinter.nearestShotChange(to: 0.0, in: shots), 1.0)
        XCTAssertEqual(SubtitleLinter.nearestShotChange(to: 4.0, in: shots), 5.0)
        XCTAssertEqual(SubtitleLinter.nearestShotChange(to: 2.5, in: shots), 1.0)
        XCTAssertEqual(SubtitleLinter.nearestShotChange(to: 100.0, in: shots), 9.0)
        XCTAssertNil(SubtitleLinter.nearestShotChange(to: 1.0, in: []))
    }
}
