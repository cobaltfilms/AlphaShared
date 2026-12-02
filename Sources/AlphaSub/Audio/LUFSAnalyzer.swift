import Foundation

// MARK: - ITU-R BS.1770 / EBU R128 integrated loudness
//
// The broadcast measure, reported beside Leq(m) rather than instead of it.
// Leq(m) is the cinema norm and the one a theatrical deliverable is judged on;
// LUFS is what turns up on a spec sheet when the same film is going to a
// streamer or a broadcaster, and having both on screen saves an operator
// re-measuring somewhere else.
//
// The two numbers are NOT convertible. They use different weighting curves and
// different gating, and any fixed offset between them holds only for one piece
// of programme material.

/// Gated integrated loudness, plus the peaks that usually accompany it.
public struct LUFSResult: Sendable, Equatable {
    /// Gated integrated loudness, in LUFS. `-.infinity` for silence.
    public let integrated: Double

    /// Highest absolute SAMPLE value per channel, as dBFS.
    ///
    /// Deliberately not called true peak: true peak is the inter-sample peak
    /// measured through 4× oversampling (BS.1770-4 Annex 2), it can sit
    /// meaningfully above this, and a limiter set from this number will still
    /// clip a converter. Reporting sample peak under the other name is the
    /// mistake this name exists to prevent.
    public let samplePeakDBFS: [Double]

    /// Channel weights used, in file order. Zero means the channel was left
    /// out of the programme measurement entirely.
    public let channelWeights: [Double]

    public let channelCount: Int
    public let duration: Double

    public init(integrated: Double, samplePeakDBFS: [Double], channelWeights: [Double],
                channelCount: Int, duration: Double) {
        self.integrated = integrated
        self.samplePeakDBFS = samplePeakDBFS
        self.channelWeights = channelWeights
        self.channelCount = channelCount
        self.duration = duration
    }
}

public enum LUFSAnalyzer {

    /// The offset in BS.1770's loudness formula. It is the negative of the
    /// K-weighting's own gain at 1 kHz, so the two cancel and a 1 kHz tone
    /// reads its own level.
    public static let offset = -0.691

    /// Blocks quieter than this never count, whatever else is in the file.
    public static let absoluteGateLUFS = -70.0

    /// The relative gate sits this far below the ungated mean.
    public static let relativeGateLU = -10.0

    private static let blockSeconds = 0.4
    private static let stepSeconds = 0.1   // 75% overlap

    /// BS.1770 channel weights for a DCP sound track file.
    ///
    /// L R C are unity, LFE is excluded, and the surrounds carry the +1.5 dB
    /// (×1.41) the standard gives them.
    ///
    /// Channels beyond the eighth are excluded outright. In a DCP those slots
    /// are Hearing Impaired, Visually Impaired narration and sync signals —
    /// not the programme mix — and counting an HI feed towards the film's
    /// loudness would be plain wrong.
    ///
    /// LIMITATION: this assumes the 5.1/7.1-DS ordering. An SDDS package puts
    /// Lc/Rc in slots 7 and 8, where these weights call them surrounds and
    /// overstate them by 1.5 dB. Pass explicit weights when the configuration
    /// is known.
    public static func dcpChannelWeights(channelCount: Int) -> [Double] {
        (0..<max(0, channelCount)).map { index in
            switch index {
            case 0, 1, 2: return 1.0     // L R C
            case 3:       return 0.0     // LFE — excluded by the standard
            case 4, 5, 6, 7: return 1.41 // surrounds
            default:      return 0.0     // HI / VI-N / sync
            }
        }
    }

    public enum Failure: LocalizedError, Equatable {
        case tooShort

        public var errorDescription: String? {
            switch self {
            case .tooShort:
                return String(localized: "That audio is shorter than the 400 ms the loudness standard measures over.")
            }
        }
    }

