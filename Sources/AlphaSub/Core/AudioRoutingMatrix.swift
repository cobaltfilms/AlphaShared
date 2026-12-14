import Foundation

// MARK: - Which source channel is heard on which output, and how loud
//
// The monitoring of a multichannel source used to be two separate things: a
// stereo fold made by ffmpeg when the sound was extracted (four fixed modes),
// and, for SDI only, a one-source-per-output patch. Neither could say "the
// downmix to outputs 1–2 of this interface" and "LFE on output 3, centre on
// 4" in the same breath, and the Mac's own output never carried more than two
// channels at all (2026-12-08: an UltraStudio chosen as the output played a
// stereo fold).
//
// This is the one model for all of it, as in a mixing desk's routing matrix or
// easyDCP's channel routing: every output is the sum of the sources routed to
// it, each at its own gain. A downmix is a matrix; a C/LFE swap is a matrix; a
// solo is a matrix. Nothing is baked into the extracted file any more, so
// changing the routing is heard at once.
//
// Indices are ZERO-based in the API and one-based in anything shown.

public struct AudioRoutingMatrix: Equatable, Sendable {

    /// How many output channels the matrix feeds.
    public private(set) var outputs: Int
    /// How many source channels it can read.
    public private(set) var sources: Int
    /// Linear gains, `outputs` rows of `sources` columns. Zero is "not routed".
    public private(set) var gains: [Float]
    /// Outputs that are silenced whatever is routed to them. Kept apart from
    /// the gains so muting and unmuting an output gives back its routing.
    public var mutedOutputs: Set<Int> {
        didSet { compile() }
    }

    /// Only the non-zero crosspoints, for the real-time path: a 16 × 16 matrix
    /// is 256 multiplies a frame, of which a downmix uses six.
    private var taps: [Tap] = []

    struct Tap: Equatable, Sendable {
        let output: Int
        let source: Int
        let gain: Float
    }

    public static let maximumChannels = 64

    public init(outputs: Int, sources: Int) {
        self.outputs = Self.clampCount(outputs)
        self.sources = Self.clampCount(sources)
        self.gains = [Float](repeating: 0, count: self.outputs * self.sources)
        self.mutedOutputs = []
        compile()
    }

    /// Source n on output n, as far as both go.
    public static func direct(outputs: Int, sources: Int) -> AudioRoutingMatrix {
        var matrix = AudioRoutingMatrix(outputs: outputs, sources: sources)
        for channel in 0..<min(matrix.outputs, matrix.sources) {
            matrix.setGain(1, output: channel, source: channel)
        }
        return matrix
    }

    private static func clampCount(_ count: Int) -> Int {
        min(max(1, count), maximumChannels)
    }

    // MARK: Reading and editing

    public func gain(output: Int, source: Int) -> Float {
        guard output >= 0, output < outputs, source >= 0, source < sources else { return 0 }
        return gains[output * sources + source]
    }

    public mutating func setGain(_ gain: Float, output: Int, source: Int) {
        guard output >= 0, output < outputs, source >= 0, source < sources else { return }
        gains[output * sources + source] = gain.isFinite ? max(0, gain) : 0
        compile()
    }

    /// In dB, nil for "not routed".
    public func gainDB(output: Int, source: Int) -> Double? {
        let linear = gain(output: output, source: source)
        return linear > 0 ? 20 * log10(Double(linear)) : nil
    }

    /// Nil unroutes the crosspoint.
    public mutating func setGainDB(_ dB: Double?, output: Int, source: Int) {
        setGain(dB.map { Float(pow(10, $0 / 20)) } ?? 0, output: output, source: source)
    }

    /// The sources feeding `output`, with their gains.
    public func sources(feeding output: Int) -> [(source: Int, gain: Float)] {
        guard output >= 0, output < outputs else { return [] }
        return (0..<sources).compactMap { source in
            let g = gains[output * sources + source]
            return g > 0 ? (source, g) : nil
        }
    }

