import XCTest
import AppKit
@testable import AlphaSubUI

/// The Classic timeline following the playhead. At rest the playhead may come
/// within 10 % of either edge; while the picture runs it is held in the
/// middle, so the cues coming up are on screen.
@MainActor
final class WaveformFollowTests: XCTestCase {

    /// 100 s of a 600 s programme, from 200 s.
    private func start(_ playhead: Double, _ direction: Float) -> Double? {
        WaveformDrawingView.followedStart(playhead: playhead, visibleStart: 200, visibleDuration: 100,
                                          totalDuration: 600, direction: direction)
    }

    func testAtRestThePlayheadMayComeWithinTenPercentOfAnEdge() {
        XCTAssertNil(start(280, 0))
        XCTAssertNil(start(290, 0), "exactly on the margin")
        XCTAssertEqual(start(295, 0), 205)
        XCTAssertEqual(start(205, 0), 195)
        XCTAssertEqual(start(599, 0), 500)
    }

    func testPlayingHoldsThePlayheadInTheMiddle() {
        XCTAssertNil(start(230, 1), "left half: the playhead walks")
        XCTAssertNil(start(250, 1), "exactly in the middle")
        XCTAssertEqual(start(251, 1), 201)
        XCTAssertEqual(start(295, 2), 245, "fast forward too")
        XCTAssertEqual(start(590, 1), 500, "the end of the programme stops the window")
        XCTAssertEqual(start(205, 1), 195, "a jump back keeps the ordinary margin on that side")
        XCTAssertNil(start(270, -1), "reverse: the right half is free")
        XCTAssertEqual(start(249, -1), 199)
    }

    /// Reported 2026-11-18: the Classic timeline never followed the playhead,
    /// at any margin. The host observes the engine and writes the same time
    /// into the view before the timer reads it, so the timer never saw the
    /// playhead move.
    func testTheWindowFollowsEvenWhenTheHostAlreadyWroteTheTime() {
        let view = WaveformDrawingView(frame: NSRect(x: 0, y: 0, width: 1000, height: 100))
        view.totalDuration = 600
        view.visibleStart = 200
        view.visibleDuration = 100
        view.directionProvider = { 1 }
        var starts: [Double] = []
        let followed = expectation(description: "the window follows")
        view.onZoomPan = { start, duration in
            starts.append(start)
            XCTAssertEqual(duration, 100, "never changes the zoom")
            followed.fulfill()
        }
        view.follow(time: 240, now: 1_000)
        view.currentTime = 260    // the host's update lands before the tick
        view.follow(time: 260, now: 1_000)
        wait(for: [followed], timeout: 2)
        XCTAssertEqual(starts, [210])
        XCTAssertEqual(view.visibleStart, 210,
                       "moved in the frame that draws the playhead, not after a round trip")
    }

    /// Reported 2026-11-18: playing, the playhead did not move evenly, it
    /// oscillated. The host wrote the engine's published time — up to a tick
    /// older than the view's own clock — between ticks, so the playhead was
    /// drawn a frame back and then forth again.
    func testTheHostTimeCountsOnlyUntilTheViewHasItsOwnClock() {
        let view = WaveformDrawingView(frame: NSRect(x: 0, y: 0, width: 1000, height: 100))
        view.takeHostTime(5)
        XCTAssertEqual(view.currentTime, 5, "before the first tick the host's time is all there is")
        view.follow(time: 6, now: 1_000)
        view.takeHostTime(5.97)
        XCTAssertEqual(view.currentTime, 6, "an older published time never pulls the playhead back")
    }

    /// The playhead stays in the middle frame after frame: the window and the
    /// playhead come from the same reading of the clock.
    func testPlayingTheDrawnPlayheadStaysInTheMiddle() {
        let view = WaveformDrawingView(frame: NSRect(x: 0, y: 0, width: 1000, height: 100))
        view.totalDuration = 600
        view.visibleStart = 200
        view.visibleDuration = 100
        view.directionProvider = { 1 }
        view.follow(time: 250, now: 1_000)
        for frame in 1...120 {
            let time = 250 + Double(frame) / 60
            view.follow(time: time, now: 1_000)
            XCTAssertEqual((view.currentTime - view.visibleStart) / view.visibleDuration, 0.5, accuracy: 1e-9,
                           "frame \(frame)")
        }
    }

    func testAPlayheadAtRestDoesNotPullThePannedWindowBack() {
        let view = WaveformDrawingView(frame: NSRect(x: 0, y: 0, width: 1000, height: 100))
        view.totalDuration = 600
        view.visibleStart = 400    // panned away from a playhead at 250
        view.visibleDuration = 100
        var calls = 0
        view.onZoomPan = { _, _ in calls += 1 }
        view.follow(time: 250, now: 1_000)
        view.follow(time: 250, now: 1_000)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(calls, 0)
    }

    /// A timeline torn down with its window is freed, and its display link
    /// stops: the view stops the link when it leaves its window, and the
    /// link's target holds the view only weakly besides.
    func testATimelineTornDownWithItsWindowIsFreed() {
        weak var weakView: WaveformDrawingView?
        autoreleasepool {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let view = WaveformDrawingView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
            window.contentView = view
            weakView = view
            window.close()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertNil(weakView, "the display link kept the view alive")
    }

    /// The follow tells a host that keeps the window in published state
    /// through `onFollow`, so it can store it without announcing it; a host
    /// that passes none hears of it through `onZoomPan`.
    func testTheFollowIsToldApartFromAZoomOrAPan() {
        let view = WaveformDrawingView(frame: NSRect(x: 0, y: 0, width: 1000, height: 100))
        view.totalDuration = 600
        view.visibleStart = 200
        view.visibleDuration = 100
        view.directionProvider = { 1 }
        var followed: [Double] = [], zoomed: [Double] = []
        view.onFollow = { start, _ in followed.append(start) }
        view.onZoomPan = { start, _ in zoomed.append(start) }
        view.follow(time: 250, now: 1_000)
        view.follow(time: 260, now: 1_000)
        XCTAssertEqual(followed, [210])
        XCTAssertEqual(zoomed, [])
        view.onFollow = nil
        view.follow(time: 270, now: 1_000)
        XCTAssertEqual(zoomed, [220])
    }
}
