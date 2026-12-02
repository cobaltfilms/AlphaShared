import XCTest
@testable import AlphaSubDCPPlayback

/// The rule that decides which frame the DCP display loop is waiting on, and
/// whether a frame whose fetch came back empty gets asked for again.
final class DCPFramePresentationTests: XCTestCase {

    /// THE BUG, in one test.
    ///
    /// Stepping cue to cue with the arrow keys parks the playhead, so the loop
    /// makes exactly ONE request for the target frame. The marker that stops
    /// every later tick re-requesting the same index is set BEFORE the fetch,
    /// so a fetch that failed used to leave the loop believing it had done its
    /// job — with the previous picture still on screen and nothing that would
    /// ever ask again. Dragging the playhead hid it, because a moving playhead
    /// asks for a different frame a moment later and that one lands.
    func testFailedFetchOnAParkedPlayheadIsRetried() {
        var p = DCPFramePresentation()
        XCTAssertTrue(p.shouldFetch(500, force: false))

        // The fetch came back empty and the playhead has not moved.
        XCTAssertTrue(p.noteFailure(of: 500), "a failed frame must be reopened")

        // The very next tick asks for the same frame again, rather than
        // returning early and leaving frame 499 on screen for ever.
        XCTAssertTrue(p.shouldFetch(500, force: false),
                      "the next tick must re-request the frame that failed")
    }

    /// Without a cap, an undecodable frame would be re-requested at tick rate
    /// (60+ Hz) for as long as the playhead sits on it.
    func testRetriesAreBounded() {
        var p = DCPFramePresentation()
        for attempt in 1...DCPFramePresentation.maxRetries {
            XCTAssertTrue(p.shouldFetch(500, force: false))
            XCTAssertTrue(p.noteFailure(of: 500), "attempt \(attempt) should reopen")
        }
        XCTAssertTrue(p.shouldFetch(500, force: false))
        XCTAssertFalse(p.noteFailure(of: 500), "must give up after the cap")
        XCTAssertFalse(p.shouldFetch(500, force: false),
                       "a frame past its retry cap must not be re-requested")
    }

    /// A late failure for a frame the operator has already moved past must not
    /// reopen anything — the newer target owns the marker.
    func testStaleFailureDoesNotDisturbANewerTarget() {
        var p = DCPFramePresentation()
        XCTAssertTrue(p.shouldFetch(500, force: false))
        XCTAssertTrue(p.shouldFetch(900, force: false))   // jumped on

        XCTAssertFalse(p.noteFailure(of: 500), "stale failure must be ignored")
        XCTAssertTrue(p.isCurrent(900), "the newer target must still be claimed")
        XCTAssertFalse(p.shouldFetch(900, force: false),
                       "and must not be re-requested while still in flight")
    }

    /// A success clears the retry budget, so a frame that failed once and then
    /// landed is not left one attempt from being abandoned next time.
    func testSuccessResetsTheRetryBudget() {
        var p = DCPFramePresentation()
        for _ in 1...DCPFramePresentation.maxRetries {
            XCTAssertTrue(p.shouldFetch(500, force: false))
            XCTAssertTrue(p.noteFailure(of: 500))
        }
        XCTAssertTrue(p.shouldFetch(500, force: false))
        p.notePresented(500)

        // Coming back to the same frame later gets a full budget again.
        XCTAssertTrue(p.shouldFetch(700, force: false))
        XCTAssertTrue(p.shouldFetch(500, force: false))
        XCTAssertTrue(p.noteFailure(of: 500), "budget should have been reset")
    }

    /// A parked playhead redraws nothing, so a newly attached layer (full
    /// screen, a detached window) would stay black until something moved.
    func testInvalidateForcesAFreshFrameIntoANewLayer() {
        var p = DCPFramePresentation()
        XCTAssertTrue(p.shouldFetch(500, force: false))
        XCTAssertFalse(p.shouldFetch(500, force: false))

        p.invalidate()
        XCTAssertTrue(p.shouldFetch(500, force: false),
                      "a new layer must be fed the current frame")
    }

    /// `force` is how a colour-treatment change re-pushes the parked frame.
    func testForceReFetchesTheClaimedFrame() {
        var p = DCPFramePresentation()
        XCTAssertTrue(p.shouldFetch(500, force: false))
        XCTAssertFalse(p.shouldFetch(500, force: false))
        XCTAssertTrue(p.shouldFetch(500, force: true))
    }
}
