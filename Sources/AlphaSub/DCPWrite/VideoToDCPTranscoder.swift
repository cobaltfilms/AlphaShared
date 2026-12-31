import Foundation
import AVFoundation
import CoreVideo
import AlphaSubCore
import AlphaSubColor
import AlphaSubJ2K

// MARK: - A video file becomes a picture track file
//
// Decode -> fit -> colour-convert -> JPEG2000 -> wrap. The first three are
// `DCDMFrameConverter`, the fourth is `J2KEncoder`, the fifth is
// `SMPTEMXFWriter.writePicture`; this is the loop that drives them and the
// place where the two questions that decide whether a package is honest get
// answered:
//
//   * WHAT RATE. A 23.976 master is not a DCP. Conforming it to 24 is a
//     legitimate, ordinary thing to do — it is what a lab does — but it plays
//     the picture 0.1% fast and the sound has to be pulled the same way or the
//     two drift a frame every 42 seconds. Resampling instead holds the running
//     time and repeats frames, which judders. Neither is a default worth
//     picking silently, so `RateHandling` is explicit and the mismatch is
//     reported back either way.
//
//   * HOW BIG. DCI's 250 Mb/s is a per-frame byte ceiling, and the encoder
//     rate-controls to it. The largest frame produced is measured and returned
//     so the caller can say the package is inside its budget rather than
//     assume it.

public struct VideoToDCPTranscoder: Sendable {

    public enum TranscodeError: LocalizedError {
        case noVideoTrack
        case readerFailed(String)
        case cancelled

        public var errorDescription: String? {
            switch self {
            case .noVideoTrack:
                return String(localized: "That file has no video track to make a DCP from.")
            case .readerFailed(let m):
                return String(localized: "Reading the video failed: \(m)")
            case .cancelled:
                return String(localized: "DCP creation cancelled.")
            }
        }
    }

    /// How a source frame rate that is not the target's gets there.
    public enum RateHandling: String, Sendable, Codable, CaseIterable {
        /// Keep every frame, one for one, and let the running time change.
        /// The film pull-up: 23.976 -> 24 plays 0.1% fast, and the sound must
        /// be pulled the same way.
        case conform
        /// Hold the running time and pick the nearest source frame for each
        /// target frame, repeating or dropping as needed.
        case resample
    }

    public struct Request: Sendable {
        public var source: URL
        public var profile: DCIProfile
        public var sourceSpace: ColorSpace
        public var adaptation: ChromaticAdaptation
        public var rateHandling: RateHandling
        /// The part of the source that is the picture — see
        /// `DCDMFrameConverter.sourceCrop`. Nil is the whole frame.
        public var sourceCrop: CGRect?
        /// The picture's data rate, bits per second. DCI's 250 Mb/s is the
        /// default and the ceiling.
        public var bitRate: Int
        /// Where in the source the picture starts, in OUTPUT frames (at the
        /// target rate), and how many to make; nil runs to the end. A reel of
        /// a composition is a span of its source, and encoding the whole
        /// source for every reel would be hours of frames nobody ships.
        public var firstFrame: Int
        public var frameCount: Int?
        public var outputURL: URL
        public var assetUUID: UUID
        public var interOpLabels: Bool
        public var crypto: SMPTEMXFWriter.Crypto?
        /// Frames encoded at once. Each subprocess also gets
        /// `threadsPerFrame`, so the product is the core budget.
        ///
        /// One single-threaded process per core. Measured 2026-11-12 with the
        /// export's argv on real frames, on five Macs (M1 Max, M2, M2 Ultra,
        /// M4 Pro, M4 Max), at 2K and 4K: the old default — a quarter of the
        /// cores, four threads each — was the slowest layout on every one of
        /// them (M2 Ultra 2K: 24 fps against 60), and one process per core was
        /// the fastest or within a few percent everywhere. Grok's threads
        /// within one frame scale much worse than separate frames do. Memory
        /// stays small: ~150 MB per process at 4K, ~50 MB at 2K.
        public var concurrentFrames: Int
        public var threadsPerFrame: Int
        /// An explicit `grk_compress`; nil finds the bundled one. Tests and
        /// benchmarks set it — a test runner's main bundle does not carry the
        /// package's resource bundles, so there the lookup falls through to
        /// whatever Grok Homebrew has installed.
        public var encoderBinary: String? = nil
        /// Where the intermediate codestreams live. Nil = a temporary
        /// directory beside the OUTPUT — not the system temp directory, which
        /// is on the boot volume: a feature is tens of gigabytes of `.j2c`,
        /// roughly what the finished essence weighs, and the operator already
        /// chose a volume with room for that when they chose where to save.
        public var scratchDirectory: URL?
        /// Delete the intermediates afterwards. Off keeps them, for a caller
        /// that wants to re-wrap without re-encoding.
        public var cleanUpScratch: Bool

