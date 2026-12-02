import XCTest
@testable import AlphaSubDCPPlayback

/// The rule that decides which frames the DCP display loop keeps decoding
/// around the playhead, and when a move counts as a seek.
final class DCPDecodeWindowPlannerTests: XCTestCase {

    // MARK: Harness

    /// What `DCPDisplayLoop.render` did before the planner existed, verbatim.
    /// Forward and parked decisions must still be exactly these.
    private struct LegacyLoop {
        var lastPrefetchFrame = -1
        mutating func decide(frame: Int, last: Int, playing: Bool)
            -> (ahead: Int, behind: Int, cancelStale: Bool)? {
            guard frame != lastPrefetchFrame else { return nil }
            let jumped = last >= 0 && (frame < last - 4 || frame > last + 16)
            lastPrefetchFrame = frame
            return (playing ? 16 : 6, playing ? 2 : 6, jumped)
        }
    }

    /// The loop's two pure halves driven together, the way `render` drives
    /// them: plan the window, then claim the frame.
    private struct Loop {
        var planner = DCPDecodeWindowPlanner()
        var presentation = DCPFramePresentation()

        mutating func tick(_ frame: Int, playing: Bool, rate: Double? = nil) -> DCPDecodeWindow? {
            let window = planner.plan(frame: frame, lastClaimed: presentation.current,
                                      playing: playing, rate: rate)
            _ = presentation.shouldFetch(frame, force: false)
            return window
        }

        /// Runs the clock at `rate` from `start` (seconds) for `seconds`,
        /// ticking at `hz` like the display timer, and returns every window
        /// planned.
        mutating func run(from start: Double, rate: Double, seconds: Double,
                          fps: Double = 24, hz: Double = 60,
                          supplyRate: Bool = false) -> [DCPDecodeWindow] {
            let clock = DCPPlaybackClock(fps: fps, frameCount: 100_000)
            var out: [DCPDecodeWindow] = []
            for i in 0...Int(seconds * hz) {
                let t = start + rate * Double(i) / hz
                if let w = tick(clock.frameIndex(at: t), playing: true,
                                rate: supplyRate ? rate : nil) {
                    out.append(w)
                }
            }
            return out
        }
    }

    // MARK: Forward and parked are what they were

