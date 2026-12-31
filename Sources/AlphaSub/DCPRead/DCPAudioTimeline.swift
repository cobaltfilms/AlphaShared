import Foundation

// MARK: - Reel-aligned monitoring audio (pure, testable)
//
// The monitoring WAV is one file covering the whole composition, so every
// reel's sound has to land at exactly the composition time the picture puts
// that reel at. Concatenating each reel's sound essence end to end only
// happens to do that while every asset matches its reel exactly — which is
// true of a package as it was imported, and stops being true the moment an
// operator assigns a different asset to a reel.
//
// A reel's length is its CPL Duration (the picture governs; RDD 52 §8.2 wants
// every track in a reel to share it), and the reel editor windows an assigned
// asset to that length rather than stretching the reel. So the sound of reel
// N starts at the sum of the previous reels' Durations — not at the sum of the
// previous reels' sound-file lengths. When those two disagreed, every reel
// after the first played its sound early or late by the accumulated
// difference, and no amount of re-opening the project fixed it because the
// concatenation was faithfully rebuilt the same wrong way.
//
// This type is where that alignment is decided, kept free of ffmpeg and the
// file system so it can be tested directly.

/// One reel's contribution to the monitoring WAV.
public struct DCPAudioTimelineSegment: Equatable, Sendable {
    /// 0-based reel index, for diagnostics.
    public let reelIndex: Int
    /// Where in the sound file this reel starts, in seconds. The CPL's
    /// EntryPoint — not always zero, and ignoring it shifted a windowed reel.
    public let startSeconds: Double
    /// How much of the sound file this reel plays, in seconds. Never longer
    /// than the reel itself.
    public let durationSeconds: Double
    /// Exact number of 48 kHz sample frames this reel occupies in the WAV.
    /// Anything the decode delivers beyond this is cut; anything short is
    /// padded with silence, so the next reel always starts on time.
    public let sampleFrames: Int
    /// True when the reel has no sound asset at all: it contributes silence.
    /// A picture-only reel used to contribute *nothing*, which pulled every
    /// later reel earlier by that reel's whole length.
    public let isSilent: Bool

    public init(reelIndex: Int, startSeconds: Double, durationSeconds: Double,
                sampleFrames: Int, isSilent: Bool) {
        self.reelIndex = reelIndex
        self.startSeconds = startSeconds
        self.durationSeconds = durationSeconds
        self.sampleFrames = sampleFrames
        self.isSilent = isSilent
    }
}

public enum DCPAudioTimeline {

    public static let sampleRate = 48_000

    /// Sample frame a composition-time offset of `editUnits` lands on.
    ///
    /// Rounded from the offset rather than accumulated per reel: rounding each
    /// reel's own length and adding them up lets the error grow reel by reel,
    /// while rounding the running offset keeps every reel start within half a
    /// sample of where the picture puts it.
    public static func sampleFrame(atEditUnits editUnits: Int, editRate: Double) -> Int {
        guard editRate > 0 else { return 0 }
        return Int((Double(editUnits) / editRate * Double(sampleRate)).rounded())
    }

    /// The per-reel plan for one composition.
    ///
    /// `soundDuration` is the reel's sound `duration` in edit units (0 when the
    /// reel has no sound), `entryPoint` its EntryPoint, and `reelDuration` the
    /// reel's own Duration. The sound is windowed to the reel: a longer asset
    /// is cut, a shorter one is padded with silence to the reel's length.
    public static func plan(reels: [(entryPoint: Int, soundDuration: Int?, reelDuration: Int)],
                            editRate: Double) -> [DCPAudioTimelineSegment] {
        guard editRate > 0 else { return [] }
        var segments: [DCPAudioTimelineSegment] = []
        var offset = 0
        for (index, reel) in reels.enumerated() {
            let reelUnits = max(0, reel.reelDuration)
            let start = sampleFrame(atEditUnits: offset, editRate: editRate)
            let end = sampleFrame(atEditUnits: offset + reelUnits, editRate: editRate)
            offset += reelUnits
            let played = reel.soundDuration.map { min(max(0, $0), reelUnits) } ?? 0
            segments.append(DCPAudioTimelineSegment(
                reelIndex: index,
                startSeconds: Double(max(0, reel.entryPoint)) / editRate,
                durationSeconds: Double(played) / editRate,
                sampleFrames: max(0, end - start),
                isSilent: reel.soundDuration == nil || played == 0))
        }
        return segments
    }

    /// Bytes one segment occupies in an interleaved stream: 16-bit samples
    /// unless `bytesPerSample` says otherwise.
    public static func byteCount(frames: Int, channels: Int, bytesPerSample: Int = 2) -> Int {
        max(0, frames) * channels * bytesPerSample
    }
}
