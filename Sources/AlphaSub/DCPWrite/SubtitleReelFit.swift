import Foundation
import AlphaSubCore

// MARK: - Does the subtitle fit inside its reel?
//
// A cue whose TimeOut runs past the end of its reel is an ERROR at QC:
//
//   ClairMeta  "Subtitle duration coherence with CPL. Subtitle exceed track
//              duration. Subtitle 01:23:37:18 - Track 01:23:36:21 - Reel 2"
//
// The rule it applies (`dcp_check_subtitle.py`) is exact and worth stating,
// because a check that is nearly the same is worse than none — it warns about
// packages that are fine and stays quiet on the one that is not:
//
//     last_tc   = max TimeOut of any cue, in the subtitle's own edit units
//     last_tc_st = last_tc / (subtitle rate ÷ CPL rate)
//     error when last_tc_st > the CPL asset's Duration
//
// Our writer gives the subtitle asset the REEL's duration and writes the cues
// at the composition's edit rate, so the comparison here is the same one in
// simpler terms: the last cue's end, in edit units, against the reel length.
//
// This runs before the package is written. Finding it afterwards means a
// finished export, a QC pass and a re-export — for a cue that is usually a
// few frames long at the tail of a reel.

public enum SubtitleReelFit {

    /// One reel whose subtitles run past its end.
    public struct Overrun: Sendable, Equatable {
        /// 0-based; `reelNumber` is what an operator and ClairMeta both say.
        public let reelIndex: Int
        /// Edit-unit position of the last cue's end.
        public let lastCueEnd: Int
        /// Edit-unit length of the reel — the subtitle asset's Duration.
        public let reelDuration: Int
        /// How many cues end past the reel, not just the last one: a track
        /// pasted a second late has hundreds, and "1 cue" would read as a
        /// rounding slip rather than the misalignment it is.
        public let cueCount: Int
        public let editRate: Int
        /// The CPL's own name, so a multi-version package says which one.
        public let cplName: String

        public var reelNumber: Int { reelIndex + 1 }
        public var overshoot: Int { lastCueEnd - reelDuration }

        /// "01:23:37:18" — how both ClairMeta and a subtitler read a position.
        public static func timecode(_ editUnits: Int, rate: Int) -> String {
            guard rate > 0 else { return "\(editUnits)" }
            let frames = editUnits % rate
            let totalSeconds = editUnits / rate
            return String(format: "%02d:%02d:%02d:%02d",
                          totalSeconds / 3600, (totalSeconds / 60) % 60,
                          totalSeconds % 60, frames)
        }

        /// Says what is wrong, where, and by how much — in the same numbers
        /// the QC report will print, so the two are recognisably one problem.
        ///
        /// Every count is interpolated as a String on purpose: an Int becomes
        /// `%lld` in the catalogue key and the generator has to agree with
        /// Foundation exactly, or the lookup misses and the line ships English
        /// in all six languages.
        public var message: String {
            let last = Self.timecode(lastCueEnd, rate: editRate)
            let end = Self.timecode(reelDuration, rate: editRate)
            // …and named so the catalogue checker reads them as strings too:
            // it classifies by name, and a bare `over` was taken for an Int.
            let countText = "\(cueCount)"
            let reelText = "\(reelNumber)"
            let overshootText = "\(overshoot)"
            let cues = cueCount == 1
                ? String(localized: "1 subtitle")
                : String(localized: "\(countText) subtitles")
            return String(localized: "\(cplName): \(cues) run past the end of reel \(reelText) — the last ends at \(last) but the reel ends at \(end) (\(overshootText) frame(s) over). A validator reports this as an error; trim or retime the tail of that reel.")
        }
    }

    /// Every reel of every version whose cues run past the reel.
    ///
    /// `reelDuration` is asked for rather than derived so this stays a pure
    /// function of what the writer will actually write — the caller passes the
    /// same durations it puts in the CPL.
    public static func overruns(versions: [DCPPackageWriter.SubtitleVersion],
                                editRate: Int,
                                reelDuration: (_ version: DCPPackageWriter.SubtitleVersion,
                                               _ reelIndex: Int) -> Int) -> [Overrun] {
        guard editRate > 0 else { return [] }
        var found: [Overrun] = []
        for version in versions {
            for (index, reel) in version.reels.enumerated() {
                // A passthrough MXF ships as it is and an absent slot has no
                // cues: neither is ours to judge, and re-timing someone else's
                // subtitle file is not what a warning should imply.
                guard !reel.isAbsent, reel.passthroughMXF == nil else { continue }
                let duration = reelDuration(version, index)
                guard duration > 0 else { continue }

                let ends = reel.track.subtitles.map {
                    editUnits(of: $0.endTime, editRate: editRate)
                }
                let over = ends.filter { $0 > duration }
                guard let last = over.max() else { continue }
                found.append(Overrun(reelIndex: index, lastCueEnd: last,
                                     reelDuration: duration, cueCount: over.count,
                                     editRate: editRate, cplName: version.cplName))
            }
        }
        return found
    }

    /// A cue end in the composition's edit units.
    ///
    /// The XML writes the cue's own frame position at the track's own
    /// `TimeCodeRate`, so a track at a different rate from the CPL has to be
    /// converted — which is exactly what ClairMeta does with its
    /// `st_rate / cpl_rate` ratio. Going through seconds is that same
    /// conversion: `totalFrames / trackRate × cplRate`.
    private static func editUnits(of time: Timecode, editRate: Int) -> Int {
        Int((time.seconds * Double(editRate)).rounded())
    }
}
