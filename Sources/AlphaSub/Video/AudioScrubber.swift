import Foundation
import AVFoundation

/// Tape-style audio scrubbing ("jog audio") for timeline drags.
///
/// `AVPlayer` produces no sound while it is being seek-chased, so scrub audio
/// is synthesised here instead: a window of programme audio around the grab
/// point is decoded once into memory, and every drag update plays a short
/// grain lifted from the current position — reversed when the drag moves
/// backwards. Grains are *chained* (a new one starts when the previous one
/// runs out) rather than interrupting each other; that is what produces the
/// jog-wheel sound instead of a 60 Hz buzz.
///
/// The whole object lives on the main actor — drags are main-thread events —
/// and only the decode runs off it.
@MainActor
public final class AudioScrubber {

    /// One grain. ~80 ms is the sweet spot: long enough to carry pitch, short
    /// enough that the sound tracks the cursor.
    private nonisolated static let grainSeconds  = 0.08
    /// Raised-cosine ramp at both ends of a grain, to kill the clicks that
    /// slicing arbitrary sample positions would otherwise produce.
    private nonisolated static let fadeSeconds   = 0.006
    /// How much audio to decode around the grab point. A drag that wanders
    /// past the edge simply goes quiet rather than stalling on a re-decode.
    private nonisolated static let windowSeconds = 20.0
    /// Below this the cursor counts as parked and no grain is emitted.
    private nonisolated static let minMoveSeconds = 0.0005

