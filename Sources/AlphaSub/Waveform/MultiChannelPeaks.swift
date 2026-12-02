import Foundation

// MARK: - Per-channel waveform data
//
// WHY THIS EXISTS ALONGSIDE WaveformRenderer
//
// `WaveformRenderer` renders ONE envelope, and it builds it from
// `floatPtr[f * channels]` — channel 0. On a stereo subtitling timeline that
// reads as "the waveform"; on a 5.1 or 16-channel DCP it is the Left channel
// and nothing else, which is why sound that lives in the centre or the
// surrounds has been invisible in the timeline.
//
// A DCP sound track file is a bundle of discrete channels with assigned roles
// (L R C LFE Ls Rs …), not a stereo mix. They have to be shown and measured
// separately, so the analysis has to keep them separate. This type is the
// result of that analysis: a plain value, no AVFoundation, no ObservableObject,
// so it can be cached in a project, passed across actors, and tested.

/// Peak and RMS envelopes for every channel of an audio file, all channels
/// sharing one bucket grid so a given bucket index means the same instant in
/// every lane.
public struct MultiChannelPeaks: Sendable, Equatable {

    /// Number of channels analysed. `peaks.count == rms.count == channelCount`.
    public let channelCount: Int

    /// Source sample rate, in Hz.
    public let sampleRate: Double

    /// Source duration, in seconds.
    public let duration: Double

    /// Buckets per second actually achieved. This is NOT always the value that
    /// was asked for: the budget below scales it down for long or wide files,
    /// and a caller drawing a time ruler needs to know what it really got.
    public let bucketsPerSecond: Double

    /// `peaks[channel][bucket]` — the largest absolute sample in the bucket.
    /// Not clamped to 1: float source can legitimately exceed full scale, and
    /// clamping here would hide exactly the overs a peak analysis is for.
    public let peaks: [[Float]]

    /// `rms[channel][bucket]` — root mean square over the bucket. Drawn inside
    /// the peak outline it gives the waveform its density, and it is the basis
    /// every level measurement starts from.
    public let rms: [[Float]]

    public init(channelCount: Int,
                sampleRate: Double,
                duration: Double,
                bucketsPerSecond: Double,
                peaks: [[Float]],
                rms: [[Float]]) {
        self.channelCount = channelCount
        self.sampleRate = sampleRate
        self.duration = duration
        self.bucketsPerSecond = bucketsPerSecond
        self.peaks = peaks
        self.rms = rms
    }

    /// Buckets per channel. Zero for an empty analysis.
    public var bucketCount: Int { peaks.first?.count ?? 0 }

    public var isEmpty: Bool { channelCount == 0 || bucketCount == 0 }

    /// The largest absolute sample anywhere in `channel`, or 0.
    ///
    /// This is a peak of bucket peaks, so it is exact: a bucket's peak is the
    /// max of its samples, and the max of those maxima is the max overall. The
    /// same is emphatically NOT true of `rms`, which is why there is no
    /// equivalent convenience for it — averaging bucket RMS values is only
    /// valid when every bucket holds the same number of samples, and the last
    /// one does not.
    public func truePeak(channel: Int) -> Float {
        guard peaks.indices.contains(channel) else { return 0 }
        return peaks[channel].max() ?? 0
    }

    /// Per-channel peak over the window `[from, to]`, as fractions of the
    /// whole.
    ///
    /// For a meter following the playhead: `from` is where it was at the last
    /// refresh, `to` where it is now. It is a MAX over the window rather than
    /// a sample at `to`, because a 30 Hz meter reading a 120/s analysis steps
    /// over three buckets between refreshes, and sampling one of them drops
    /// transients on the floor — exactly what a peak meter exists to catch.
    public func peakValues(from: Double, to: Double) -> [Float] {
        guard channelCount > 0, bucketCount > 0 else { return [] }
        let lo = min(max(0, min(from, to)), 1)
        let hi = min(max(lo, max(from, to)), 1)
        return (0..<channelCount).map { channel in
            let values = peaks[channel]
            let si = min(values.count - 1, Int(lo * Double(values.count)))
            let ei = min(values.count, max(si + 1, Int(hi * Double(values.count))))
            var peak: Float = 0
            for i in si..<ei where values[i] > peak { peak = values[i] }
            return peak
        }
    }

    /// Peak envelope for `channel` over `[startFraction, endFraction]`,
    /// resampled to exactly `count` values so a view fills its full width.
    ///
    /// Downsampling takes the max per output bucket rather than a mean or a
    /// stride: a transient that survives at one zoom level and vanishes at the
    /// next is a waveform that lies about where the sound is.
    public func envelope(channel: Int,
                         count: Int,
                         startFraction: Double = 0,
                         endFraction: Double = 1) -> [Float] {
        resample(peaks, channel: channel, count: count,
                 startFraction: startFraction, endFraction: endFraction, takingMax: true)
    }

    /// RMS envelope for `channel`, same grid as `envelope(channel:…)`.
    ///
    /// Downsampled by mean, not max: RMS describes how loud the bucket is on
    /// average, and taking the max of neighbouring RMS values would inflate
    /// the body of the waveform until it met the peak outline and the
    /// distinction between them stopped meaning anything.
    public func rmsEnvelope(channel: Int,
                            count: Int,
                            startFraction: Double = 0,
                            endFraction: Double = 1) -> [Float] {
        resample(rms, channel: channel, count: count,
                 startFraction: startFraction, endFraction: endFraction, takingMax: false)
    }

    private func resample(_ source: [[Float]],
                          channel: Int,
                          count: Int,
                          startFraction: Double,
                          endFraction: Double,
                          takingMax: Bool) -> [Float] {
        guard source.indices.contains(channel), count > 0 else { return [] }
        let values = source[channel]
        guard !values.isEmpty else { return [] }

        let sf = min(max(0, startFraction), 1)
        let ef = min(max(sf, endFraction), 1)
        guard ef > sf else { return [] }

        let si = min(values.count - 1, Int(sf * Double(values.count)))
        let ei = min(values.count, max(si + 1, Int(ef * Double(values.count))))
        let rangeCount = ei - si

        var result = [Float](repeating: 0, count: count)
        if count <= rangeCount {
            let bucket = Double(rangeCount) / Double(count)
            for i in 0..<count {
                let a = si + Int(Double(i) * bucket)
                let b = min(ei, max(a + 1, si + Int(Double(i + 1) * bucket)))
                if takingMax {
                    var peak: Float = 0
                    for j in a..<b where values[j] > peak { peak = values[j] }
                    result[i] = peak
                } else {
                    var sum: Float = 0
                    for j in a..<b { sum += values[j] }
                    result[i] = sum / Float(b - a)
                }
            }
        } else {
            // Zoomed in past the analysis resolution: hold the nearest value
            // rather than interpolating. Interpolation would invent a shape
            // between two measured points that the audio never had.
            for i in 0..<count {
                let src = si + Int(Double(i) / Double(count) * Double(rangeCount))
                result[i] = values[min(src, ei - 1)]
            }
        }
        return result
    }
}