    /// Forward play at 1×–4×, isolated seeks either way in the middle of it,
    /// and parked scrubbing in both directions: every decision identical to
    /// the code this replaced.
    func testForwardAndParkedDecisionsMatchTheOldLoop() {
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func next(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(n))
        }
        var loop = Loop()
        var legacy = LegacyLoop()
        var frame = 5_000
        var compared = 0
        for segment in 0..<400 {
            let playing = segment % 2 == 0
            var lastWasBackward = false
            for _ in 0..<(10 + next(40)) {
                if playing {
                    // Normal advance (0–4 frames a tick covers 1×–4× with a
                    // late tick), with the odd seek. Never two backward moves
                    // running: that is a reverse shuttle, tested below.
                    let roll = next(30)
                    if roll == 0, !lastWasBackward {
                        frame -= 1 + next(300); lastWasBackward = true
                    } else if roll == 1 {
                        frame += 17 + next(300); lastWasBackward = false
                    } else {
                        let step = next(5)
                        frame += step
                        if step > 0 { lastWasBackward = false }
                    }
                } else {
                    frame += next(61) - 30      // a scrub goes both ways
                }
                frame = max(0, frame)
                let last = loop.presentation.current
                let old = legacy.decide(frame: frame, last: last, playing: playing)
                let new = loop.tick(frame, playing: playing)
                XCTAssertEqual(new == nil, old == nil)
                guard let old, let new else { continue }
                compared += 1
                XCTAssertEqual(new.ahead, old.ahead)
                XCTAssertEqual(new.behind, old.behind)
                XCTAssertEqual(new.cancelStale, old.cancelStale,
                               "frame \(frame) after \(last), playing \(playing)")
                XCTAssertEqual(new.direction, .forward)
            }
        }
        XCTAssertGreaterThan(compared, 5_000)
    }

    func testAPlayheadThatHasNotMovedPlansNothing() {
        var loop = Loop()
        XCTAssertNotNil(loop.tick(100, playing: true))
        XCTAssertNil(loop.tick(100, playing: true))
        XCTAssertNil(loop.tick(100, playing: false))
    }

    // MARK: Reverse

    /// THE BUG, as the loop saw it: a clock running backwards got the forward
    /// window — sixteen frames kept warm where the playhead had been, two
    /// where it was going.
    func testReverseSteadyStateLeadsDownwardsAndIsNotASeek() {
        for rate in [-1.0, -2.0, -4.0] {
            var loop = Loop()
            let windows = loop.run(from: 600, rate: rate, seconds: 5)
            XCTAssertGreaterThan(windows.count, 100)

            // Direction is inferred here, so the first two moves are spent
            // finding it out; the turn itself re-arms once.
            let turn = windows.firstIndex { $0.direction == .reverse }
            XCTAssertEqual(turn, 2, "rate \(rate)")
            XCTAssertTrue(windows[2].cancelStale, "the turn drops the forward lead")

            for w in windows.dropFirst(3) {
                XCTAssertEqual(w.direction, .reverse)
                XCTAssertEqual(w.behind, 16, "the lead is below the playhead")
                XCTAssertEqual(w.ahead, 2)
                XCTAssertFalse(w.cancelStale, "rate \(rate): frame \(w.frame) read as a seek")
            }
        }
    }

    /// Every frame the playhead reaches was inside an earlier window by the
    /// full lead — which is the point of having one.
    func testEveryReverseFrameWasArmedALeadEarlier() {
        var loop = Loop()
        let windows = loop.run(from: 600, rate: -1, seconds: 5)
        for (i, w) in windows.enumerated().dropFirst(20) {
            let earlier = windows[i - 14]
            XCTAssertTrue(earlier.range.contains(w.frame),
                          "frame \(w.frame) was not armed 14 frames ahead of time")
        }
    }

    /// With the rate supplied there is nothing to find out.
    func testASuppliedRateSetsTheDirectionAtOnce() {
        var loop = Loop()
        let windows = loop.run(from: 600, rate: -2, seconds: 2, supplyRate: true)
        XCTAssertTrue(windows.allSatisfy { $0.direction == .reverse && $0.behind == 16 })
        XCTAssertTrue(windows[0].cancelStale, "the first reverse window drops whatever led forwards")
        XCTAssertFalse(windows.dropFirst().contains { $0.cancelStale })
    }

    /// A late tick at 4× covers many frames. Up to the lead it is still
    /// travel, as sixteen frames forward always was.
    func testAReverseStallWithinTheLeadIsNotASeek() {
        var loop = Loop()
        _ = loop.run(from: 600, rate: -1, seconds: 1)
        let at = loop.presentation.current
        XCTAssertEqual(loop.tick(at - 16, playing: true)?.cancelStale, false)
    }

    // MARK: Seeks are still seeks

    func testASeekIsDetectedEitherWayInReverse() {
        func settled() -> (Loop, Int) {
            var loop = Loop()
            _ = loop.run(from: 600, rate: -1, seconds: 1)
            return (loop, loop.presentation.current)
        }
        var (a, at) = settled()
        XCTAssertEqual(a.tick(at - 17, playing: true)?.cancelStale, true, "past the lead")
        (a, at) = settled()
        XCTAssertEqual(a.tick(at - 500, playing: true)?.cancelStale, true)
        (a, at) = settled()
        XCTAssertEqual(a.tick(at + 5, playing: true)?.cancelStale, true, "past the trail")
        (a, at) = settled()
        XCTAssertEqual(a.tick(at + 500, playing: true)?.cancelStale, true)
        (a, at) = settled()
        XCTAssertEqual(a.tick(at + 4, playing: true)?.cancelStale, false, "a small back-step")
    }

    func testASeekIsDetectedEitherWayForward() {
        func settled() -> (Loop, Int) {
            var loop = Loop()
            _ = loop.run(from: 20, rate: 1, seconds: 1)
            return (loop, loop.presentation.current)
        }
        var (a, at) = settled()
        XCTAssertEqual(a.tick(at + 17, playing: true)?.cancelStale, true)
        (a, at) = settled()
        XCTAssertEqual(a.tick(at - 5, playing: true)?.cancelStale, true)
        (a, at) = settled()
        XCTAssertEqual(a.tick(at + 16, playing: true)?.cancelStale, false)
        (a, at) = settled()
        XCTAssertEqual(a.tick(at - 4, playing: true)?.cancelStale, false)
    }

    /// One move against the direction is a seek, not a turn: the window must
    /// go on leading the way the film is playing.
    func testASeekAgainstTheDirectionDoesNotTurnIt() {
        var loop = Loop()
        _ = loop.run(from: 20, rate: 1, seconds: 1)
        let at = loop.presentation.current

        let seek = loop.tick(at - 3, playing: true)      // small enough to be travel
        XCTAssertEqual(seek?.direction, .forward)
        let resumed = loop.tick(at - 2, playing: true)
        XCTAssertEqual(resumed?.direction, .forward)
        XCTAssertEqual(resumed?.ahead, 16)

        // Likewise a seek forwards during a reverse shuttle.
        var back = Loop()
        _ = back.run(from: 600, rate: -1, seconds: 1)
        let from = back.presentation.current
        XCTAssertEqual(back.tick(from + 3, playing: true)?.direction, .reverse)
        XCTAssertEqual(back.tick(from + 2, playing: true)?.behind, 16)
    }

    /// A long jump against the direction is never evidence of a turn, however
    /// many there are.
    func testRepeatedLongSeeksBackDoNotTurnForwardPlay() {
        var loop = Loop()
        _ = loop.run(from: 600, rate: 1, seconds: 1)
        var at = loop.presentation.current
        for _ in 0..<5 {
            at -= 200
            let w = loop.tick(at, playing: true)
            XCTAssertEqual(w?.direction, .forward)
            XCTAssertEqual(w?.cancelStale, true)
        }
    }

    // MARK: Changing direction

    /// J then L, and back, without a pause in between: the window turns round
    /// on the second frame each time, and the turn drops the stale lead once.
    func testTurningRoundReArmsOnce() {
        var loop = Loop()
        let forward = loop.run(from: 100, rate: 1, seconds: 2)
        XCTAssertTrue(forward.allSatisfy { $0.direction == .forward && !$0.cancelStale })

        // Half a frame in, so the first tick of each run is the frame the
        // last one ended on rather than a rounding accident either side.
        let t1 = (Double(loop.presentation.current) + 0.5) / 24
        let reverse = loop.run(from: t1, rate: -1, seconds: 2)
        XCTAssertEqual(reverse.map(\.direction).prefix(3), [.forward, .reverse, .reverse])
        XCTAssertEqual(reverse.filter(\.cancelStale).count, 1)
        XCTAssertTrue(reverse[1].cancelStale)
        XCTAssertEqual(reverse.last?.behind, 16)

        let t2 = (Double(loop.presentation.current) + 0.5) / 24
        let again = loop.run(from: t2, rate: 2, seconds: 2)
        XCTAssertEqual(again.map(\.direction).prefix(3), [.reverse, .forward, .forward])
        XCTAssertEqual(again.filter(\.cancelStale).count, 1)
        XCTAssertTrue(again[1].cancelStale)
        XCTAssertEqual(again.last?.ahead, 16)
        XCTAssertEqual(again.last?.behind, 2)
    }

    /// What the transport actually does between J and L is park. Parking
    /// forgets the direction, so play afterwards starts exactly as it always
    /// has — forward window from its first frame, nothing cancelled.
    func testParkingForgetsTheDirection() {
        var loop = Loop()
        _ = loop.run(from: 600, rate: -1, seconds: 1)
        XCTAssertEqual(loop.planner.direction, .reverse)
        let at = loop.presentation.current

        let parked = loop.tick(at - 1, playing: false)
        XCTAssertEqual(parked?.direction, .forward)
        XCTAssertEqual(parked?.ahead, 6)
        XCTAssertEqual(parked?.behind, 6)
        XCTAssertEqual(parked?.cancelStale, false)

        let play = loop.tick(at, playing: true)
        XCTAssertEqual(play?.direction, .forward)
        XCTAssertEqual(play?.ahead, 16)
        XCTAssertEqual(play?.behind, 2)
        XCTAssertEqual(play?.cancelStale, false)
    }

    // MARK: Parked

    /// Dragging the playhead backwards is not a reverse shuttle: the pad stays
    /// symmetric and the jump test stays the one scrubbing has always had.
    func testScrubbingBackwardsWhileParkedIsUnchanged() {
        var loop = Loop()
        _ = loop.tick(1_000, playing: false)
        for frame in stride(from: 999, through: 900, by: -1) {
            let w = loop.tick(frame, playing: false)
            XCTAssertEqual(w?.ahead, 6)
            XCTAssertEqual(w?.behind, 6)
            XCTAssertEqual(w?.direction, .forward)
            XCTAssertEqual(w?.cancelStale, false)
        }
        XCTAssertEqual(loop.tick(895, playing: false)?.cancelStale, true, "five back is a jump")
        XCTAssertEqual(loop.tick(911, playing: false)?.cancelStale, false, "sixteen on is not")
        XCTAssertEqual(loop.tick(928, playing: false)?.cancelStale, true)
    }

    /// The stepped shuttle (a parked clock seeked back a second at a time) is
    /// a run of jumps, and each one must clear the work queued for the last.
    func testASteppedShuttleIsARunOfSeeks() {
        var loop = Loop()
        _ = loop.tick(2_400, playing: false)
        for frame in stride(from: 2_376, through: 2_000, by: -24) {
            let w = loop.tick(frame, playing: false)
            XCTAssertEqual(w?.cancelStale, true)
            XCTAssertEqual(w?.behind, 6)
        }
    }
}