    private let engine = AVAudioEngine()
    private let node   = AVAudioPlayerNode()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                       sampleRate: 48_000,
                                       channels: 1,
                                       interleaved: false)!

    /// Decoded mono window and the media time of its first sample.
    private var window: [Float] = []
    private var windowStart: Double = 0
    private var decodeTask: Task<Void, Never>?

    /// Position the last grain was lifted from, and when the next one may go
    /// out (so grains chain instead of stacking).
    private var lastPosition: Double?
    private var nextGrainAt: CFAbsoluteTime = 0
    private var active = false
    private var pendingScrub: Double?
    /// A scrub that arrived before the window had finished decoding, held so it
    /// can be played the moment the samples land. A mouse drag doesn't need
    /// this — it sends a position every few milliseconds, so one lost grain at
    /// the start is inaudible. A keyboard frame-step sends ONE position per
    /// key press, and dropping the first one means the first arrow key of every
    /// session is silent.

    public init() {}

    /// True once the window around the grab point has finished decoding.
    public var hasWindow: Bool { !window.isEmpty }
    /// Grains handed to the audio device this session (diagnostics/tests).
    public private(set) var grainsScheduled = 0
    /// Set when the audio engine refused to start — the session stays silent.
    public private(set) var engineError: String?
    /// Whether the player node is actually running.
    public var isRendering: Bool { node.isPlaying }
    /// Decoded window length in samples (diagnostics/tests).
    public var windowSampleCount: Int { window.count }
    /// The samples a grain at `time` would play — the audible payload, without
    /// touching the audio device. Test seam.
    public func debugGrain(at time: Double, reversed: Bool) -> [Float]? {
        guard let buffer = makeGrain(at: time, reversed: reversed),
              let data = buffer.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
    }

    // MARK: - Drag lifecycle

    /// Start a scrub session: decode a window around `time` and spin the audio
    /// engine up. A `nil` URL, or media with no audio track, leaves the session
    /// silent rather than failing.
    ///
    /// `from` seeds the position the first grain is measured against. A drag
    /// leaves it nil — the grab itself is not a movement, and the first
    /// `scrub(to:)` establishes the reference. A keyboard step passes the
    /// playhead it is stepping *from*, so its very first press already has a
    /// direction and a distance to play.
    public func begin(url: URL?, around time: Double, from position: Double? = nil) {
        end()
        guard let url else { return }
        active = true
        lastPosition = position
        nextGrainAt = 0

        let start = max(0, time - Self.windowSeconds / 2)
        windowStart = start
        window = []
        let rate = format.sampleRate
        decodeTask = Task.detached(priority: .userInitiated) {
            let samples = await AudioScrubber.decode(url: url, from: start,
                                                     duration: Self.windowSeconds,
                                                     sampleRate: rate)
            await MainActor.run { [weak self] in
                guard let self, self.active else { return }
                self.window = samples
                if let pending = self.pendingScrub {
                    self.pendingScrub = nil
                    self.scrub(to: pending)
                }
            }
        }
        startEngine()
    }

    /// Feed a new drag position. Emits at most one grain per grain-length.
    public func scrub(to time: Double) {
        guard active, !window.isEmpty else {
            // Hold the newest position rather than the first: while the window
            // decodes the user may already have stepped several frames, and
            // what they want to hear is where they are now.
            if active { pendingScrub = time }
            return
        }
        defer { lastPosition = time }
        guard let previous = lastPosition else { return }
        let delta = time - previous
        guard abs(delta) >= Self.minMoveSeconds else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now >= nextGrainAt else { return }
        guard let grain = makeGrain(at: time, reversed: delta < 0) else { return }
        nextGrainAt = now + Self.grainSeconds
        node.scheduleBuffer(grain, at: nil, options: [])
        grainsScheduled += 1
        if !node.isPlaying { node.play() }
    }

    /// End the session and release the audio device.
    public func end() {
        active = false
        decodeTask?.cancel()
        decodeTask = nil
        window = []
        lastPosition = nil
        pendingScrub = nil
        nextGrainAt = 0
        if node.isPlaying { node.stop() }
        if engine.isRunning { engine.stop() }
    }

    // MARK: - Engine

    private func startEngine() {
        if node.engine == nil {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
        }
        guard !engine.isRunning else { return }
        do {
            try engine.start()
            engineError = nil
        } catch {
            // No audio device (or it disappeared): scrubbing stays silent.
            engineError = error.localizedDescription
            active = false
        }
    }

    /// Cut one grain out of the decoded window, ramped at both ends. When the
    /// drag runs backwards the grain is read backwards too, which is what a
    /// tape jogged in reverse sounds like.
    private func makeGrain(at time: Double, reversed: Bool) -> AVAudioPCMBuffer? {
        let rate = format.sampleRate
        let count = Int(Self.grainSeconds * rate)
        guard count > 0 else { return nil }
        // Reading backwards starts `count` samples earlier so the grain still
        // covers the audio the cursor just passed over.
        let originFrame = Int((time - windowStart) * rate) - (reversed ? count : 0)
        guard originFrame + count > 0, originFrame < window.count else { return nil }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(count)),
              let dst = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(count)

        let fade = max(1, Int(Self.fadeSeconds * rate))
        for i in 0..<count {
            let src = originFrame + (reversed ? count - 1 - i : i)
            var v: Float = (src >= 0 && src < window.count) ? window[src] : 0
            // Raised-cosine in/out ramps.
            if i < fade {
                v *= Float(0.5 - 0.5 * cos(Double(i) / Double(fade) * .pi))
            } else if i >= count - fade {
                let k = count - 1 - i
                v *= Float(0.5 - 0.5 * cos(Double(k) / Double(fade) * .pi))
            }
            dst[i] = v
        }
        return buffer
    }

    // MARK: - Decode

    /// Decode `duration` seconds of audio starting at `start` into a mono
    /// Float32 array at `sampleRate`. Any layout downmixes — the channel
    /// layout tag is required for that on multichannel (5.1) sources, without
    /// it the reader refuses the mono output setting.
    private nonisolated static func decode(url: URL, from start: Double,
                                           duration: Double,
                                           sampleRate: Double) async -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
              let track = tracks.first else { return [] }

        var mono = AudioChannelLayout()
        mono.mChannelLayoutTag = kAudioChannelLayoutTag_Mono
        let layout = Data(bytes: &mono, count: MemoryLayout<AudioChannelLayout>.size)

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM as UInt32,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVChannelLayoutKey: layout,
        ]

        guard let reader = try? AVAssetReader(asset: asset) else { return [] }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       duration: CMTime(seconds: duration, preferredTimescale: 600))
        guard reader.startReading() else { return [] }

        var samples = [Float]()
        samples.reserveCapacity(Int(duration * sampleRate))
        while let sb = output.copyNextSampleBuffer() {
            guard let block = sb.dataBuffer else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length > 0 else { continue }
            var bytes = [UInt8](repeating: 0, count: length)
            let status = bytes.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length,
                                           destination: $0.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { continue }
            bytes.withUnsafeBytes { raw in
                let floats = raw.bindMemory(to: Float.self)
                samples.append(contentsOf: floats)
            }
            if Task.isCancelled { break }
        }
        reader.cancelReading()
        return samples
    }
}
