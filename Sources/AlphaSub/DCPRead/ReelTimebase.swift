import Foundation
import AlphaSubCore

// MARK: - Where a subtitle track's cue times are measured from
//
// A multi-reel DCP is edited reel-locally: each reel's cues restart at that
// reel's own zero (the easyDCP reel view, and what ST 428-7 asks a reel's
// timed-text asset to declare). Playback, however, is one continuous
// composition — so a reel-2 cue stored at 00:02:00 has to be drawn, played
// and burned in at reel-2-start + 2 minutes, or every cue after reel 1 runs
// one reel-1 duration early.
//
// The rules live here, not on the view model, for one reason: this is the
// arithmetic that decides whether a subtitle appears over the right shot, and
// the app target has no tests. The same reason `TimelineEdgeRules` sits
// outside the SwiftUI layer.
//
// The non-obvious rule is the last one. A track can arrive knowing it is
// reel-local (the DCP reader and AlphaSUB's own reel assignment both stamp
// `dcp_reel_local`), but an AlphaDCP handoff track need not: over there the
// binding lives on the SUBTITLE SOURCE, not on the track, and only the track
// crosses the bridge. AlphaDCP now stamps the binding onto the outgoing track
// (`SubtitleHandoff.stamped`), so this is the fallback for handoffs written
// before it did — and a handoff can outlive a session, so the fallback stays.
// What does cross with it is the composition, whose reel
// still names the track in its subtitle slot — and in AlphaDCP a reel slot
// only ever names a reel-local source (`DCPProjectStore.assign` sets both
// spellings; `bind(to: .compositionTime)` vacates the slot). So a slot
// naming a track that carries NO reel stamp of its own is a foreign
// reel-local binding, and is honoured as one. A track that carries the reel
// INDEX but not the flag is the opposite case, and stays composition-time:
// that is AlphaSUB's own reel editor recording which reel a
// composition-time track feeds, which must not shift anything.

public enum ReelTimebase {

    /// A track's place on the composition timeline.
    public struct Assignment: Equatable, Sendable {
        /// Index into the compositions array the assignment was resolved in.
        public let compositionIndex: Int
        /// 0-based reel.
        public let reelIndex: Int
        /// The reel's start on the composition timeline, in seconds.
        public let startSeconds: Double

        public init(compositionIndex: Int, reelIndex: Int, startSeconds: Double) {
            self.compositionIndex = compositionIndex
            self.reelIndex = reelIndex
            self.startSeconds = startSeconds
        }
    }

    // MARK: Assignment

    /// The reel this track belongs to, and where that reel starts.
    ///
    /// The stamp on the TRACK wins, so the assignment is permanent: it
    /// survives another track being pointed at the same reel slot, reel-editor
    /// edits, re-selection and save/open. Only a track with no stamp falls
    /// back to searching the compositions' subtitle slots.
    public static func assignment(for track: Track,
                                  in compositions: [DCPComposition]) -> Assignment? {
        stampedAssignment(for: track, in: compositions)
            ?? slotAssignment(for: track, in: compositions)
    }

    /// The assignment the track carries in its own metadata, if any.
    static func stampedAssignment(for track: Track,
                                  in compositions: [DCPComposition]) -> Assignment? {
        guard !compositions.isEmpty,
              let raw = track.metadata[DCPPackageReader.reelIndexMetadataKey],
              let reelIndex = Int(raw) else { return nil }
        // A stamp naming a composition that was not handed over (an AlphaDCP
        // handoff only carries the CPLs whose essence is still on disk) is not
        // resolvable here — return nil so the reel's own subtitle slot gets a
        // say before falling back to the main composition.
        if let named = track.metadata[DCPPackageReader.reelCompositionMetadataKey] {
            guard let index = compositions.firstIndex(where: { $0.uuid.uuidString == named })
            else { return nil }
            return offsetAssignment(compositionIndex: index, reelIndex: reelIndex,
                                    in: compositions)
        }
        return offsetAssignment(compositionIndex: 0, reelIndex: reelIndex, in: compositions)
    }

