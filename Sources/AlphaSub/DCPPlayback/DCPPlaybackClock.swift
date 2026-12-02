import Foundation

// MARK: - DCP playback timing (pure, testable)
//
// The scheduling maths for the Grok player, kept free of AVFoundation so it can
// be unit-tested: mapping a wall/audio clock to a frame index, and choosing the
// prefetch window that keeps the decode-ahead cache warm without thrashing.

public struct DCPPlaybackClock: Sendable {
    public let fps: Double
    public let frameCount: Int

    public init(fps: Double, frameCount: Int) {
        self.fps = fps > 0 ? fps : 24
        self.frameCount = max(0, frameCount)
    }

    /// Total duration in seconds.
    public var duration: Double { Double(frameCount) / fps }

    /// The 0-based frame index shown at `time` seconds, clamped to the reel.
    ///
    /// With a millionth of a frame of give: `time(ofFrame:)` does not always
    /// multiply back to a whole number. Frame 29 at 25 fps is 1.16 s, and
    /// 1.16 × 25 computes to 28.999999999999996 — floored as it stood, the
    /// picture parked on frame 29 showed frame 28, and so for one frame in
    /// twenty-two at 25 and 50 fps and one in sixty at 30 and 60 (never at
    /// 24 or 48, which is why it went unseen). The transport hands over
    /// exactly such times after every seek and frame step.
    public func frameIndex(at time: Double) -> Int {
        guard frameCount > 0 else { return 0 }
        let raw = Int((max(0, time) * fps + 1e-6).rounded(.down))
        return min(max(0, raw), frameCount - 1)
    }

    /// The presentation time (seconds) of a frame's first field.
    public func time(ofFrame index: Int) -> Double {
        Double(index) / fps
    }

    /// Indices to prefetch given the current playhead frame and direction:
    /// mostly ahead when playing forward, a small pad behind for tiny
    /// back-steps. Returns a contiguous clamped range.
    public func prefetchWindow(around frame: Int,
                               ahead: Int,
                               behind: Int) -> ClosedRange<Int>? {
        guard frameCount > 0 else { return nil }
        let lo = min(max(0, frame - max(0, behind)), frameCount - 1)
        let hi = min(max(0, frame + max(0, ahead)), frameCount - 1)
        return lo <= hi ? lo...hi : nil
    }
}

/// Tracks which frame the display loop believes is on screen, and whether a
/// frame whose fetch came back empty should be asked for again.
///
/// The loop marks a frame as "handled" BEFORE the fetch, because the fetch is
/// async and the marker is what stops every later tick re-requesting the same
/// index. The cost is that a fetch which fails leaves the loop believing it has
/// done its job while the screen still holds the PREVIOUS frame, and no later
/// tick ever asks again. While the playhead keeps moving that self-heals within
/// a frame or two — which is why dragging the playhead always looked right —
/// but a parked playhead makes exactly one request, which is why stepping cue
/// to cue with the arrow keys could sit on the previous picture indefinitely.
///
/// Pure, so the rule can be tested without a decoder: see DCPFramePresentationTests.
public struct DCPFramePresentation: Sendable, Equatable {
    /// The frame the loop has committed to; -1 means "nothing claimed".
    public private(set) var current: Int = -1
    private var retryFrame: Int = -1
    private var retryCount: Int = 0

    /// How many times one frame may be re-requested. A cancelled decode — the
    /// normal outcome when a jump drops the work queued for the old position —
    /// succeeds on the next attempt, so the retry is cheap; a genuinely
    /// undecodable frame must not spin the loop at tick rate forever.
    public static let maxRetries = 3

    public init() {}

    /// True when this tick should fetch `frame`.
    public mutating func shouldFetch(_ frame: Int, force: Bool) -> Bool {
        guard force || frame != current else { return false }
        current = frame
        return true
    }

    /// A fetch came back empty. Returns true if the frame was reopened, so the
    /// next tick asks again.
    public mutating func noteFailure(of frame: Int) -> Bool {
        guard current == frame else { return false }   // a newer target owns it
        if retryFrame != frame { retryFrame = frame; retryCount = 0 }
        guard retryCount < Self.maxRetries else { return false }
        retryCount += 1
        current = -1
        return true
    }

    /// A frame reached the screen.
    public mutating func notePresented(_ frame: Int) {
        if retryFrame == frame { retryFrame = -1; retryCount = 0 }
    }

    /// A new output layer needs a frame pushed into it regardless of position.
    public mutating func invalidate() { current = -1 }

    /// True while `frame` is still the frame the loop is waiting on.
    public func isCurrent(_ frame: Int) -> Bool { current == frame }
}

// MARK: - Decode window planning (pure, testable)

/// Which way the playhead is travelling through the frames.
public enum DCPTravelDirection: Sendable, Equatable {
    case forward
    case reverse
}

