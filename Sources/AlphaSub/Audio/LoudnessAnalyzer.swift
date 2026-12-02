import Foundation
import Accelerate

// MARK: - Leq(m) — cinema loudness
//
// Leq(m) is the equivalent continuous sound level of a programme measured
// through the ITU-R BS.468 weighting curve. It is the number distributors and
// exhibitors argue about: territories and chains cap trailers (commonly 82 or
// 85 Leq(m)), and a feature that measures far above its neighbours is the one
// projectionists turn down for.
//
// CALIBRATION — the assumption every number here rests on
//
// A digital file has no sound pressure. It becomes an SPL only through the
// standard cinema alignment: pink noise at −20 dBFS RMS in one channel
// produces 85 dB SPL at the reference position. That fixes the mapping —
// 0 dBFS RMS is 105 dB SPL — and `fullScaleSPL` below is that constant, not a
// tuning knob. A stage aligned to something else measures something else, and
// nothing in a file can tell us that has happened.
//
// dBFS here is RMS-referenced to amplitude 1.0, so a full-scale sine is
// −3.01 dBFS, not 0.

/// Leq(m) for a file, per channel and combined.
public struct LeqMResult: Sendable, Equatable {
    /// Leq(m) in dB for each channel, in file order.
    public let perChannel: [Double]
    /// Leq(m) of the included channels together.
    public let combined: Double
    /// Which channel indices `combined` was computed over.
    public let includedChannels: [Int]
    public let channelCount: Int
    public let duration: Double

    public init(perChannel: [Double], combined: Double, includedChannels: [Int],
                channelCount: Int, duration: Double) {
        self.perChannel = perChannel
        self.combined = combined
        self.includedChannels = includedChannels
        self.channelCount = channelCount
        self.duration = duration
    }
}

public enum LoudnessAnalyzer {

    /// SPL produced by a full-scale (RMS 1.0) signal on an aligned stage.
    ///
    /// Follows from the −20 dBFS ⇒ 85 dB SPL reference alignment.
    public static let fullScaleSPL: Double = 105.0

    /// In a DCP sound track file the channel order is L R C LFE Ls Rs …, so
    /// LFE is index 3. Named because "3" appearing bare in a call is exactly
    /// how the centre-channel-is-3 confusion keeps happening — that one is
    /// 1-BASED channel 3, which is this list's index 2.
    public static let dcpLFEChannelIndex = 3

    /// 4096 points at 48 kHz is an 85 ms block and ~12 Hz bins — fine enough
    /// for a curve as smooth as BS.468, long enough that the window's cost is
    /// not the measurement.
    private static let fftSize = 4096
    private static let hop = 2048

    public enum Failure: LocalizedError, Equatable {
        case tooShort

        public var errorDescription: String? {
            switch self {
            case .tooShort:
                return String(localized: "That audio is too short to measure a loudness level from.")
            }
        }
    }

    /// Measure Leq(m).
    ///
    /// - Parameter excludedChannels: channels left out of `combined`. LFE is
    ///   normally excluded: it is a band-limited effects feed carrying its own
    ///   +10 dB gain, and it is not what the weighting curve describes. Its
    ///   own figure is still reported in `perChannel`.
    public static func leqM(
        url: URL,
        excludedChannels: Set<Int> = [],
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> LeqMResult {

        let info = try await PCMStreamReader.probe(url: url)
        let sampleRate = info.sampleRate
        let weights = ITU468Weighting.powerWeights(fftSize: fftSize, sampleRate: sampleRate)

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_DENORM))
        // Σw² is what turns a windowed block's spectrum back into the mean
        // square of the signal underneath it. Without it every measurement is
        // low by the window's power loss — about 4 dB for Hann.
        let windowPower = Double(window.reduce(0) { $0 + $1 * $1 })