    /// Measure gated integrated loudness.
    ///
    /// - Parameter weights: per-channel weights. Defaults to the DCP mapping
    ///   above when nil.
    public static func integratedLoudness(
        url: URL,
        weights: [Double]? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> LUFSResult {

        let info = try await PCMStreamReader.probe(url: url)
        let sampleRate = info.sampleRate
        let stepFrames = max(1, Int((stepSeconds * sampleRate).rounded()))
        let stepsPerBlock = Int((blockSeconds / stepSeconds).rounded())   // 4

        var channels = 0
        var channelWeights: [Double] = []
        var filters: [[Biquad]] = []          // per channel, the K-weighting chain
        var samplePeak: [Double] = []

        // Sum of squares of the K-weighted signal for the step being filled.
        var stepSum: [Double] = []
        var framesInStep = 0
        // Completed step sums, per channel, most recent last. Only the last
        // `stepsPerBlock` are ever needed, so this stays bounded.
        var recentSteps: [[Double]] = []

        // One entry per 400 ms block: its loudness, and its per-channel mean
        // squares — gating needs to re-average the survivors, so the parts have
        // to be kept, not just the total.
        var blockLoudness: [Double] = []
        var blockMeanSquares: [[Double]] = []

        func start(channelCount n: Int) {
            channels = n
            channelWeights = weights.map { w in
                (0..<n).map { $0 < w.count ? w[$0] : 0 }
            } ?? dcpChannelWeights(channelCount: n)
            filters = (0..<n).map { _ in KWeightingFilter.stages(sampleRate: sampleRate) }
            samplePeak = [Double](repeating: 0, count: n)
            stepSum = [Double](repeating: 0, count: n)
            recentSteps = Array(repeating: [], count: n)
        }

        func closeStep() {
            for c in 0..<channels {
                recentSteps[c].append(stepSum[c])
                if recentSteps[c].count > stepsPerBlock { recentSteps[c].removeFirst() }
                stepSum[c] = 0
            }
            framesInStep = 0

            guard recentSteps[0].count == stepsPerBlock else { return }
            let blockFrames = Double(stepFrames * stepsPerBlock)
            var meanSquares = [Double](repeating: 0, count: channels)
            var weighted = 0.0
            for c in 0..<channels {
                let z = recentSteps[c].reduce(0, +) / blockFrames
                meanSquares[c] = z
                weighted += channelWeights[c] * z
            }
            blockMeanSquares.append(meanSquares)
            blockLoudness.append(weighted > 0 ? offset + 10 * log10(weighted) : -.infinity)
        }

        let expected = Double(info.estimatedFrameCount)
        var seen = 0

        try await PCMStreamReader.stream(url: url) { samples, frames, chunkChannels in
            if channels == 0 { start(channelCount: chunkChannels) }
            let lanes = min(chunkChannels, channels)

            for f in 0..<frames {
                let base = f * chunkChannels
                for c in 0..<lanes {
                    let x = Double(samples[base + c])
                    let a = abs(x)
                    if a > samplePeak[c] { samplePeak[c] = a }

                    // K-weight, then accumulate energy. Channels with zero
                    // weight are still filtered — cheap, and it keeps the
                    // filter state consistent if weights are ever changed
                    // between passes.
                    var y = x
                    for i in filters[c].indices { y = filters[c][i].process(y) }
                    stepSum[c] += y * y
                }
                framesInStep += 1
                if framesInStep == stepFrames { closeStep() }
            }

            seen += frames
            if let progress, expected > 0 { progress(min(1, Double(seen) / expected)) }
        }

        guard channels > 0, !blockLoudness.isEmpty else { throw Failure.tooShort }

        // Two-stage gate. The absolute gate drops digital silence and room
        // tone; the relative gate then drops everything more than 10 LU below
        // what remains, so a film is measured on its programme rather than
        // dragged down by its quiet passages.
        func meanLoudness(over indices: [Int]) -> Double {
            guard !indices.isEmpty else { return -.infinity }
            var weighted = 0.0
            for c in 0..<channels where channelWeights[c] != 0 {
                let mean = indices.reduce(0.0) { $0 + blockMeanSquares[$1][c] } / Double(indices.count)
                weighted += channelWeights[c] * mean
            }
            return weighted > 0 ? offset + 10 * log10(weighted) : -.infinity
        }

        let aboveAbsolute = blockLoudness.indices.filter { blockLoudness[$0] > absoluteGateLUFS }
        let relativeThreshold = meanLoudness(over: aboveAbsolute) + relativeGateLU
        let gated = aboveAbsolute.filter { blockLoudness[$0] > relativeThreshold }

        let integrated = meanLoudness(over: gated.isEmpty ? aboveAbsolute : gated)

        return LUFSResult(
            integrated: integrated,
            samplePeakDBFS: samplePeak.map { $0 > 0 ? 20 * log10($0) : -.infinity },
            channelWeights: channelWeights,
            channelCount: channels,
            duration: info.duration)
    }
}
