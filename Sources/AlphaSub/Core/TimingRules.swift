import Foundation

/// The "Fix Gaps & Timing" pass, as a pure function over a track's cues.
///
/// The rule this encodes is narrower than it looks, and the narrowing was
/// learned the hard way — see ``fixTiming(_:frameRate:gapFrames:minFrames:maxFrames:options:)``.
/// It lived on the view model, where the delivery specs it enforces could not be
/// tested against; here it takes cues in and gives cues back.
public enum TimingRules {

    /// Which corrections the pass should apply. Each maps to a checkbox in the
    /// Fix Timing sheet, so the user picks exactly what runs rather than getting
    /// all of it (issue #34).
    public struct Options: Equatable {
        /// Extend cues that are on screen too briefly.
        public var fixMinDuration: Bool
        /// Keep the minimum gap, and remove overlaps.
        public var enforceGaps: Bool
        /// Shorten cues that stay on screen too long.
        public var fixMaxDuration: Bool
        /// Pull apart cues that are stitched together — the out-point sitting
        /// on the next cue's in-point — so they get the full minimum gap.
        /// Only meaningful alongside `enforceGaps`.
        ///
        /// On by default: a stitched pair puts the same frame at the end of one
        /// cue and the start of the next, which is what the delivery specs mean
        /// by "no gap" (easyDCP: "Timed Text Spots shall have … a gap of at
        /// least two frames inbetween each other"). Turn it off for a house
        /// style that butts cues deliberately.
        public var separateStitched: Bool
        /// Give cues that are read too fast the time their text needs, where
        /// there is room for it. Off unless asked for: it needs a limit, which
        /// the callers that predate it do not pass.
        public var fixReadingSpeed: Bool

        public init(fixMinDuration: Bool = true,
                    enforceGaps: Bool = true,
                    fixMaxDuration: Bool = false,
                    separateStitched: Bool = true,
                    fixReadingSpeed: Bool = false) {
            self.fixMinDuration = fixMinDuration
            self.enforceGaps = enforceGaps
            self.fixMaxDuration = fixMaxDuration
            self.separateStitched = separateStitched
            self.fixReadingSpeed = fixReadingSpeed
        }

        public var isEmpty: Bool { !fixMinDuration && !enforceGaps && !fixMaxDuration && !fixReadingSpeed }
    }

    /// Outcome of a pass.
    public struct Result: Equatable {
        /// Cues whose out-point moved.
        public var changed: Int
        /// Cues still under the minimum duration afterwards, because the
        /// following cue starts too soon to make room. Counted rather than
        /// hidden — the silent failure behind issue #36.
        public var unresolvedShort: Int
        /// Cues that still don't have the full gap to the next one afterwards,
        /// because pulling the out-point back any further would collapse the
        /// cue. Counted for the same reason as `unresolvedShort`.
        public var unresolvedGap: Int
        /// Cues still read faster than the limit afterwards: the following
        /// cue, or the maximum duration, leaves no room for the time their
        /// text needs. Only shortening the text, or moving the next cue, can
        /// settle those — and saying nothing about them is what made the pass
        /// look broken (AlphaSUB #84).
        public var unresolvedFast: Int

        public init(changed: Int = 0, unresolvedShort: Int = 0, unresolvedGap: Int = 0,
                    unresolvedFast: Int = 0) {
            self.changed = changed
            self.unresolvedShort = unresolvedShort
            self.unresolvedGap = unresolvedGap
            self.unresolvedFast = unresolvedFast
        }

        /// Cues the pass could not bring fully into line.
        public var unresolved: Int { unresolvedShort + unresolvedGap + unresolvedFast }
    }

    /// What is wrong with a track's timing as it stands, counted per rule —
    /// what the pass has to work on, before any of it is chosen.
    public struct Census: Equatable {
        /// Cues under the minimum duration.
        public var short: Int = 0
        /// Cues over the maximum duration.
        public var long: Int = 0
        /// Cues read faster than the limit.
        public var fast: Int = 0
        /// Cues that overlap the next one, or leave it less than the minimum
        /// gap — stitched pairs apart.
        public var tightGaps: Int = 0
        /// Cues whose out-point sits on the next cue's in-point.
        public var stitched: Int = 0

        public init() {}
    }

    /// The characters a reader has to get through: the cue's text as the
    /// list shows it, line breaks included. The list's CPS column counts them
    /// that way, and the pass has to satisfy the number on screen.
    public static func readingLength(of subtitle: Subtitle) -> Int {
        subtitle.plainText.count
    }

    /// The fewest frames in which `subtitle` is read at `maxCPS` or slower.
    public static func framesToRead(_ subtitle: Subtitle, maxCPS: Double, frameRate: FrameRate) -> Int64 {
        guard maxCPS > 0 else { return 0 }
        let exact = Double(readingLength(of: subtitle)) * frameRate.value / maxCPS
        return Int64((exact - 1e-9).rounded(.up))
    }

    /// Whether a cue of `frames` frames is read faster than `maxCPS`.
    static func isReadTooFast(_ subtitle: Subtitle, frames: Int64, maxCPS: Double?, frameRate: FrameRate) -> Bool {
        guard let maxCPS, maxCPS > 0 else { return false }
        return frames < framesToRead(subtitle, maxCPS: maxCPS, frameRate: frameRate)
    }