        let log2n = vDSP_Length(log2(Double(fftSize)).rounded())
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            throw PCMStreamReader.Failure.unreadable("could not create an FFT setup")
        }
        defer { vDSP_destroy_fftsetup(setup) }

        var channels = 0
        var pending: [[Float]] = []      // per channel, awaiting a full block
        var filled = 0                   // frames held in every channel's buffer
        var energySum: [Double] = []     // Σ of per-block weighted mean squares
        var blockCount = 0

        var windowed = [Float](repeating: 0, count: fftSize)
        var real = [Float](repeating: 0, count: fftSize / 2)
        var imag = [Float](repeating: 0, count: fftSize / 2)

        // One block, one channel → weighted mean square.
        func measureBlock(_ source: [Float], at offset: Int) -> Double {
            source.withUnsafeBufferPointer { src in
                vDSP_vmul(src.baseAddress! + offset, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))
            }

            var sum = 0.0
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    windowed.withUnsafeBufferPointer { wp in
                        wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(fftSize / 2))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))

                    // vDSP's packed real FFT returns 2× the mathematical DFT,
                    // with DC in realp[0] and Nyquist parked in imagp[0].
                    let dc = Double(rp[0]) / 2
                    let nyquist = Double(ip[0]) / 2
                    sum = dc * dc * weights[0] + nyquist * nyquist * weights[fftSize / 2]

                    for k in 1..<(fftSize / 2) {
                        let re = Double(rp[k]) / 2
                        let im = Double(ip[k]) / 2
                        // ×2 for the negative-frequency half the packed
                        // transform does not store.
                        sum += 2 * (re * re + im * im) * weights[k]
                    }
                }
            }
            // Parseval, undone: Σ|X|²/(N·Σw²) is the mean square of the signal
            // the window was applied to.
            return sum / (Double(fftSize) * windowPower)
        }

        func start(channelCount n: Int) {
            channels = n
            pending = Array(repeating: [Float](repeating: 0, count: fftSize + 8192), count: n)
            energySum = [Double](repeating: 0, count: n)
            filled = 0
        }

        let expected = Double(info.estimatedFrameCount)
        var seen = 0

        try await PCMStreamReader.stream(url: url) { samples, frames, chunkChannels in
            if channels == 0 { start(channelCount: chunkChannels) }
            let lanes = min(chunkChannels, channels)

            var consumed = 0
            while consumed < frames {
                // Grow only if a chunk is larger than the headroom; the buffer
                // is sized so this is rare.
                let capacity = pending[0].count
                let room = capacity - filled
                if room == 0 {
                    for c in 0..<channels { pending[c].append(contentsOf: [Float](repeating: 0, count: capacity)) }
                    continue
                }
                let take = min(room, frames - consumed)
                for c in 0..<lanes {
                    pending[c].withUnsafeMutableBufferPointer { dst in
                        for f in 0..<take {
                            dst[filled + f] = samples[(consumed + f) * chunkChannels + c]
                        }
                    }
                }
                filled += take
                consumed += take

                while filled >= fftSize {
                    for c in 0..<channels {
                        energySum[c] += measureBlock(pending[c], at: 0)
                    }
                    blockCount += 1
                    // Slide by one hop. 50% overlap so a transient landing on a
                    // block edge is not attenuated by the window in every block
                    // that sees it.
                    let keep = filled - hop
                    for c in 0..<channels {
                        pending[c].withUnsafeMutableBufferPointer { buf in
                            guard let base = buf.baseAddress else { return }
                            memmove(base, base + hop, keep * MemoryLayout<Float>.size)
                        }
                    }
                    filled = keep
                }
            }

            seen += frames
            if let progress, expected > 0 { progress(min(1, Double(seen) / expected)) }
        }

        guard channels > 0, blockCount > 0 else { throw Failure.tooShort }

        // Leq over the programme: mean weighted power, as dB SPL.
        let perChannel: [Double] = (0..<channels).map { c in
            let meanSquare = energySum[c] / Double(blockCount)
            guard meanSquare > 0 else { return -.infinity }
            return 10 * log10(meanSquare) + fullScaleSPL
        }

        let included = (0..<channels).filter { !excludedChannels.contains($0) }
        // Channels reach the listener as separate loudspeakers, so their
        // contributions add as POWER — not as an average of decibels, which
        // would make a five-channel mix quieter than any one of its channels.
        let combinedMeanSquare = included.reduce(0.0) { $0 + energySum[$1] / Double(blockCount) }
        let combined = combinedMeanSquare > 0
            ? 10 * log10(combinedMeanSquare) + fullScaleSPL
            : -Double.infinity

        return LeqMResult(perChannel: perChannel,
                          combined: combined,
                          includedChannels: included,
                          channelCount: channels,
                          duration: info.duration)
    }
}
