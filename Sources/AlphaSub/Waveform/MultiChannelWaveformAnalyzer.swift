import Foundation
import AlphaSubAudio

// MARK: - Per-channel waveform analysis
//
// One streaming pass over the file, bucketing peak and RMS per channel as it
// goes. Nothing is accumulated at sample resolution: a 20-minute 16-channel
// reel is ~920 million samples, and the only reason the single-channel
// renderer gets away with a simpler shape is that it throws fifteen sixteenths
// of them away.
//
// Decoding belongs to `PCMStreamReader`, shared with the loudness measurement.
// Both want the same interleaved float stream, and they had started to grow
// separate copies of the same AVAssetReader setup.

public enum MultiChannelWaveformAnalyzer {

    /// Analysis resolution, before the budget below is applied.
    ///
    /// 120/sec matches the single-channel renderer, which is about the point
    /// where a waveform stops gaining detail on screen at normal zoom.
    public static let defaultBucketsPerSecond: Double = 120

    /// Ceiling on `channelCount * bucketCount`. Two arrays of Float are kept
    /// (peak + RMS), so the worst case is `2 * budget * 4` bytes — 64 MB here.
    ///
    /// Without a cap, resolution is a per-second constant and memory grows
    /// with duration × channels: a 3-hour 16-channel file at 120/sec wants
    /// 1.3 million buckets per channel and 166 MB of envelopes for a picture
    /// of a waveform. The budget trades resolution away instead.
    ///
    /// Where it lands: 5.1 keeps the full 120/sec even for a 3-hour feature;
    /// 16 channels over 3 hours drops to ~46/sec. A DCP reel is ~20 minutes,
    /// which stays at full resolution at every channel count — the cap is for
    /// the single-file outlier, not the normal case. `bucketsPerSecond` in the
    /// result reports what was actually achieved, so a caller drawing a ruler
    /// never has to assume.
    public static let bucketBudget = 8_000_000

    /// Analyse every channel of `url`.
    ///
    /// - Parameter progress: called on an arbitrary queue with 0...1. Coarse —
    ///   one call per decoded buffer — and never guaranteed to reach exactly 1.
    public static func analyze(
        url: URL,
        bucketsPerSecond: Double = defaultBucketsPerSecond,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> MultiChannelPeaks {

        let info = try await PCMStreamReader.probe(url: url)
        let duration = info.duration
        let expectedFrames = info.estimatedFrameCount

        var channels = 0
        var buckets = 0
        var bucketsPerSec = bucketsPerSecond
        var peaks: [[Float]] = []
        var sumSquares: [[Double]] = []
        var counts: [Int] = []
        var totalFrames = 0

        func allocate(forChannels n: Int) {
            channels = n
            let requested = max(1, Int((duration * bucketsPerSec).rounded()))
            let capped = max(1, min(requested, bucketBudget / max(1, n)))
            buckets = capped
            bucketsPerSec = Double(capped) / duration
            peaks = Array(repeating: [Float](repeating: 0, count: capped), count: n)
            sumSquares = Array(repeating: [Double](repeating: 0, count: capped), count: n)
            counts = [Int](repeating: 0, count: capped)
        }

        try await PCMStreamReader.stream(url: url) { samples, frames, chunkChannels in
            // Allocate ONCE, from the first chunk that arrives. Re-allocating
            // when a later chunk disagrees would silently zero everything
            // measured so far, so a disagreement clamps instead: stride by what
            // this chunk actually is, write only the channels we have lanes
            // for. `buckets == 0` is the "not yet allocated" test — keying off
            // "the channel count changed" instead misses the ordinary case
            // where the track description was right all along, and leaves
            // buckets at zero for the whole file.
            if buckets == 0 { allocate(forChannels: chunkChannels) }
            guard buckets > 0 else { return }
            let lanes = min(chunkChannels, channels)

            for f in 0..<frames {
                let bucket = min(buckets - 1, (totalFrames + f) * buckets / expectedFrames)
                let base = f * chunkChannels
                for c in 0..<lanes {
                    let v = samples[base + c]
                    let a = abs(v)
                    if a > peaks[c][bucket] { peaks[c][bucket] = a }
                    sumSquares[c][bucket] += Double(v) * Double(v)
                }
                counts[bucket] += 1
            }
            totalFrames += frames

            if let progress {
                progress(min(1, Double(totalFrames) / Double(expectedFrames)))
            }
        }

        guard totalFrames > 0, channels > 0, buckets > 0 else {
            throw PCMStreamReader.Failure.zeroDuration
        }

        // RMS per bucket. Divided by that bucket's OWN sample count: the last
        // bucket is short, and a shared divisor would fade the tail of every
        // file towards silence.
        var rms = Array(repeating: [Float](repeating: 0, count: buckets), count: channels)
        for c in 0..<channels {
            for b in 0..<buckets where counts[b] > 0 {
                rms[c][b] = Float((sumSquares[c][b] / Double(counts[b])).squareRoot())
            }
        }

        return MultiChannelPeaks(
            channelCount: channels,
            sampleRate: info.sampleRate,
            duration: duration,
            bucketsPerSecond: bucketsPerSec,
            peaks: peaks,
            rms: rms)
    }
}