    /// Count what is out of line, rule by rule. Mutates nothing.
    public static func census(_ subtitles: [Subtitle],
                              frameRate: FrameRate,
                              gapFrames: Int,
                              minFrames: Int64,
                              maxFrames: Int64,
                              maxCPS: Double? = nil) -> Census {
        var census = Census()
        let gapF = Int64(max(0, gapFrames))
        for i in subtitles.indices {
            let start = subtitles[i].startTime.totalFrames
            let frames = subtitles[i].endTime.totalFrames - start
            if frames < minFrames { census.short += 1 }
            if frames > maxFrames { census.long += 1 }
            if isReadTooFast(subtitles[i], frames: frames, maxCPS: maxCPS, frameRate: frameRate) { census.fast += 1 }
            guard i + 1 < subtitles.count else { continue }
            let gap = subtitles[i + 1].startTime.totalFrames - subtitles[i].endTime.totalFrames
            if gap == 0 { census.stitched += 1 }
            else if gap < gapF { census.tightGaps += 1 }
        }
        return census
    }

    /// Recompute out-points for one track's cues. Returns the new cues and what
    /// the pass did; the caller decides whether to preview or apply.
    ///
    /// Only out-points move — in-points are the subtitler's timing decisions and
    /// are never touched — and a cue is never collapsed below one frame. A cue
    /// whose successor starts at or before it (two cues shown together, or an
    /// unsorted track) is not shortened at all: it is counted as unresolved.
    ///
    /// The subtle part is what "a legal gap" means, and it has moved once. The
    /// pass used to treat a STITCHED pair — one cue's out-point sitting on the
    /// next cue's in-point, gap 0 — as legal and leave it alone, on the theory
    /// that specs allow either a butt or a full gap. They don't: a stitched
    /// pair shows the same frame as the last frame of one cue and the first
    /// frame of the next, and the delivery specs ask for real separation
    /// (easyDCP: "Timed Text Spots shall have a minimum duration of 15 frames
    /// and a gap of at least two frames inbetween each other"). So with
    /// `separateStitched` on — the default — anything from an overlap up to
    /// `gapFrames - 1` is opened to the full gap, and only a gap already at or
    /// above the minimum is left alone. Turning the option off restores the
    /// old butt-preserving behaviour for a house style that wants it.
    ///
    /// Reading speed is one more reason to extend an out-point, and obeys the
    /// same limits as the minimum duration: a cue read faster than `maxCPS`
    /// is given the frames its text needs, then held back by the maximum
    /// duration (when that correction is on) and by the gap to the next cue.
    /// Where that leaves it still too fast, it is counted.
    public static func fixTiming(_ subtitles: [Subtitle],
                                 frameRate: FrameRate,
                                 gapFrames: Int,
                                 minFrames: Int64,
                                 maxFrames: Int64,
                                 maxCPS: Double? = nil,
                                 options: Options) -> (subtitles: [Subtitle], result: Result) {
        var subs = subtitles
        var result = Result()
        let gapF = Int64(max(0, gapFrames))

        for i in subs.indices {
            let start = subs[i].startTime.totalFrames
            let end = subs[i].endTime.totalFrames
            var desired = end

            // Extend to the minimum duration…
            if options.fixMinDuration { desired = max(desired, start + minFrames) }
            // …and to the time the text takes to read…
            if options.fixReadingSpeed, let maxCPS, maxCPS > 0 {
                desired = max(desired, start + framesToRead(subs[i], maxCPS: maxCPS, frameRate: frameRate))
            }
            // …cap over-long cues…
            if options.fixMaxDuration { desired = min(desired, start + maxFrames) }
            // …then clamp so the gap to the next cue is LEGAL (see above).
            var nextStart: Int64? = nil
            var cannotSeparate = false
            if options.enforceGaps, i + 1 < subs.count,
               subs[i + 1].startTime.totalFrames - gapF < start + 1 {
                // The next cue starts at or before this one, or so soon after
                // that no out-point leaves both a cue and a gap. That is two
                // cues meant to be on screen together (dialogue below, a sign
                // above) or a track out of order — not a gap to open. Pulling
                // the out-point back used to cut the cue down to one frame;
                // it is left as it is and reported instead.
                cannotSeparate = true
            } else if options.enforceGaps, i + 1 < subs.count {
                let ns = subs[i + 1].startTime.totalFrames
                nextStart = ns
                // The floor below which the gap is wrong. With
                // `separateStitched` off a stitched pair (gap exactly 0) is
                // still accepted, so only a positive-but-too-small gap and a
                // real overlap are corrected.
                let gap = ns - desired
                let stitchedIsLegal = !options.separateStitched
                if gap < 0 || (gap == 0 && !stitchedIsLegal) || (gap > 0 && gap < gapF) {
                    if gap < 0 && stitchedIsLegal && ns - end == 0 {
                        // Was already butted before the pass and butts are
                        // allowed: a min-duration extension must not force it
                        // apart, so put it back where it was.
                        desired = ns
                    } else {
                        desired = ns - gapF
                    }
                }
            }

            if desired < start + 1 { desired = start + 1 }   // never collapse a cue

            // Either clamp can leave a cue short of what it was supposed to
            // reach — surface it instead of failing silently.
            if options.fixMinDuration && (desired - start) < minFrames {
                result.unresolvedShort += 1
            }
            if let ns = nextStart, options.separateStitched, gapF > 0, ns - desired < gapF {
                result.unresolvedGap += 1
            }
            if cannotSeparate { result.unresolvedGap += 1 }
            if options.fixReadingSpeed,
               isReadTooFast(subs[i], frames: desired - start, maxCPS: maxCPS, frameRate: frameRate) {
                result.unresolvedFast += 1
            }
            if desired != end {
                subs[i].endTime = Timecode(totalFrames: desired, frameRate: frameRate)
                result.changed += 1
            }
        }
        return (subs, result)
    }
}