        public init(source: URL,
                    profile: DCIProfile,
                    sourceSpace: ColorSpace = .rec709,
                    adaptation: ChromaticAdaptation = .bradford,
                    rateHandling: RateHandling = .conform,
                    sourceCrop: CGRect? = nil,
                    bitRate: Int = DCIFrameRate.maximumBitRate,
                    firstFrame: Int = 0,
                    frameCount: Int? = nil,
                    outputURL: URL,
                    assetUUID: UUID = UUID(),
                    interOpLabels: Bool = false,
                    crypto: SMPTEMXFWriter.Crypto? = nil,
                    concurrentFrames: Int = max(2, ProcessInfo.processInfo.activeProcessorCount),
                    threadsPerFrame: Int = 1,
                    scratchDirectory: URL? = nil,
                    cleanUpScratch: Bool = true) {
            self.source = source
            self.profile = profile
            self.sourceSpace = sourceSpace
            self.adaptation = adaptation
            self.rateHandling = rateHandling
            self.sourceCrop = sourceCrop
            self.bitRate = min(max(1, bitRate), DCIFrameRate.maximumBitRate)
            self.firstFrame = max(0, firstFrame)
            self.frameCount = frameCount.map { max(0, $0) }
            self.outputURL = outputURL
            self.assetUUID = assetUUID
            self.interOpLabels = interOpLabels
            self.crypto = crypto
            self.concurrentFrames = max(1, concurrentFrames)
            self.threadsPerFrame = max(1, threadsPerFrame)
            self.scratchDirectory = scratchDirectory
            self.cleanUpScratch = cleanUpScratch
        }

        /// Roughly what the intermediates will weigh, for a UI that should say
        /// so before an operator starts a job that fills a disk.
        public func estimatedScratchBytes(frameCount: Int) -> Int {
            frameCount * profile.frameRate.frameBytes(atBitRate: bitRate)
        }
    }

    public enum Phase: Sendable {
        case encoding
        case wrapping
    }

    public struct Result: Sendable {
        public var frameCount: Int
        public var largestFrameBytes: Int
        public var totalEssenceBytes: Int
        /// The source's own frame rate, and whether it matched the target.
        public var sourceFrameRate: Double
        public var rateWasConformed: Bool

        public var averageFrameBytes: Int {
            frameCount > 0 ? totalEssenceBytes / frameCount : 0
        }
        /// True when every frame fits DCI's per-frame ceiling.
        public func isWithinBudget(_ profile: DCIProfile) -> Bool {
            largestFrameBytes <= profile.maximumFrameBytes
        }
    }

    public init() {}

    /// Runs the whole transcode. `progress` returns false to cancel.
    public func run(_ request: Request,
                    progress: @escaping @Sendable (Phase, Int, Int) -> Bool) throws -> Result {
        let asset = AVURLAsset(url: request.source)
        guard let track = assetVideoTrack(asset) else { throw TranscodeError.noVideoTrack }

        let sourceFPS = Double(track.nominalFrameRate)
        let targetFPS = Double(request.profile.frameRate.value)
        let rateMatches = abs(sourceFPS - targetFPS) < 0.001

        let scratch = try makeScratchDirectory(request)
        defer { if request.cleanUpScratch { try? FileManager.default.removeItem(at: scratch) } }

        let framePaths = try encodeFrames(request: request,
                                          asset: asset,
                                          track: track,
                                          scratch: scratch,
                                          sourceFPS: sourceFPS,
                                          targetFPS: targetFPS,
                                          progress: progress)

        let sizes: [Int] = framePaths.map { url in
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            return (attributes?[.size] as? NSNumber)?.intValue ?? 0
        }

        try SMPTEMXFWriter.writePicture(frames: framePaths,
                                        editRateNum: request.profile.frameRate.value,
                                        assetUUID: request.assetUUID,
                                        interOpLabels: request.interOpLabels,
                                        color: .dcdmXYZ,
                                        crypto: request.crypto,
                                        to: request.outputURL) { done, total in
            // The bridge reads the frames strictly in order and reports after
            // each is in the MXF, so frame `done - 1` is no longer needed.
            // Deleted now, the frames shrink as the MXF grows and the peak is
            // one copy of the picture instead of two — about 90 GB saved on a
            // feature at 120 Mb/s (2026-10-05). Kept when the caller asked to
            // keep the scratch.
            if request.cleanUpScratch, done > 0, done <= framePaths.count {
                try? FileManager.default.removeItem(at: framePaths[done - 1])
            }
            return progress(.wrapping, done, total)
        }

        return Result(frameCount: framePaths.count,
                      largestFrameBytes: sizes.max() ?? 0,
                      totalEssenceBytes: sizes.reduce(0, +),
                      sourceFrameRate: sourceFPS,
                      rateWasConformed: !rateMatches)
    }