    /// Everything routed to `output` is taken off it.
    public mutating func clear(output: Int) {
        guard output >= 0, output < outputs else { return }
        for source in 0..<sources { gains[output * sources + source] = 0 }
        compile()
    }

    /// Exchanges what two outputs carry — the C/LFE swap an HDMI chain needs.
    public mutating func swapOutputs(_ a: Int, _ b: Int) {
        guard a != b, a >= 0, b >= 0, a < outputs, b < outputs else { return }
        for source in 0..<sources {
            gains.swapAt(a * sources + source, b * sources + source)
        }
        let aMuted = mutedOutputs.contains(a), bMuted = mutedOutputs.contains(b)
        if aMuted != bMuted {
            if aMuted { mutedOutputs.remove(a); mutedOutputs.insert(b) }
            else { mutedOutputs.remove(b); mutedOutputs.insert(a) }
        }
        compile()
    }

    /// Grows or shrinks either side, keeping every crosspoint that still fits.
    /// New outputs are silent and new sources unrouted: a routing that invents
    /// a connection is one an operator finds out about in a cinema.
    public mutating func resize(outputs newOutputs: Int, sources newSources: Int) {
        let o = Self.clampCount(newOutputs), s = Self.clampCount(newSources)
        guard o != outputs || s != sources else { return }
        var resized = [Float](repeating: 0, count: o * s)
        for output in 0..<min(o, outputs) {
            for source in 0..<min(s, sources) {
                resized[output * s + source] = gains[output * sources + source]
            }
        }
        outputs = o
        sources = s
        gains = resized
        mutedOutputs = mutedOutputs.filter { $0 < o }
        compile()
    }

    /// The source channels anybody can hear: how many channels of the
    /// programme have to be decoded. A routing that reads channel 7 needs
    /// seven, even if 3 to 6 go nowhere.
    public var requiredSourceChannels: Int {
        (taps.map(\.source).max() ?? -1) + 1
    }

    /// Outputs that carry something.
    public var activeOutputs: Set<Int> { Set(taps.map(\.output)) }

    /// Sources that reach no output.
    public func unroutedSources(of count: Int) -> [Int] {
        let used = Set(taps.map(\.source))
        return (0..<min(count, sources)).filter { !used.contains($0) }
    }

    /// Sources that reach at least one output that is not muted: what can be
    /// heard of the programme through this routing.
    public var heardSources: Set<Int> { Set(taps.map(\.source)) }

    // MARK: Solo, for monitoring

    /// This routing with only `soloed` heard: every crosspoint from any other
    /// source is taken off, and the soloed ones keep their outputs and gains
    /// (solo in place, as on a desk — the centre of a downmix is still heard
    /// on both sides, at −3 dB). An empty set is the routing unchanged.
    ///
    /// A MONITORING transform. It is meant for what is handed to an output
    /// while the operator listens, never for what is stored: the matrix a
    /// destination keeps, a preset, a package and its hashes know nothing of
    /// it. A soloed source that reaches no output is silence, not a new
    /// connection — `heardSources` tells a caller which solos will be heard.
    ///
    /// `auditioningUnrouted` changes that last rule, for a listener's own
    /// speakers: a soloed source this routing sends nowhere is then heard on
    /// outputs 1 and 2 at −3 dB each — the law a fold gives a centre channel,
    /// so an audition is never louder than the routed sound — or on output 1
    /// alone, at unity, on a one-output matrix. A desk's solo bus does the
    /// same for a channel the programme does not carry (an LFE or a
    /// hearing-impaired track on a stereo monitor). The routing's mutes are
    /// kept: an audition never unmutes an output, so with outputs 1–2 muted it
    /// is silent (`auditionOutputs` is then empty), and no soloed crosspoint
    /// is put back on an output the routing muted. Off by default: a routing
    /// that leaves for a projection chain (SDI) must stay what was chosen.
    /// `auditionedSources` names the sources this would add.
    public func soloing(_ soloed: Set<Int>, auditioningUnrouted: Bool = false) -> AudioRoutingMatrix {
        guard !soloed.isEmpty else { return self }
        let auditioned = auditioningUnrouted ? auditionedSources(soloing: soloed) : []
        var result = self
        for output in 0..<outputs {
            for source in 0..<sources where !soloed.contains(source) {
                result.gains[output * sources + source] = 0
            }
        }
        if !auditioned.isEmpty {
            let gain: Float = outputs == 1 ? 1 : Self.auditionGain
            for source in auditioned {
                for output in auditionOutputs { result.gains[output * sources + source] = gain }
            }
        }
        result.compile()
        return result
    }

