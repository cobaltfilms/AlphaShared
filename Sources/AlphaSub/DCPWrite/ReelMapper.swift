import Foundation
import AlphaSubCore

// MARK: - Reel mapping
//
// Slices a composition-timeline subtitle track into per-reel tracks with
// reel-local times. Cues crossing a reel boundary are split at the boundary
// (both halves keep the text) with a warning naming the cue.

public enum ReelMapper {

    /// - Parameters:
    ///   - track: cues on the composition timeline.
    ///   - reelDurations: edit units per reel.
    ///   - editRate: composition edit rate (edit units per second).
    public static func splitIntoReels(track: Track,
                                      reelDurations: [Int],
                                      editRate: Double) -> [DCPPackageWriter.ReelSubtitles] {
        guard !reelDurations.isEmpty, editRate > 0 else {
            return [DCPPackageWriter.ReelSubtitles(track: track)]
        }

        var boundaries: [(start: Double, end: Double)] = []
        var acc = 0.0
        for duration in reelDurations {
            let length = Double(duration) / editRate
            boundaries.append((acc, acc + length))
            acc += length
        }

        var result: [DCPPackageWriter.ReelSubtitles] = []
        for (index, bounds) in boundaries.enumerated() {
            result.append(sliceTrack(track, bounds: bounds, reelIndex: index))
        }
        return result
    }

    /// Slices `track` (composition-timeline cues) to a single reel's window,
    /// rebasing cue times to the reel start. Used when each reel references a
    /// different project track (per-reel authoring) so only that reel's slice
    /// is generated. Returns an empty reel track if the reel index is out of
    /// range for the given durations.
    public static func sliceReel(track: Track,
                                 reelDurations: [Int],
                                 editRate: Double,
                                 reelIndex: Int) -> DCPPackageWriter.ReelSubtitles {
        guard reelDurations.indices.contains(reelIndex), editRate > 0 else {
            var empty = track
            empty.subtitles = []
            return DCPPackageWriter.ReelSubtitles(track: empty)
        }
        var start = 0.0
        for duration in reelDurations.prefix(reelIndex) {
            start += Double(duration) / editRate
        }
        let end = start + Double(reelDurations[reelIndex]) / editRate
        return sliceTrack(track, bounds: (start, end), reelIndex: reelIndex)
    }

    /// Clips `track` to `[bounds.start, bounds.end)` (composition seconds),
    /// rebasing each surviving cue to reel-local time. Cues crossing the
    /// boundary are split with a warning.
    private static func sliceTrack(_ track: Track,
                                   bounds: (start: Double, end: Double),
                                   reelIndex: Int) -> DCPPackageWriter.ReelSubtitles {
        var reelTrack = track
        reelTrack.subtitles = []
        var warnings: [String] = []

        for sub in track.subtitles {
            let s = sub.startTime.seconds
            let e = sub.endTime.seconds
            guard e > bounds.start, s < bounds.end else { continue }

            var clipped = sub
            let fr = sub.startTime.frameRate
            let localStart = max(s, bounds.start) - bounds.start
            let localEnd = min(e, bounds.end) - bounds.start
            clipped.startTime = Timecode(totalFrames: Int64((localStart * fr.value).rounded()),
                                         frameRate: fr)
            clipped.endTime = Timecode(totalFrames: Int64((localEnd * fr.value).rounded()),
                                       frameRate: fr)
            if s < bounds.start || e > bounds.end {
                warnings.append(String(localized: "Cue “\(String(sub.plainText.prefix(28)))…” crosses the reel \(reelIndex + 1) boundary and was split."))
            }
            reelTrack.subtitles.append(clipped)
        }
        return DCPPackageWriter.ReelSubtitles(track: reelTrack, warnings: warnings)
    }
}

// MARK: - Empty subtitle track
//
// One-click empty subtitle asset: a valid CineCanvas document with the
// proper language tag. Default is one invisible cue — some servers reject
// zero-cue subtitle assets; "truly empty" is available for servers that
// accept it.

public enum EmptySubtitleGenerator {

    public static func makeTrack(language: LanguageCode, frameRate: FrameRate,
                                 trulyEmpty: Bool = false) -> Track {
        var track = Track(name: String(localized: "Empty subtitles (\(language.rawValue))"),
                          language: language)
        track.frameRate = frameRate
        if !trulyEmpty {
            // A single non-printing cue (a space) parked in the first second.
            track.subtitles = [
                Subtitle(startTime: Timecode(totalFrames: 0, frameRate: frameRate),
                         endTime: Timecode(totalFrames: 1, frameRate: frameRate),
                         textBlocks: [TextBlock(plainText: " ")]),
            ]
        }
        return track
    }

    /// An empty subtitle track sized to one reel: a single non-printing cue
    /// spans the reel's composition-timeline window `[startFrame, startFrame +
    /// durationFrames)`. Placing it at the reel's own offset (not time zero) is
    /// what makes it survive `ReelMapper.sliceReel` for reels after the first —
    /// a cue parked at 0 falls outside reel 2's window and would slice away to
    /// a zero-cue (server-rejected) asset. The result therefore has the reel's
    /// exact duration and a guaranteed non-empty asset.
    public static func makeReelTrack(language: LanguageCode, frameRate: FrameRate,
                                     startFrame: Int64, durationFrames: Int64) -> Track {
        var track = Track(name: String(localized: "Empty subtitles (\(language.rawValue))"),
                          language: language)
        track.frameRate = frameRate
        let span = max(durationFrames, 1)
        // Reel 1 starts at composition time zero, but QC recommendations want
        // the composition's first timed-text event at or after 00:00:04:00
        // (ClairMeta "First Timed Text Event TimeIn"). Park the placeholder at
        // 4 s in that case (or the last frame if the reel is shorter).
        let fourSeconds = Int64(4 * frameRate.value.rounded())
        let cueStart = startFrame == 0 ? min(fourSeconds, span - 1) : startFrame
        track.subtitles = [
            Subtitle(startTime: Timecode(totalFrames: cueStart, frameRate: frameRate),
                     endTime: Timecode(totalFrames: startFrame + span, frameRate: frameRate),
                     textBlocks: [TextBlock(plainText: " ")]),
        ]
        return track
    }
}