    // MARK: The decode/encode loop

    private func encodeFrames(request: Request,
                              asset: AVURLAsset,
                              track: AVAssetTrack,
                              scratch: URL,
                              sourceFPS: Double,
                              targetFPS: Double,
                              progress: @escaping @Sendable (Phase, Int, Int) -> Bool) throws -> [URL] {
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) }
        catch { throw TranscodeError.readerFailed(error.localizedDescription) }

        // 16-bit RGBA out of the decoder, so a 10- or 12-bit master keeps its
        // depth all the way to the essence.
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBALE,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
        ])
        output.alwaysCopiesSampleData = false
        // The span, as source time. Conforming keeps every source frame, so
        // output frame n IS source frame n; resampling holds the running time,
        // so output frame n is at n / targetFPS.
        let startSeconds = request.rateHandling == .conform
            ? Double(request.firstFrame) / max(sourceFPS, 1)
            : Double(request.firstFrame) / targetFPS
        if request.firstFrame > 0 {
            reader.timeRange = CMTimeRange(start: CMTime(seconds: startSeconds, preferredTimescale: 600_000),
                                           duration: .positiveInfinity)
        }
        let limit = request.frameCount
        guard reader.canAdd(output) else {
            throw TranscodeError.readerFailed(String(localized: "The video format can't be read at 16 bits."))
        }
        reader.add(output)
        guard reader.startReading() else {
            throw TranscodeError.readerFailed(reader.error?.localizedDescription
                                              ?? String(localized: "unknown error"))
        }

        let converter = DCDMFrameConverter(profile: request.profile,
                                           sourceSpace: request.sourceSpace,
                                           adaptation: request.adaptation,
                                           sourceCrop: request.sourceCrop)
        let encoder = J2KEncoder(binaryOverride: request.encoderBinary,
                                 threadCount: request.threadsPerFrame, bitRate: request.bitRate)
        guard encoder.isAvailable else { throw J2KEncoder.EncodeError.encoderMissing }

        // An estimate only — a variable-frame-rate source has no exact count
        // until it has been read. Progress therefore reports against the
        // estimate and the final count is whatever came out.
        let duration = CMTimeGetSeconds(assetDuration(asset))
        let estimated = limit ?? max(1, Int(((duration - startSeconds) * targetFPS).rounded()))

        let queue = DispatchQueue(label: "alphadcp.j2k.encode", attributes: .concurrent)
        let group = DispatchGroup()
        let slots = DispatchSemaphore(value: request.concurrentFrames)
        let state = EncodeState()

        var frameIndex = 0
        var nextTargetTime = startSeconds
        let targetStep = 1.0 / targetFPS

        /// What one pass of the read loop decided.
        enum Step { case next, finished }

        // One autorelease pool PER FRAME. This loop runs on a background thread
        // that never drains a pool of its own, so every frame's decoded buffer
        // — and Core Image's references to it — stayed alive until the loop
        // ended. On a 4K ProRes 4444 XQ master the decoder's buffer pool ran
        // dry after about 1,950 frames and AVFoundation stopped with "Cannot
        // Decode" (-11821 / -12137), at a different frame each run
        // (2026-09-10). Released per frame, the pool never runs out.
        while true {
            let step: Step = try autoreleasepool { () throws -> Step in
                guard let sample = output.copyNextSampleBuffer() else { return .finished }
                if state.isCancelled { return .finished }
                if let limit, frameIndex >= limit { return .finished }
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return .next }
                // A time range starting mid-frame hands back the frame that
                // contains the start; conforming counts whole source frames, so
                // one that began before the span is not the span's first.
                if request.rateHandling == .conform, request.firstFrame > 0 {
                    let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
                    if pts + 0.5 / max(sourceFPS, 1) < startSeconds { return .next }
                }

                if request.rateHandling == .resample {
                    // Hold the running time: emit target frames until the clock
                    // catches up with the NEXT source frame, so a source frame
                    // that spans two target slots is written twice and one that
                    // spans none is skipped.
                    let start = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
                    let sampleDuration = CMSampleBufferGetDuration(sample)
                    let step = sampleDuration.isNumeric ? CMTimeGetSeconds(sampleDuration) : 1.0 / max(sourceFPS, 1)
                    let end = start + step
                    if nextTargetTime >= end { return .next }
                    var planar: Data?
                    while nextTargetTime < end, limit.map({ frameIndex < $0 }) ?? true {
                        if planar == nil { planar = try converter.planarFrame(from: buffer) }
                        try dispatchEncode(planar!, index: frameIndex, scratch: scratch,
                                           encoder: encoder, profile: request.profile,
                                           queue: queue, group: group, slots: slots,
                                           state: state, estimated: estimated, progress: progress)
                        frameIndex += 1
                        nextTargetTime += targetStep
                    }
                } else {
                    let planar = try converter.planarFrame(from: buffer)
                    try dispatchEncode(planar, index: frameIndex, scratch: scratch,
                                       encoder: encoder, profile: request.profile,
                                       queue: queue, group: group, slots: slots,
                                       state: state, estimated: estimated, progress: progress)
                    frameIndex += 1
                }
                return .next
            }
            if step == .finished { break }
        }

        group.wait()
        // A reader that fails mid-file ends the loop exactly as the end of the
        // file does. Unchecked, the picture came out short and nothing said
        // why: 1,952 frames of a requested 2,000 from a real ProRes 4444 XQ
        // master, found only by counting (2026-09-10).
        let readerFailure = reader.status == .failed ? reader.error : nil
        reader.cancelReading()

        if let failure = state.failure { throw failure }
        if state.isCancelled { throw TranscodeError.cancelled }
        if let readerFailure {
            let made = "\(frameIndex)"
            throw TranscodeError.readerFailed(
                String(localized: "\(readerFailure.localizedDescription) — after \(made) frames") + readerDetail(readerFailure))
        }

        return (0..<frameIndex).map { scratch.appendingPathComponent(frameName($0)) }
    }

    private func dispatchEncode(_ planar: Data,
                                index: Int,
                                scratch: URL,
                                encoder: J2KEncoder,
                                profile: DCIProfile,
                                queue: DispatchQueue,
                                group: DispatchGroup,
                                slots: DispatchSemaphore,
                                state: EncodeState,
                                estimated: Int,
                                progress: @escaping @Sendable (Phase, Int, Int) -> Bool) throws {
        slots.wait()
        if let failure = state.failure { slots.signal(); throw failure }
        let output = scratch.appendingPathComponent(frameName(index))
        queue.async(group: group) {
            defer { slots.signal() }
            if state.isCancelled || state.failure != nil { return }
            do {
                try encoder.encode(planar: planar, profile: profile, to: output,
                                   stopWhen: { state.isCancelled })
            } catch is CancellationError {
                // Cancelled between two tries of this frame: no failure to
                // report, the run ends as cancelled.
                return
            } catch {
                state.fail(error)
                return
            }
            let done = state.completeOne()
            if !progress(.encoding, done, max(estimated, done)) { state.cancel() }
        }
    }

    /// The underlying error AVFoundation wraps its own in, which is where the
    /// actionable part usually is (a network read, a decoder refusing a frame).
    private func readerDetail(_ error: Error) -> String {
        let ns = error as NSError
        var parts = [" [\(ns.domain) \(ns.code)"]
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            parts.append("; \(underlying.domain) \(underlying.code)")
        }
        return parts.joined() + "]"
    }

    // MARK: Plumbing

    /// Zero-padded so the manifest order and the directory order agree — the
    /// wrap reads the list we hand it, but a human debugging the scratch
    /// directory reads `ls`, and those two disagreeing is a bug that looks
    /// like a codec fault.
    private func frameName(_ index: Int) -> String {
        String(format: "%08d.j2c", index)
    }

    private func makeScratchDirectory(_ request: Request) throws -> URL {
        let base = request.scratchDirectory
            ?? request.outputURL.deletingLastPathComponent()
                .appendingPathComponent(".alphadcp-transcode-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private func assetVideoTrack(_ asset: AVURLAsset) -> AVAssetTrack? {
        asset.tracks(withMediaType: .video).first
    }

    private func assetDuration(_ asset: AVURLAsset) -> CMTime {
        asset.duration
    }
}

/// Shared mutable state for the encode fan-out: the completed count, the first
/// failure, and cancellation. Small enough to be a lock rather than an actor —
/// the encode threads are synchronous subprocess waits, and making them async
/// would buy nothing but hops.
private final class EncodeState: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = 0
    private var firstFailure: Error?
    private var cancelled = false

    var failure: Error? { lock.lock(); defer { lock.unlock() }; return firstFailure }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    func completeOne() -> Int {
        lock.lock(); defer { lock.unlock() }
        completed += 1
        return completed
    }

    func fail(_ error: Error) {
        lock.lock(); defer { lock.unlock() }
        if firstFailure == nil { firstFailure = error }
    }

    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}