/// What the display loop asks of the frame source when the playhead moves:
/// which frames to have decoding, in which order, and whether work queued for
/// an older position should be dropped first.
public struct DCPDecodeWindow: Sendable, Equatable {
    /// The frame under the playhead.
    public let frame: Int
    /// Frames to arm above `frame` (higher indices).
    public let ahead: Int
    /// Frames to arm below `frame` (lower indices).
    public let behind: Int
    /// The move was a jump or a change of direction: drop in-flight decodes
    /// outside the window before arming it.
    public let cancelStale: Bool
    /// The direction the window leads in. `.forward` whenever parked.
    public let direction: DCPTravelDirection

    /// The window, not clamped to the reel.
    public var range: ClosedRange<Int> { (frame - behind)...(frame + ahead) }
}

/// Decides the decode window for each move of the playhead.
///
/// The window is lopsided on purpose — sixteen frames in front of the
/// playhead, two behind — because the frames about to be shown are the ones
/// worth decoding early. "In front" used to mean "higher index", always. Run
/// backwards, the playhead then walks into the two-frame side: every frame it
/// needs is armed 80 ms before it is due, which is less than a decode takes,
/// while sixteen frames it has just left are kept warm. The jump test had the
/// same slant (four frames back is a seek, sixteen forward is not), so a
/// reverse shuttle fast enough to cover five frames between ticks was treated
/// as a seek on every tick and cancelled its own work.
///
/// So the lead follows the direction of travel. Forward, every decision is
/// what it was. Parked, likewise: a symmetric pad, and the forward jump test.
///
/// Direction comes from the clock's rate when the host supplies one. When it
/// does not — the follower clock reports a time and whether it is advancing,
/// and nothing else — it is read from the frames themselves: two successive
/// moves against the current direction turn it round. One is not enough: a
/// seek backwards during forward play is exactly one move against, and must
/// stay a seek.
public struct DCPDecodeWindowPlanner: Sendable, Equatable {
    /// Frames armed in the direction of travel while playing.
    public static let lead = 16
    /// Frames kept on the side the playhead came from while playing.
    public static let trail = 2
    /// Frames armed either side of a parked playhead.
    public static let parkedPad = 6
    /// Furthest move in the direction of travel that is still normal advance.
    public static let advanceTolerance = 16
    /// Furthest move against the direction of travel that is not a seek.
    public static let backstepTolerance = 4
    /// Successive moves against the current direction that turn it round.
    public static let flipThreshold = 2

    /// The direction the window currently leads in.
    public private(set) var direction: DCPTravelDirection = .forward
    private var lastFrame = -1
    private var opposingMoves = 0

    public init() {}

    /// The window for this tick, or nil when the playhead has not moved since
    /// the last one — scanning the window is actor traffic that competes with
    /// the visible-frame fetch at tick rate.
    ///
    /// - Parameters:
    ///   - frame: the frame under the playhead now.
    ///   - lastClaimed: the frame the loop last committed to showing
    ///     (`DCPFramePresentation.current`), -1 for none.
    ///   - playing: whether the clock is advancing by itself.
    ///   - rate: the clock's signed rate when known; nil to infer direction.
    public mutating func plan(frame: Int,
                              lastClaimed: Int,
                              playing: Bool,
                              rate: Double? = nil) -> DCPDecodeWindow? {
        guard frame != lastFrame else { return nil }
        let previous = lastFrame
        lastFrame = frame

        let before = direction
        updateDirection(from: previous, to: frame, playing: playing, rate: rate)
        // Parking is not a turn: the lead left over from a shuttle is allowed
        // to land, as the forward lead always has been when play stops.
        let turned = playing && direction != before

        let jumped: Bool
        if lastClaimed < 0 {
            jumped = false
        } else if direction == .forward {
            jumped = frame < lastClaimed - Self.backstepTolerance
                || frame > lastClaimed + Self.advanceTolerance
        } else {
            jumped = frame > lastClaimed + Self.backstepTolerance
                || frame < lastClaimed - Self.advanceTolerance
        }

        let ahead: Int, behind: Int
        if !playing {
            ahead = Self.parkedPad
            behind = Self.parkedPad
        } else if direction == .forward {
            ahead = Self.lead
            behind = Self.trail
        } else {
            ahead = Self.trail
            behind = Self.lead
        }
        // A turn leaves the old lead queued on what is now the trailing side,
        // in front of the frames the new direction needs.
        return DCPDecodeWindow(frame: frame, ahead: ahead, behind: behind,
                               cancelStale: jumped || turned, direction: direction)
    }

    private mutating func updateDirection(from previous: Int, to frame: Int,
                                          playing: Bool, rate: Double?) {
        // Parked there is no direction of travel: a scrub goes both ways, and
        // the next play must start from the forward default it always had.
        guard playing else {
            direction = .forward
            opposingMoves = 0
            return
        }
        if let rate, rate.isFinite, rate != 0 {
            direction = rate < 0 ? .reverse : .forward
            opposingMoves = 0
            return
        }
        guard previous >= 0 else { return }
        let delta = frame - previous
        if (delta > 0) == (direction == .forward) {
            opposingMoves = 0
            return
        }
        // A long move against the direction is a seek, not travel.
        guard abs(delta) <= Self.advanceTolerance else { return }
        opposingMoves += 1
        if opposingMoves >= Self.flipThreshold {
            direction = direction == .forward ? .reverse : .forward
            opposingMoves = 0
        }
    }
}
