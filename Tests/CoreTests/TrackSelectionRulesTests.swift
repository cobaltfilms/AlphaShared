import XCTest
@testable import AlphaSubCore

/// Regression tests for the rule behind every whole-track edit — offset,
/// frame-rate relabel, timebase switch, fix gaps. Both bugs pinned here were
/// live in shipped code.
final class TrackSelectionRulesTests: XCTestCase {

    private let a = UUID(), b = UUID(), c = UUID()

    private func tracks(_ spec: [(UUID, Bool)]) -> [TrackSelectionRules.Candidate] {
        spec.map { .init(id: $0.0, isLocked: $0.1) }
    }

    private func target(_ t: [TrackSelectionRules.Candidate],
                        _ sel: Set<UUID>, _ current: Int?) -> [Int] {
        TrackSelectionRules.targetIndices(tracks: t, selectedIDs: sel, currentIndex: current)
    }

    // MARK: Ordinary behaviour

    func testNoSelectionTargetsCurrentTrack() {
        XCTAssertEqual(target(tracks([(a, false), (b, false)]), [], 1), [1])
    }

    func testMultiSelectionTargetsAllSelected() {
        XCTAssertEqual(target(tracks([(a, false), (b, false), (c, false)]), [a, c], 1), [0, 2])
    }

    func testSelectionIsReturnedInDocumentOrderNotSelectionOrder() {
        XCTAssertEqual(target(tracks([(a, false), (b, false), (c, false)]), [c, a], 0), [0, 2])
    }

    // MARK: Bug 1 — stale selection from a previously open document
    //
    // `applyOpened` / `confirmNewProject` / `duplicateDocument` reset
    // `selectedTrackIndex` but not `selectedTrackIDs`, leaving ids that match no
    // live track. Every whole-track action then silently did nothing, while the
    // UI still showed a highlighted row.

    func testStaleSelectionFallsBackToCurrentTrack() {
        let stale: Set<UUID> = [UUID(), UUID()]
        XCTAssertEqual(target(tracks([(a, false), (b, false)]), stale, 1), [1],
                       "ids matching no live track mean nothing is selected")
    }

    func testPartiallyStaleSelectionUsesOnlyTheLiveIDs() {
        XCTAssertEqual(target(tracks([(a, false), (b, false)]), [a, UUID()], 1), [0],
                       "one live id is still a real selection — do not fall back")
    }

    // MARK: Bug 2 — lock bypass
    //
    // Filtering "is selected" and "is unlocked" in one pass made an all-locked
    // selection look identical to a stale one, so it fell through and edited the
    // current track — a track the user had not selected.

    func testAllSelectedTracksLockedYieldsNothing() {
        XCTAssertEqual(target(tracks([(a, true), (b, true), (c, false)]), [a, b], 2), [],
                       "must not fall through and edit the unlocked current track")
    }

    func testLockedTracksAreDroppedFromAMixedSelection() {
        XCTAssertEqual(target(tracks([(a, true), (b, false)]), [a, b], 0), [1])
    }

    func testLockedCurrentTrackYieldsNothing() {
        XCTAssertEqual(target(tracks([(a, true), (b, false)]), [], 0), [])
    }

    // MARK: Bounds

    func testOutOfRangeCurrentIndexYieldsNothing() {
        XCTAssertEqual(target(tracks([(a, false)]), [], 5), [])
        XCTAssertEqual(target(tracks([(a, false)]), [], -1), [])
    }

    func testNilCurrentIndexWithNoSelectionYieldsNothing() {
        XCTAssertEqual(target(tracks([(a, false)]), [], nil), [])
    }

    func testEmptyDocumentYieldsNothing() {
        XCTAssertEqual(target([], [a], 0), [])
        XCTAssertEqual(target([], [], 0), [])
    }

    // MARK: Diagnosis

    func testEmptyReasonDistinguishesLockedSelectionFromLockedCurrentTrack() {
        let t = tracks([(a, true), (b, true), (c, false)])
        XCTAssertEqual(
            TrackSelectionRules.emptyReason(tracks: t, selectedIDs: [a, b], currentIndex: 2),
            .allSelectedTracksLocked)
        XCTAssertEqual(
            TrackSelectionRules.emptyReason(tracks: t, selectedIDs: [], currentIndex: 0),
            .currentTrackLocked)
    }

    func testEmptyReasonReportsNoTrackForAnEmptyDocument() {
        XCTAssertEqual(
            TrackSelectionRules.emptyReason(tracks: [], selectedIDs: [], currentIndex: nil),
            .noTrack)
    }

    /// A stale selection is not a lock problem, so it must not be reported as
    /// one — the user would be told to unlock a track that is already unlocked.
    func testStaleSelectionIsNotReportedAsLocked() {
        let t = tracks([(a, false)])
        XCTAssertEqual(
            TrackSelectionRules.emptyReason(tracks: t, selectedIDs: [UUID()], currentIndex: 0),
            .noTrack)
    }
}
