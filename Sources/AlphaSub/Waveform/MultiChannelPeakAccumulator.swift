import Foundation

// MARK: - Feedable per-channel analysis
//
// WHY THE URL-BASED ANALYZER IS NOT ENOUGH
//
// `MultiChannelWaveformAnalyzer.analyze(url:)` reads through AVFoundation,
// which cannot open a DCP sound MXF at all. The way to those samples is
// ffmpeg, on a pipe — and the file that pipe would otherwise be written to is
// the problem: discrete 16-channel PCM is 1.5 MB per second, so a two-hour
// feature is an ELEVEN GIGABYTE cache file for a picture of a waveform.
// Six channels is still four gigabytes.
//
// So the bucketing is separated from the reading. The caller pushes chunks as
// they arrive and nothing larger than a pipe buffer ever exists.

/// Buckets peak and RMS per channel from chunks pushed in order.
public struct MultiChannelPeakAccumulator {

    private let sampleRate: Double
    private let duration: Double
    private let expectedFrames: Int
    private var buckets = 0
    private var bucketsPerSec: Double
    private var channels = 0
    private var peaks: [[Float]] = []
    private var sumSquares: [[Double]] = []
    private var counts: [Int] = []
    private var totalFrames = 0

    /// - Parameters:
    ///   - duration: total seconds that WILL be pushed. The bucket grid is
    ///     laid out from this, so a wrong duration skews the whole timeline —
    ///     it is the reel/composition length, not the source file's length,
    ///     which for a DCP are famously not the same thing.
    public init(duration: Double,
                sampleRate: Double,
                bucketsPerSecond: Double = MultiChannelWaveformAnalyzer.defaultBucketsPerSecond) {
        self.duration = max(0, duration)
        self.sampleRate = sampleRate > 0 ? sampleRate : 48_000
        self.bucketsPerSec = bucketsPerSecond
        self.expectedFrames = max(1, Int(self.duration * self.sampleRate))
    }

    private mutating func allocate(forChannels n: Int) {
        channels = n
        let requested = max(1, Int((duration * bucketsPerSec).rounded()))
        let capped = max(1, min(requested, MultiChannelWaveformAnalyzer.bucketBudget / max(1, n)))
        buckets = capped
        bucketsPerSec = duration > 0 ? Double(capped) / duration : bucketsPerSec
        peaks = Array(repeating: [Float](repeating: 0, count: capped), count: n)
        sumSquares = Array(repeating: [Double](repeating: 0, count: capped), count: n)
        counts = [Int](repeating: 0, count: capped)
    }

    /// Push interleaved 32-bit float frames.
    public mutating func append(_ samples: UnsafeBufferPointer<Float>, frames: Int, channels chunkChannels: Int) {
        append(frames: frames, channels: chunkChannels) { samples[$0] }
    }

    /// Push interleaved 16-bit frames — what ffmpeg writes on a pipe.
    ///
    /// Scaled by 1/32768 so full scale is 1.0, matching the float path. Taking
    /// the caller's word and converting through an intermediate Float array
    /// would allocate once per chunk on the hot path for no gain.
    public mutating func append(int16 samples: UnsafeBufferPointer<Int16>, frames: Int, channels chunkChannels: Int) {
        append(frames: frames, channels: chunkChannels) { Float(samples[$0]) / 32768 }
    }

    private mutating func append(frames: Int, channels chunkChannels: Int, value: (Int) -> Float) {
        guard frames > 0, chunkChannels > 0 else { return }
        // Allocate ONCE, from the first chunk. Re-allocating on a later
        // disagreement would zero everything measured so far, so a mismatch
        // clamps: stride by what arrived, write only the lanes we have.
        if buckets == 0 { allocate(forChannels: chunkChannels) }
        guard buckets > 0 else { return }
        let lanes = min(chunkChannels, channels)

        for f in 0..<frames {
            let bucket = min(buckets - 1, (totalFrames + f) * buckets / expectedFrames)
            let base = f * chunkChannels
            for c in 0..<lanes {
                let v = value(base + c)
                let a = abs(v)
                if a > peaks[c][bucket] { peaks[c][bucket] = a }
                sumSquares[c][bucket] += Double(v) * Double(v)
            }
            counts[bucket] += 1
        }
        totalFrames += frames
    }

    /// Frames pushed so far, for a progress reading.
    public var framesSeen: Int { totalFrames }

    /// Nothing was ever pushed.
    public var isEmpty: Bool { totalFrames == 0 || channels == 0 }

    public func finish() -> MultiChannelPeaks {
        guard channels > 0, buckets > 0 else {
            return MultiChannelPeaks(channelCount: 0, sampleRate: sampleRate, duration: duration,
                                     bucketsPerSecond: bucketsPerSec, peaks: [], rms: [])
        }
        // RMS per bucket, each divided by its OWN sample count: the last bucket
        // is short, and a shared divisor fades the tail of every file towards
        // silence.
        var rms = Array(repeating: [Float](repeating: 0, count: buckets), count: channels)
        for c in 0..<channels {
            for b in 0..<buckets where counts[b] > 0 {
                rms[c][b] = Float((sumSquares[c][b] / Double(counts[b])).squareRoot())
            }
        }
        return MultiChannelPeaks(channelCount: channels,
                                 sampleRate: sampleRate,
                                 duration: duration,
                                 bucketsPerSecond: bucketsPerSec,
                                 peaks: peaks,
                                 rms: rms)
    }
}
