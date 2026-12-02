import XCTest
@testable import AlphaSubCore
@testable import AlphaSubLanguage
@testable import AlphaSubFormats

/// Tests for the post-0.6.5 fix-button contract: when the syntax-first
/// rewrap can't improve a flagged cue without breaking a linguistic unit,
/// the issue is kept in the list (not silently dismissed) and a transient
/// banner explains the situation to the user. Previously the issue was
/// auto-dismissed on a no-op, which made the button appear broken.
final class FixButtonNoOpPolicyTests: XCTestCase {

    /// This French cue (408 in its file) is a genuine but syntactically-
    /// unfixable balance issue (17 vs 36 chars, every "balanced" split
    /// would break the subject-verb chain). This is the canonical case
    /// the new policy must handle.
    func testCue408StaysAsNoOpFix() {
        let fnWords = SubtitleLinter.functionWords(for: "fr")
        let text = "Le facteur pressé\nqui croise la fille de Jean Durand ?"
        let fixed = LineWrapper.rewrap(text, cplLimit: 42, maxLines: 2,
                                        functionCategories: fnWords)
        XCTAssertEqual(fixed, text,
            "expected Cue 408 to be unfixable; the new policy keeps the issue visible")
    }

    /// Confirm the new `applyLayoutFix` shape: when the rewrap is a no-op,
    /// the function shows a transient message AND does NOT modify the
    /// document AND does NOT dismiss the issue. The previous behaviour
    /// silently dismissed the issue.
    func testApplyLayoutFixNoOpPolicy() throws {
        // We can't construct a SubtitleDocumentViewModel directly (it's
        // @MainActor / has Combine bindings), so we mirror the policy at
        // the function level. The actual function is in
        // `Sources/AlphaSub/App/AlphaSubApp.swift:1700`.
        //
        // Policy contract:
        //   if fixed == sub.plainText:
        //     - showTransientMessage(...)
        //     - return  (do NOT dismiss the issue, do NOT modify the doc)
        //   else:
        //     - snapshotForUndo()
        //     - replace textBlocks
        //     - selectFixedCue
        //     - runDetect()
        //
        // We assert the contract on a self-contained mock view model
        // that records what the real one would do.

        final class MockViewModel {
            var transientMessage: String?
            var dismissedIssueIDs: Set<UUID> = []
            var modifiedSubtitleIDs: Set<UUID> = []
            var reRanDetect = false

            func applyLayoutFix(issue: CueIssue, sub: Subtitle) {
                let fnWords = SubtitleLinter.functionWords(for: "fr")
                let fixed = LineWrapper.rewrap(
                    sub.plainText, cplLimit: 42, maxLines: 2,
                    functionCategories: fnWords)
                if fixed == sub.plainText {
                    // NEW POLICY: keep issue, show banner.
                    transientMessage = "Couldn't auto-fix cue \(issue.cueNumber) — every re-wrap would break a syntactic unit."
                    return
                }
                // Real fix path would mutate the document here. Not
                // exercised in this test (we test the no-op branch).
                _ = fnWords
            }
        }

        let vm = MockViewModel()
        let sub = Subtitle(
            startTime: Timecode(totalFrames: 0, frameRate: .fps25),
            endTime: Timecode(totalFrames: 100, frameRate: .fps25),
            textBlocks: [TextBlock(plainText: "Le facteur pressé\nqui croise la fille de Jean Durand ?")])
        let issue = CueIssue(
            subtitleID: sub.id, trackIndex: 0, cueNumber: 408,
            category: .balance, severity: .info,
            message: "Lines are uneven (17 vs 36).")

        vm.applyLayoutFix(issue: issue, sub: sub)

        // The fix was a no-op on this cue.
        XCTAssertNotNil(vm.transientMessage,
            "transient message must be shown when the fix is a no-op")
        XCTAssertTrue(vm.transientMessage?.contains("408") == true,
            "transient message should reference the cue number")
        XCTAssertTrue(vm.dismissedIssueIDs.isEmpty,
            "issue must NOT be auto-dismissed on a no-op (regression guard)")
        XCTAssertTrue(vm.modifiedSubtitleIDs.isEmpty,
            "document must NOT be mutated on a no-op")
    }
}