    /// The assignment implied by a composition reel naming this track in its
    /// subtitle slot.
    static func slotAssignment(for track: Track,
                               in compositions: [DCPComposition]) -> Assignment? {
        for (compositionIndex, composition) in compositions.enumerated() {
            for (reelIndex, reel) in composition.reels.enumerated()
            where reel.subtitle?.sourceTrackID == track.id {
                return offsetAssignment(compositionIndex: compositionIndex,
                                        reelIndex: reelIndex, in: compositions)
            }
        }
        return nil
    }

    private static func offsetAssignment(compositionIndex: Int, reelIndex: Int,
                                         in compositions: [DCPComposition]) -> Assignment? {
        guard compositions.indices.contains(compositionIndex) else { return nil }
        let composition = compositions[compositionIndex]
        guard composition.reels.indices.contains(reelIndex),
              composition.editRate > 0 else { return nil }
        return Assignment(compositionIndex: compositionIndex, reelIndex: reelIndex,
                          startSeconds: Double(composition.reelOffsets[reelIndex])
                            / composition.editRate)
    }

    // MARK: Timing model

    /// Whether the track's cue times are measured from its reel's zero rather
    /// than the composition's.
    ///
    /// See the note at the top of this file for why a slot binding counts and
    /// a bare reel-index stamp does not.
    public static func isReelLocal(_ track: Track,
                                   in compositions: [DCPComposition]) -> Bool {
        if track.metadata[DCPPackageReader.reelLocalMetadataKey] == "1" { return true }
        if track.metadata[DCPPackageReader.reelIndexMetadataKey] != nil { return false }
        return slotAssignment(for: track, in: compositions) != nil
    }

    /// The reel offset to apply to this track's cue times, in seconds. Zero
    /// for composition-time tracks, unassigned tracks and reel 1.
    public static func offsetSeconds(for track: Track,
                                     in compositions: [DCPComposition]) -> Double {
        guard isReelLocal(track, in: compositions),
              let assignment = assignment(for: track, in: compositions) else { return 0 }
        return assignment.startSeconds
    }

    /// The track's cues mapped onto the composition (timeline) time the
    /// waveform, the playback overlay and SDI output work in. The STORED cue
    /// times — what the editor table shows and the export writes — are
    /// untouched.
    public static func compositionCues(for track: Track,
                                       in compositions: [DCPComposition]) -> [Subtitle] {
        let seconds = offsetSeconds(for: track, in: compositions)
        guard seconds != 0 else { return track.subtitles }
        return track.subtitles.map { cue in
            var shifted = cue
            let rate = cue.startTime.frameRate
            let frames = Int64((seconds * rate.value).rounded())
            shifted.startTime = Timecode(totalFrames: cue.startTime.totalFrames + frames,
                                         frameRate: rate)
            shifted.endTime = Timecode(totalFrames: cue.endTime.totalFrames + frames,
                                       frameRate: rate)
            return shifted
        }
    }

    /// A composition-timeline position (the playhead, say) in the track's own
    /// storage domain: reel-local for a reel-local track, unchanged otherwise.
    /// Spotting a cue in reel 2 at composition 15 s stores 5 s.
    public static func storageSeconds(_ mediaSeconds: Double, for track: Track,
                                      in compositions: [DCPComposition]) -> Double {
        mediaSeconds - offsetSeconds(for: track, in: compositions)
    }

    /// Inverse of `storageSeconds`: a stored cue time → its position on the
    /// composition timeline. Everything that moves the playhead from a cue has
    /// to go through this, or a reel-local cue seeks one reel-start too early.
    public static func mediaSeconds(_ storageSeconds: Double, for track: Track,
                                    in compositions: [DCPComposition]) -> Double {
        storageSeconds + offsetSeconds(for: track, in: compositions)
    }
}