    /// −3 dB: an auditioned channel on each of outputs 1 and 2.
    public static let auditionGain = Float(pow(10, -3.0 / 20))

    /// Where `soloing(_:auditioningUnrouted: true)` puts an unrouted solo:
    /// outputs 1 and 2 (1 alone on a one-output matrix), less any the
    /// routing mutes. Empty: an audition would be silent.
    public var auditionOutputs: [Int] {
        (0..<min(2, outputs)).filter { !mutedOutputs.contains($0) }
    }

    /// The soloed sources, within this matrix, that it sends to no unmuted
    /// output — the ones `soloing(_:auditioningUnrouted: true)` would put on
    /// outputs 1–2, and that a plain solo would leave silent.
    public func auditionedSources(soloing soloed: Set<Int>) -> Set<Int> {
        soloed.filter { $0 >= 0 && $0 < sources }.subtracting(heardSources)
    }

    private mutating func compile() {
        var compiled: [Tap] = []
        for output in 0..<outputs where !mutedOutputs.contains(output) {
            for source in 0..<sources {
                let g = gains[output * sources + source]
                if g > 0 { compiled.append(Tap(output: output, source: source, gain: g)) }
            }
        }
        taps = compiled
    }

    // MARK: Applying it

    /// Mixes `frameCount` frames of `source` (interleaved, `sourceChannels`
    /// wide) into `destination` (interleaved, `outputs` wide), scaled by
    /// `masterGain`.
    ///
    /// Real-time safe: no allocation, no lock. Every output sample is written,
    /// silent ones as zero — a reused buffer must never replay what it held.
    /// A crosspoint on a source the stream has not got is silence.
    public func apply(source: UnsafePointer<Float>, sourceChannels: Int, frameCount: Int,
                      into destination: UnsafeMutablePointer<Float>, masterGain: Float = 1) {
        guard frameCount > 0 else { return }
        destination.update(repeating: 0, count: frameCount * outputs)
        guard sourceChannels > 0 else { return }
        for tap in taps where tap.source < sourceChannels {
            let g = tap.gain * masterGain
            var s = source + tap.source
            var d = destination + tap.output
            for _ in 0..<frameCount {
                d.pointee += s.pointee * g
                s += sourceChannels
                d += outputs
            }
        }
    }
}

// MARK: - Codable

extension AudioRoutingMatrix: Codable {
    private enum CodingKeys: String, CodingKey { case outputs, sources, gains, mutedOutputs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let outputs = try c.decode(Int.self, forKey: .outputs)
        let sources = try c.decode(Int.self, forKey: .sources)
        self.init(outputs: outputs, sources: sources)
        let stored = try c.decode([Float].self, forKey: .gains)
        // A file from somebody else's Mac is checked, not trusted: a short or
        // long gains list would index out of the matrix on the audio thread.
        guard stored.count == self.outputs * self.sources else {
            throw DecodingError.dataCorruptedError(forKey: .gains, in: c,
                debugDescription: "expected \(self.outputs * self.sources) gains, found \(stored.count)")
        }
        gains = stored.map { $0.isFinite ? max(0, min($0, 16)) : 0 }
        mutedOutputs = Set((try c.decodeIfPresent([Int].self, forKey: .mutedOutputs) ?? [])
            .filter { $0 >= 0 && $0 < self.outputs })
        compile()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(outputs, forKey: .outputs)
        try c.encode(sources, forKey: .sources)
        try c.encode(gains, forKey: .gains)
        try c.encode(mutedOutputs.sorted(), forKey: .mutedOutputs)
    }
}
