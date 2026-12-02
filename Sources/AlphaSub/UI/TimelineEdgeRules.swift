import Foundation
import AlphaSubCore

/// The rules that govern dragging cue edges on the timeline: trimming one cue
/// moves that cue only, it never runs into its neighbour, and it stops at the
/// project's minimum gap rather than stitching itself to the next cue. Holding
/// \u{2325} turns the drag into a roll instead, taking a stitched neighbour's
/// facing edge along with it.
///
/// Pure functions over a cue list — the view model supplies the track and the
/// project's minimum-gap setting, so the behaviour can be reasoned about (and
/// tested) without a document, a player or a mouse.
public enum TimelineEdgeRules {

    /// What one edge drag is allowed to do, decided once at the start of the
    /// gesture. Freezing it matters: the moment an edge is clamped against its
    /// neighbour it *becomes* touching, and a per-update decision would then
    /// flip the drag into a roll mid-gesture.
    public struct EdgeRollSession: Equatable {
        /// Cue whose facing edge rolls with the dragged one — only ever set for
        /// an explicit \u{2325} roll on a stitched pair.
        public var neighbourID: UUID?
        /// Distance to preserve between the two edges (frames) while rolling.
        public var gapFrames: Int64
        /// Hard clamp for an IN drag — never earlier than this.
        public var lowerLimitFrames: Int64?
        /// Hard clamp for an OUT drag — never later than this.
        public var upperLimitFrames: Int64?

        public init(neighbourID: UUID? = nil, gapFrames: Int64 = 0,
                    lowerLimitFrames: Int64? = nil, upperLimitFrames: Int64? = nil) {
            self.neighbourID = neighbourID
            self.gapFrames = gapFrames
            self.lowerLimitFrames = lowerLimitFrames
            self.upperLimitFrames = upperLimitFrames
        }
    }

    // MARK: - Neighbours

    /// Nearest cue starting before `subtitles[index]`.
    static func previous(of subtitles: [Subtitle], index: Int) -> Subtitle? {
        let cue = subtitles[index]
        return subtitles.enumerated()
            .filter { $0.offset != index && $0.element.startTime.totalFrames < cue.startTime.totalFrames }
            .max { $0.element.startTime.totalFrames < $1.element.startTime.totalFrames }?.element
    }

    /// Nearest cue starting after `subtitles[index]`.
    static func next(of subtitles: [Subtitle], index: Int) -> Subtitle? {
        let cue = subtitles[index]
        return subtitles.enumerated()
            .filter { $0.offset != index && $0.element.startTime.totalFrames > cue.startTime.totalFrames }
            .min { $0.element.startTime.totalFrames < $1.element.startTime.totalFrames }?.element
    }

    // MARK: - Drag session

    /// Work out the rules for dragging one edge of `subtitles[index]`.
    ///
    /// A plain drag trims the cue it grabbed and nothing else: the neighbour
    /// stays where the subtitler put it, and the edge stops
    /// `stitchToleranceFrames` (the project's minimum gap) short of it, so a
    /// trim can't leave the pair stitched — the same frame ending one cue and
    /// starting the next. A cue that is already closer than that keeps its
    /// current position as the limit, so touching an edge never yanks imported
    /// material apart; the clamp only stops it getting worse.
    ///
    /// `rollNeighbour` (⌥ held at grab time) asks for a roll edit instead: if
    /// the two facing edges are stitched — within `stitchToleranceFrames` of
    /// each other, so butted cues and cues at exactly the house gap both count
    /// — the neighbour's facing edge travels with the dragged one, preserving
    /// the joint.
    public static func session(subtitles: [Subtitle], index: Int, isStart: Bool,
                               stitchToleranceFrames: Int64,
                               rollNeighbour: Bool) -> EdgeRollSession {
        guard subtitles.indices.contains(index) else { return EdgeRollSession() }
        let cue = subtitles[index]
        let tol = max(0, stitchToleranceFrames)
        var session = EdgeRollSession()

        if isStart {
            guard let prev = previous(of: subtitles, index: index) else { return session }
            let gap = cue.startTime.totalFrames - prev.endTime.totalFrames
            if rollNeighbour, gap >= 0, gap <= tol {
                session.neighbourID = prev.id
                session.gapFrames = gap
                // Leave the neighbour at least one frame of its own.
                session.lowerLimitFrames = prev.startTime.totalFrames + 1 + gap
            } else {
                // Stop at the house gap, never past where the cue already is.
                session.lowerLimitFrames = min(prev.endTime.totalFrames + tol,
                                               cue.startTime.totalFrames)
            }
        } else {
            guard let next = next(of: subtitles, index: index) else { return session }
            let gap = next.startTime.totalFrames - cue.endTime.totalFrames
            if rollNeighbour, gap >= 0, gap <= tol {
                session.neighbourID = next.id
                session.gapFrames = gap
                session.upperLimitFrames = next.endTime.totalFrames - 1 - gap
            } else {
                session.upperLimitFrames = max(next.startTime.totalFrames - tol,
                                               cue.endTime.totalFrames)
            }
        }
        return session
    }

    // MARK: - Clamps

    /// Clamp a proposed start frame so the cue neither inverts nor runs into
    /// the cue before it. Used where there is no drag session (the "set IN at
    /// playhead" command), which never rolls a neighbour.
    public static func clampedStart(_ frames: Int64, subtitles: [Subtitle], index: Int) -> Int64 {
        guard subtitles.indices.contains(index) else { return frames }
        let cue = subtitles[index]
        var f = min(frames, cue.endTime.totalFrames - 1)
        if let prev = previous(of: subtitles, index: index) {
            f = max(f, min(prev.endTime.totalFrames, cue.startTime.totalFrames))
        }
        return max(0, f)
    }

    /// Clamp a proposed end frame so the cue neither inverts nor runs into the
    /// cue after it.
    public static func clampedEnd(_ frames: Int64, subtitles: [Subtitle], index: Int) -> Int64 {
        guard subtitles.indices.contains(index) else { return frames }
        let cue = subtitles[index]
        var f = max(frames, cue.startTime.totalFrames + 1)
        if let next = next(of: subtitles, index: index) {
            f = min(f, max(next.startTime.totalFrames, cue.endTime.totalFrames))
        }
        return f
    }

    /// How far a group of cues may shift before hitting the cues staying put.
    /// Both values are non-negative; `Int64.max` means "unconstrained".
    public static func moveRoom(subtitles: [Subtitle],
                                movingIDs: Set<UUID>) -> (back: Int64, forward: Int64) {
        let statics = subtitles.filter { !movingIDs.contains($0.id) }
        guard !statics.isEmpty else { return (Int64.max, Int64.max) }
        var back = Int64.max
        var forward = Int64.max
        for cue in subtitles where movingIDs.contains(cue.id) {
            if let prev = statics.filter({ $0.startTime.totalFrames <= cue.startTime.totalFrames })
                .max(by: { $0.endTime.totalFrames < $1.endTime.totalFrames }) {
                back = min(back, max(0, cue.startTime.totalFrames - prev.endTime.totalFrames))
            }
            if let next = statics.filter({ $0.startTime.totalFrames >= cue.startTime.totalFrames })
                .min(by: { $0.startTime.totalFrames < $1.startTime.totalFrames }) {
                forward = min(forward, max(0, next.startTime.totalFrames - cue.endTime.totalFrames))
            }
        }
        return (back, forward)
    }
}
