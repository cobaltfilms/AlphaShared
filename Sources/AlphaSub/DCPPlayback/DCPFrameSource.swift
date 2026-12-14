import Foundation
import CoreVideo
import AlphaSubColor

// MARK: - Multi-reel global↔local frame mapping (pure, testable)
//
// Maps a global frame index (across all reels concatenated) to the segment
// that owns it and the local frame index within that segment. Kept pure so
// the mapping logic is unit-testable without a real MXF.

public struct ReelSegmentMap: Sendable {
    /// A located frame: which segment it lives in and the local index within
    /// that segment.
    public struct Location: Sendable, Equatable {
        public let segment: Int
        public let local: Int
        public init(segment: Int, local: Int) {
            self.segment = segment
            self.local = local
        }
    }

    /// Cumulative start offset (global frame index) of each segment.
    public let offsets: [Int]
    /// Frame count of each segment.
    public let counts: [Int]
    /// Total frames across all segments.
    public let total: Int

    public init(counts: [Int]) {
        self.counts = counts
        var off: [Int] = []
        var acc = 0
        for c in counts {
            off.append(acc)
            acc += c
        }
        self.offsets = off
        self.total = acc
    }

    /// Returns the segment + local frame for a global frame index, or nil if
    /// the global index is out of range.
    public func locate(_ globalIndex: Int) -> Location? {
        guard globalIndex >= 0, globalIndex < total else { return nil }
        for i in offsets.indices where globalIndex >= offsets[i]
            && globalIndex < offsets[i] + counts[i] {
            return Location(segment: i, local: globalIndex - offsets[i])
        }
        return nil
    }
}

// MARK: - Decode-ahead DCP frame source
//
// Bridges the single-threaded, single-FileHandle MXFPictureReader to the
// many-frames-at-once appetite of real-time playback. The whole per-frame
// pipeline — read → Grok decode → X'Y'Z'→Rec709 conversion — runs OFF the main
// thread here, and the cache holds display-ready CVPixelBuffers, so the player
// only has to wrap + enqueue on the main actor.
//
// Throughput (see grok-dcp-playback memory): Grok decode now runs
// multithreaded (-H 4 ≈ 17 ms for a 2K frame at preview reduce; a crash-by-
// signal retries once at -H 1, the historically safe mode), and parallelism
// also comes from decoding several FRAMES at once. Full-res 2K decode is
// ~25 ms/frame multithreaded; a reduced-resolution preview (-r 1 → 1024-wide)
// is a quarter the pixels to convert — the difference between "far from real
// time" and smooth.
//
// Concurrency model:
//   • Codestream extraction (seek + read) touches the shared FileHandle, so it
//     is serial — on `CodestreamReader`'s own queue, NOT on this actor. It is
//     cheap on a local disk and anything but on a busy file server: a read
//     that waits a second for the server, made on this actor, held up every
//     other call to it for that second, including the display loop asking for
//     a frame that was already decoded and in the cache.
//   • Decode + convert (the expensive part) run off-actor in detached tasks,
//     capped by a cancellation-aware semaphore at ~perf-core count and marked
//     userInitiated so the Grok subprocess runs on the performance cores.

// MARK: - Picture that is not a JPEG 2000 track file

/// A reel's picture supplied as planar X'Y'Z' — the shape Grok decodes to — for
/// picture that has no JPEG 2000 track file yet: a linked video, before the DCP
/// is exported. Everything after the planes (colour, cache, display) is the same
/// path as a track file's, so what plays is what the export will encode.
public protocol DCPPlanarPictureProvider: Sendable {
    /// Frames available, counted from the start of the file.
    var frameCount: Int { get }
    /// Planar X'Y'Z' for frame `index` of the file: the X plane, then Y, then
    /// Z, one little-endian 16-bit sample per pixel with `precision`
    /// significant bits.
    func planarFrame(at index: Int) async throws -> DCPPlanarFrame
}

/// One frame from a `DCPPlanarPictureProvider`.
public struct DCPPlanarFrame: Sendable {
    public let width: Int
    public let height: Int
    public let precision: Int
    public let planarData: Data

    public init(width: Int, height: Int, precision: Int, planarData: Data) {
        self.width = width
        self.height = height
        self.precision = precision
        self.planarData = planarData
    }
}

/// Reads the picture files a frame at a time, one read after another, on a
/// queue of its own.
///
/// The frame source used to do this on its own actor, which made every read a
/// moment when the actor could answer nothing else. Measured against a 2K
/// package on a file server over 10 GbE (2026-12-01): 1.3–2 ms a frame while
/// the server was at ease, but 24 ms a frame, with stalls of 0.1–1.3 s, while
/// it was busy — and for those milliseconds the display loop's request for the
/// frame due on screen, decoded long before and sitting in the cache, waited
/// behind the read of a frame a second and a half ahead. The look-ahead was
/// there and could not be used. A read now holds up only other reads.
///
/// Not an actor either: a blocking read does not belong on Swift's cooperative
/// threads, of which there are only as many as cores.
final class CodestreamReader: @unchecked Sendable {
    private let segments: [DCPFrameSource.Segment]
    private let map: ReelSegmentMap
    private let queue = DispatchQueue(label: "be.cobaltfilms.dcp.codestream-reader", qos: .userInitiated)
    private let lock = NSLock()
    private var delayForTesting: (@Sendable (Int) -> TimeInterval)?

    init(segments: [DCPFrameSource.Segment], map: ReelSegmentMap) {
        self.segments = segments
        self.map = map
    }

    /// Ask for the codestream of global frame `index`. The read takes its
    /// place in the queue NOW, before this returns; `Request.value()` waits
    /// for it.
    ///
    /// Taking the place at once is what keeps a look-ahead reading the file
    /// forwards: the frame source arms frames 30, 31, 32… in that order, but
    /// the tasks that decode them start in whatever order the scheduler
    /// likes, and a request made from inside each task reached the file as
    /// 30, 31, 33, 34, 32. A file server reads ahead for a client that reads
    /// in sequence.
    ///
    /// A request cancelled while it waits its turn is not read at all: after
    /// a seek the frames queued for the old position would otherwise all be
    /// fetched first, ahead of the one frame now wanted.
    func request(_ index: Int) -> Request {
        let request = Request()
        queue.async { [self] in
            if request.isCancelled {
                request.finish(.failure(CancellationError()))
            } else {
                request.finish(Result { try self.read(index) })
            }
        }
        return request
    }

    /// One frame's read, queued. Awaited once, by the task that decodes it.
    final class Request: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<Data, Error>?
        private var continuation: CheckedContinuation<Data, Error>?
        private var cancelled = false

        fileprivate var isCancelled: Bool { lock.withLock { cancelled } }

        fileprivate func finish(_ outcome: Result<Data, Error>) {
            let waiting: CheckedContinuation<Data, Error>? = lock.withLock {
                result = outcome
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(with: outcome)
        }

        /// The codestream, once its turn has come. Cancelling the waiting
        /// task gives the read up if it has not started.
        func value() async throws -> Data {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let ready: Result<Data, Error>? = lock.withLock {
                        if result == nil { self.continuation = continuation }
                        return result
                    }
                    if let ready { continuation.resume(with: ready) }
                }
            } onCancel: {
                lock.withLock { cancelled = true }
            }
        }
    }

    /// Only ever called on `queue`: each reader's file handle is not safe to
    /// share, and neither is the frame index it builds on first use.
    private func read(_ index: Int) throws -> Data {
        guard let location = map.locate(index) else {
            throw MXFPictureReader.ReaderError.frameOutOfRange(index)
        }
        if let delay = lock.withLock({ delayForTesting })?(index), delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }
        let segment = segments[location.segment]
        guard let reader = segment.reader else {
            // Picture from a provider is never queued here.
            throw MXFPictureReader.ReaderError.frameOutOfRange(index)
        }
        return try reader.codestream(at: segment.entryPoint + location.local)
    }

    /// Make reads slow, as a busy server does. For tests.
    func setDelayForTesting(_ delay: (@Sendable (Int) -> TimeInterval)?) {
        lock.withLock { delayForTesting = delay }
    }
}

public actor DCPFrameSource {

    /// A display-ready frame: a BGRA8 pixel buffer at the (reduced) preview
    /// resolution. CVPixelBuffer is a thread-safe CF type.
    public struct DisplayFrame: @unchecked Sendable {
        public let pixelBuffer: CVPixelBuffer
        public let width: Int
        public let height: Int
    }

    /// One reel's picture track inside a multi-reel composition. The reader
    /// owns its own FileHandle (one per MXF); segments are concatenated in
    /// global-frame-index order to form the full composition timeline.
    struct Segment {
        /// The track file, or nil when the picture comes from `provider`.
        let reader: MXFPictureReader?
        let provider: (any DCPPlanarPictureProvider)?
        /// First frame of the file this segment plays — the reel's EntryPoint.
        /// Non-zero whenever the CPL windows the essence, which is the normal
        /// case for a reel whose asset is longer than the reel.
        let entryPoint: Int
        let localFrameCount: Int
        /// First global frame index covered by this segment.
        let globalOffset: Int
    }

    /// One reel's picture, as the composition windows it.
    ///
    /// `entryPoint` and `duration` are the CPL's, not the file's. A reel plays
    /// the slice its composition asks for: an asset assigned in the reel editor
    /// is trimmed to the reel's length rather than redefining it (RDD 52 §8.2
    /// wants every track in a reel to share one Duration), so a source that
    /// concatenated whole MXFs put every later reel at the wrong time the
    /// moment one asset stopped matching its reel exactly.
    public struct PictureSegment: Sendable {
        /// The track file, or nil for picture from `provider`.
        public let reader: MXFPictureReader?
        /// Picture with no track file yet — a linked video — or nil.
        public let provider: (any DCPPlanarPictureProvider)?
        public let pictureKey: Data?
        /// First frame of the file to play. Clamped to the file on open.
        public let entryPoint: Int
        /// Frames to play from `entryPoint`, or nil for "to the end of the
        /// file" — what a loose MXF with no composition around it means.
        public let duration: Int?

        public init(reader: MXFPictureReader, pictureKey: Data? = nil,
                    entryPoint: Int = 0, duration: Int? = nil) {
            self.reader = reader
            self.provider = nil
            self.pictureKey = pictureKey
            self.entryPoint = entryPoint
            self.duration = duration
        }

        /// Picture from a provider — a linked video before export — windowed
        /// by the reel exactly as a track file is.
        public init(provider: any DCPPlanarPictureProvider,
                    entryPoint: Int = 0, duration: Int? = nil) {
            self.reader = nil
            self.provider = provider
            self.pictureKey = nil
            self.entryPoint = entryPoint
            self.duration = duration
        }
    }

    /// Everything that decides what a decoded X'Y'Z' frame LOOKS like, in one
    /// value.
    ///
    /// The three travel together on purpose. They are read as a set by both
    /// converters, and a caller that changed the space but forgot the range
    /// would get a picture that is correct in hue and wrong in contrast — the
    /// kind of fault that is easy to mistake for a bad master. Bundling them
    /// also gives the "did this actually change?" check one thing to compare,
    /// which is what stops a redundant settings write from flushing a warm
    /// cache mid-playback.
    public struct ColorTreatment: Equatable, Sendable {
        /// Display space the DCDM X'Y'Z' is decoded into.
        public var target: ColorSpace
        /// White-point adaptation between DCI white and the target's white.
        public var adaptation: ChromaticAdaptation
        /// Whether the encoded result uses the full 0–255 code range or the
        /// legal/video 16–235 window.
        public var range: ColorRange
        /// Tag the converted buffer with `target` so ColorSync applies the
        /// display's own profile on the way to the screen.
        ///
        /// Off hands the display the code values untouched, which is what an
        /// operator wants when the monitor is already calibrated for the space
        /// being produced and a second transform would double-correct it.
        public var isColorManaged: Bool

        public init(target: ColorSpace = .rec709,
                    adaptation: ChromaticAdaptation = .bradford,
                    range: ColorRange = .full,
                    isColorManaged: Bool = true) {
            self.target = target
            self.adaptation = adaptation
            self.range = range
            self.isColorManaged = isColorManaged
        }
    }

    public let frameCount: Int
    /// Reduced-resolution decode level actually used (0 = full res).
    public let reduceLevel: Int

    private var segments: [Segment] = []
    private var map: ReelSegmentMap = ReelSegmentMap(counts: [])
    /// Where the files are read: off this actor, so that a slow read never
    /// keeps a decoded frame from being handed out. See `CodestreamReader`.
    private let reader: CodestreamReader
    private let decoder: GrokDecoder
    private var converter: XYZColorConverter
    /// Display space frames are converted into, and the GPU form of that same
    /// transform so the Metal path cannot drift from the CPU one.
    private(set) var treatment: ColorTreatment
    private var kernelParameters: ColorKernelParameters?
    /// Bumped whenever `treatment` changes, so a decode that started under the
    /// previous one can be recognised as stale when it lands.
    private var colorGeneration = 0
    private let capacity: Int

    /// The display space frames are converted into, kept for callers that only
    /// want the space.
    public var colorTarget: ColorSpace { treatment.target }

    private var cache: [Int: DisplayFrame] = [:]
    private var lru: [Int] = []
    /// In-flight decodes keyed by frame index; the UUID guards `store` against
    /// a stale completion clearing a newer replacement task after a seek.
    private var inFlight: [Int: (id: UUID, task: Task<DisplayFrame, Error>)] = [:]
    private let gate: DecodeGate

    /// Single-reel convenience (preserved for backward compatibility).
    public init(pictureURL: URL,
                pictureKey: Data? = nil,
                decoder: GrokDecoder = GrokDecoder(),
                reduceLevel: Int? = nil,
                cacheCapacity: Int = 64,
                maxConcurrentDecodes: Int = DCPFrameSource.defaultConcurrency,
                treatment: ColorTreatment = ColorTreatment(),
                editRate: Double = 24) throws {
        let reader = try MXFPictureReader(url: pictureURL, pictureKey: pictureKey)
        try self.init(segments: [PictureSegment(reader: reader, pictureKey: pictureKey)],
                      decoder: decoder,
                      reduceLevel: reduceLevel, cacheCapacity: cacheCapacity,
                      maxConcurrentDecodes: maxConcurrentDecodes,
                      treatment: treatment, editRate: editRate)
    }

    /// Multi-reel init: one (reader, key) pair per reel that has a picture
    /// asset. Reels without a picture are skipped (a composition may carry a
    /// sound-only reel). The reduce level is picked from the first segment's
    /// first frame so all reels decode at the same preview resolution.
    public init(segments: [(reader: MXFPictureReader, pictureKey: Data?)],
                decoder: GrokDecoder = GrokDecoder(),
                reduceLevel: Int? = nil,
                cacheCapacity: Int = 64,
                maxConcurrentDecodes: Int = DCPFrameSource.defaultConcurrency,
                treatment: ColorTreatment = ColorTreatment(),
                editRate: Double = 24) throws {
        try self.init(segments: segments.map {
                          PictureSegment(reader: $0.reader, pictureKey: $0.pictureKey)
                      },
                      decoder: decoder,
                      reduceLevel: reduceLevel, cacheCapacity: cacheCapacity,
                      maxConcurrentDecodes: maxConcurrentDecodes,
                      treatment: treatment, editRate: editRate)
    }

    /// Multi-reel init honouring each reel's window into its picture file.
    public init(segments: [PictureSegment],
                decoder: GrokDecoder = GrokDecoder(),
                reduceLevel: Int? = nil,
                cacheCapacity: Int = 64,
                maxConcurrentDecodes: Int = DCPFrameSource.defaultConcurrency,
                treatment: ColorTreatment = ColorTreatment(),
                editRate: Double = 24) throws {
        guard !segments.isEmpty else {
            throw MXFPictureReader.ReaderError.noPictureFrames
        }
        let concurrency = max(1, maxConcurrentDecodes)
        self.decoder = decoder
        self.capacity = max(4, cacheCapacity)
        self.gate = DecodeGate(limit: concurrency)
        self.treatment = treatment
        self.converter = Self.makeConverter(treatment)
        self.kernelParameters = Self.makeKernelParameters(treatment)

        var built: [Segment] = []
        var globalOffset = 0
        for segment in segments {
            let fileFrames: Int
            if let reader = segment.reader {
                fileFrames = try reader.frameCount()
            } else if let provider = segment.provider {
                fileFrames = provider.frameCount
            } else {
                continue
            }
            // Clamped rather than trusted: the CPL is a description of the file
            // and the two can disagree (a re-wrapped asset, a hand-edited
            // reel). Playing past the end of the essence throws per frame,
            // which reads as "this reel is broken" for a window that is merely
            // a few frames long.
            let entry = min(max(0, segment.entryPoint), max(0, fileFrames - 1))
            let available = fileFrames - entry
            let count = min(segment.duration ?? available, available)
            guard count > 0 else { continue }
            built.append(Segment(reader: segment.reader,
                                 provider: segment.provider,
                                 entryPoint: entry,
                                 localFrameCount: count,
                                 globalOffset: globalOffset))
            globalOffset += count
        }
        guard !built.isEmpty else {
            throw MXFPictureReader.ReaderError.noPictureFrames
        }
        self.segments = built
        self.map = ReelSegmentMap(counts: built.map(\.localFrameCount))
        self.frameCount = map.total
        self.reader = CodestreamReader(segments: built, map: map)

        // Pick a preview reduce level from the first segment's first frame
        // unless the caller pinned one (e.g. full res for a still export).
        // Whether full resolution is affordable depends on how many decode
        // workers this source actually got, so the pool size is part of the
        // decision rather than something the geometry has to guess at.
        if let reduceLevel {
            self.reduceLevel = max(0, reduceLevel)
        } else if !built.contains(where: { $0.reader != nil }) {
            // Provided picture arrives at its own size: there is no wavelet
            // to decode at a lower level.
            self.reduceLevel = 0
        } else if let first = built.first(where: { $0.reader != nil }),
                  let cs = try? first.reader?.codestream(at: first.entryPoint),
                  let info = try? J2KCodestreamInfo(codestream: cs) {
            self.reduceLevel = info.previewReduceLevel(
                sustainsFullResolution: Self.sustainsFullResolution(concurrency: concurrency,
                                                                    editRate: editRate))
        } else {
            self.reduceLevel = 1
        }
    }

    /// Frames per second one decode worker sustains on a full-res 2K stream.
    ///
    /// MEASURED end-to-end (read → `grk_decompress` → colour convert → cache)
    /// on a 14-core Apple Silicon Mac against a 2K SMPTE package:
    ///
    ///     6 workers → 33 fps    8 → 40 fps    10 → 51 fps    12 → 55 fps
    ///
    /// which is ~5 fps per worker, falling off slightly as the machine runs
    /// out of cores. The figure this replaced — "~104 ms per frame, so 24 fps
    /// needs 2.5 in flight" — implied 9.6 fps per worker, nearly twice what
    /// the pipeline actually delivers; sizing the pool from it is what left
    /// playback at 33 fps against a 24 fps target, close enough to the line
    /// that any competing work dropped it below real time.
    public static let framesPerSecondPerWorker = 5.0

    /// Cores deliberately left unused. SwiftUI's own 60 Hz work — playhead,
    /// subtitle overlay, waveform — has to run somewhere, and a decode pool
    /// sized to every core starves the main thread: the picture gets faster
    /// and the app gets worse.
    private static let coresReservedForUI = 4

    public static var defaultConcurrency: Int {
        // Each decode is one single-threaded `grk_decompress` process, so
        // throughput is very nearly the worker count times the rate above and
        // the only question is how many the machine can spare. Take everything
        // outside the UI reserve, with a floor for small machines (below three
        // the picture cannot keep up at any resolution) and a ceiling past
        // which the per-worker rate has stopped improving.
        let cores = ProcessInfo.processInfo.activeProcessorCount
        return max(3, min(12, cores - coresReservedForUI))
    }

    /// Whether `concurrency` workers can hold `editRate` at full resolution
    /// with enough in hand for a shuttle or a seek.
    ///
    /// The margin is what makes this worth asking. Decoding at exactly real
    /// time means every frame arrives just as it is needed and any hiccup is a
    /// dropped frame, so a stream that cannot clear the rate by half again is
    /// better previewed one wavelet level down — which costs half the linear
    /// resolution and buys 2.2× the throughput (74 fps against 33 on the
    /// machine above).
    static func sustainsFullResolution(concurrency: Int, editRate: Double) -> Bool {
        let sustained = Double(concurrency) * framesPerSecondPerWorker
        return sustained >= max(editRate, 1) * 1.5
    }

    /// Whether every frame can be produced: Grok is needed only when a
    /// segment is a JPEG 2000 track file.
    public var isAvailable: Bool {
        decoder.isAvailable || !segments.contains { $0.reader != nil }
    }

    public func frame(at index: Int) async throws -> DisplayFrame {
        if let hit = cache[index] {
            touch(index)
            return hit
        }
        return try await decodeTask(for: index).value
    }

    /// - Parameter descending: arm from the top of the window down. Decodes
    ///   reach the gate in roughly the order they are armed, so a playhead
    ///   travelling backwards wants the highest frames — the ones it reaches
    ///   first — at the front of the queue, as a forward one wants the lowest.
    public func prefetch(around index: Int, ahead: Int = 24, behind: Int = 2,
                         descending: Bool = false) {
        let lo = max(0, index - max(0, behind))
        let hi = min(frameCount - 1, index + max(0, ahead))
        guard lo <= hi else { return }
        if descending {
            for i in stride(from: hi, through: lo, by: -1)
            where cache[i] == nil && inFlight[i] == nil {
                _ = decodeTask(for: i)
            }
            return
        }
        for i in lo...hi where cache[i] == nil && inFlight[i] == nil {
            _ = decodeTask(for: i)
        }
    }

    /// A position jump (scrub, cue seek, JKL shuttle): cancel in-flight
    /// decodes outside the window around the target so the visible frame
    /// isn't queued behind stale work from the old position. Cancelled tasks
    /// unwind through `store` and simply never land in the cache; the cache
    /// itself is kept (LRU-bounded) so seeking back remains instant.
    ///
    /// Cancel-only — prefer `reposition`, which also arms the new window in
    /// the same actor hop.
    public func seek(to index: Int, behind: Int = 6, ahead: Int = 6) {
        let lo = index - max(0, behind), hi = index + max(0, ahead)
        for (i, entry) in inFlight where i < lo || i > hi {
            entry.task.cancel()
            inFlight[i] = nil
        }
    }

    /// Moves the decode window to `index`: optionally drops stale work, then
    /// arms the new window — as ONE actor call. Two separate calls race (the
    /// display loop dispatches unordered `Task`s), and a cancel landing after
    /// an arm kills the frames it just queued; the cancelled range is also the
    /// exact complement of the armed one, so nothing useful is ever dropped.
    public func reposition(to index: Int, ahead: Int = 16, behind: Int = 2,
                           cancelStale: Bool = false, descending: Bool = false) {
        if cancelStale { seek(to: index, behind: behind, ahead: ahead) }
        dropPassed(index: index, behind: behind, descending: descending)
        prefetch(around: index, ahead: ahead, behind: behind, descending: descending)
    }

    /// Gives up the decodes the playhead has already left behind.
    ///
    /// A machine that decodes a little slower than the material used to fall
    /// further behind for ever: every frame still queued was decoded, in turn,
    /// after the playhead had passed it, so each one arrived late and nothing
    /// at all reached the screen — 0 fps with every decoder busy, the wait for
    /// a slot growing past ten seconds (2026-12-09). Dropping what has been
    /// passed turns that into what it should be: some frames skipped, the
    /// rest shown on time. A decode already running finishes; one still
    /// waiting for a slot never takes it.
    func dropPassed(index: Int, behind: Int, descending: Bool) {
        let lo = index - max(0, behind), hi = index + max(0, behind)
        for (i, entry) in inFlight where descending ? i > hi : i < lo {
            entry.task.cancel()
            inFlight[i] = nil
        }
    }

    /// Frames with a decode queued or running, lowest first. Test hook.
    var inFlightFrames: [Int] { inFlight.keys.sorted() }

    // MARK: Colour

    private static func makeConverter(_ t: ColorTreatment) -> XYZColorConverter {
        XYZColorConverter(target: t.target, adaptation: t.adaptation,
                          range: t.range, isColorManaged: t.isColorManaged)
    }

    private static func makeKernelParameters(_ t: ColorTreatment) -> ColorKernelParameters? {
        ColorTransform(from: .dcdmXYZ, to: t.target, adaptation: t.adaptation)
            .kernelParameters(targetRange: t.range)
    }

    /// Change how frames are converted, on a source that is already playing.
    ///
    /// Both converters are rebuilt and the cache is dropped, because a cached
    /// frame is a frame that has ALREADY been through the old transform —
    /// keeping it would leave the operator looking at a mix of two colour
    /// treatments and conclude the setting does nothing. The decision was
    /// previously baked in at init and documented as "takes effect on the next
    /// composition opened", which is the same thing as far as anyone changing
    /// the preference and watching the picture is concerned.
    ///
    /// A no-op change returns early: this is called from a settings observer,
    /// which fires for every property on the object, and flushing a warm cache
    /// because the audio gain moved would stutter the picture for no reason.
    public func setColorTreatment(_ new: ColorTreatment) {
        guard new != treatment else { return }
        treatment = new
        colorGeneration &+= 1
        converter = Self.makeConverter(new)
        kernelParameters = Self.makeKernelParameters(new)
        // In-flight decodes were armed with the old transform; let them land
        // and be discarded rather than cancelling — `store` drops frames for a
        // generation that is no longer current.
        cache.removeAll()
        lru.removeAll()
        refined = nil
    }

    /// Full reset — cancels everything and drops the cache (~2 MB per frame,
    /// 64 frames). Teardown only: swapping the source, closing the DCP. A
    /// position jump wants `reposition`, which keeps the cache warm.
    public func flush() {
        for (_, entry) in inFlight { entry.task.cancel() }
        inFlight.removeAll()
        cache.removeAll()
        lru.removeAll()
        refined = nil
    }

    // MARK: The parked frame at the viewer's resolution

    /// The last frame refined, kept so that showing it again (a new layer, a
    /// window moved back) does not decode it again.
    private var refined: (index: Int, level: Int, generation: Int,
                          info: J2KCodestreamInfo, frame: DisplayFrame)?

    /// Frame `index` decoded finely enough for a viewer `viewport` device
    /// pixels in size, or nil when the frame playback decodes is already that
    /// fine (or finer), or the frame is not a track file's.
    ///
    /// For the frame a PARKED playhead shows, and only that (GitHub issue
    /// cobaltfilms/AlphaSub#42). `reduceLevel` is chosen for real-time
    /// playback — one wavelet level down when the decoders cannot hold the
    /// rate at full resolution, and always for 4K — and a still frame decoded
    /// that way is half the resolution of a Retina viewer. Nothing about
    /// playback changes: this decodes one more frame, through the same reader
    /// queue, decode gate and colour conversion, and keeps it out of the
    /// playback cache.
    public func refinedFrame(at index: Int, toCover viewport: CGSize) async throws -> DisplayFrame? {
        guard reduceLevel > 0, let location = map.locate(index),
              segments[location.segment].reader != nil else { return nil }
        let generation = colorGeneration
        if let refined, refined.index == index, refined.generation == generation,
           refined.info.reduceLevel(toCover: viewport) == refined.level {
            return refined.frame
        }
        let codestream = try await reader.request(index).value()
        try Task.checkCancellation()
        let info = try J2KCodestreamInfo(codestream: codestream)
        guard let level = info.reduceLevel(toCover: viewport), level < reduceLevel else { return nil }

        let decoder = self.decoder
        let conversion = self.conversion
        let gate = self.gate
        let delay = refineDelayForTesting
        // Cancelling the caller cancels the decode: a refinement waiting for a
        // decode slot gives it up, so Play right after parking is not kept
        // waiting by it. A decode already running finishes, as in playback.
        let work = Task.detached(priority: .userInitiated) { () -> DisplayFrame in
            if delay > 0 { try await Task.sleep(nanoseconds: delay) }
            try Task.checkCancellation()
            guard await gate.acquire() else { throw CancellationError() }
            defer { Task { await gate.release() } }
            try Task.checkCancellation()
            return try conversion.displayFrame(from: try decoder.decodeToPlanar(codestream, reduce: level))
        }
        let frame = try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
        // Converted under a treatment since replaced: not this picture.
        guard generation == colorGeneration else { return nil }
        refined = (index, level, generation, info, frame)
        return frame
    }

    /// Hold every refinement this long before it takes a decode slot, so a
    /// test can catch one in flight.
    private var refineDelayForTesting: UInt64 = 0
    func setRefineDelayForTesting(nanoseconds: UInt64) { refineDelayForTesting = nanoseconds }

    /// Everything that turns decoded X'Y'Z' into the frame shown, captured at
    /// one moment: playback and the parked-frame refinement both go through
    /// it, so the two cannot disagree on the colour treatment.
    private struct Conversion: Sendable {
        let converter: XYZColorConverter
        let parameters: ColorKernelParameters?
        let target: ColorSpace
        let managed: Bool

        func displayFrame(from decoded: GrokDecoder.DecodedFrame) throws -> DisplayFrame {
            // Favour the GPU for the colour conversion; fall back to CPU.
            let pb: CVPixelBuffer
            if let gpu = MetalXYZConverter.shared, let parameters,
               let g = gpu.pixelBuffer(from: decoded, parameters: parameters,
                                       target: target, isColorManaged: managed) {
                pb = g
            } else {
                pb = try converter.pixelBuffer(from: decoded)
            }
            return DisplayFrame(pixelBuffer: pb,
                                width: decoded.info.width, height: decoded.info.height)
        }
    }

    private var conversion: Conversion {
        Conversion(converter: converter, parameters: kernelParameters,
                   target: treatment.target, managed: treatment.isColorManaged)
    }

    // MARK: Internals

    private func decodeTask(for index: Int) -> Task<DisplayFrame, Error> {
        if let existing = inFlight[index], !existing.task.isCancelled {
            return existing.task
        }
        let decoder = self.decoder            // Sendable struct
        let conversion = self.conversion      // Sendable struct
        let gate = self.gate                  // actor
        let reduce = self.reduceLevel
        // A track file's read is queued here, in the order frames are armed,
        // and done away from this actor: while the server takes its time over
        // this frame, the frames already decoded are still handed out.
        let work = self.work(at: index)
        let id = UUID()
        let task = Task<DisplayFrame, Error>.detached(priority: .userInitiated) {
          do {
            let started = DispatchTime.now().uptimeNanoseconds
            guard let work else { throw MXFPictureReader.ReaderError.frameOutOfRange(index) }
            // A track file's codestream is awaited before a decode slot is
            // taken: no slot is held while a file server takes its time.
            var codestream: Data?
            if case .codestream(let read) = work { codestream = try await read.value() }
            let readMs = DCPPlaybackTrace.ms(since: started)
            try Task.checkCancellation()
            let gateStart = DispatchTime.now().uptimeNanoseconds
            // A task cancelled while waiting on the gate resumes WITHOUT a
            // slot — bail before the matching release unbalances the count.
            // Conversely, once a slot is held the release must be installed
            // before anything that can throw: a cancellation landing between
            // the grant and the `defer` would leak the slot permanently, and
            // the gate only has 2–4 of them (picture freezes for good).
            guard await gate.acquire() else { throw CancellationError() }
            defer { Task { await gate.release() } }
            try Task.checkCancellation()
            let gateMs = DCPPlaybackTrace.ms(since: gateStart)
            let grokStart = DispatchTime.now().uptimeNanoseconds
            let decoded: GrokDecoder.DecodedFrame
            if let codestream {
                decoded = try decoder.decodeToPlanar(codestream, reduce: reduce)
            } else if case .provided(let provider, let local) = work {
                // The same planes a decode yields, so the same conversion,
                // cache and display follow.
                let frame = try await provider.planarFrame(at: local)
                decoded = GrokDecoder.DecodedFrame(
                    info: J2KCodestreamInfo(width: frame.width, height: frame.height,
                                            componentCount: 3, precision: frame.precision, rsiz: 0),
                    planarData: frame.planarData)
            } else {
                throw MXFPictureReader.ReaderError.frameOutOfRange(index)
            }
            let grokMs = DCPPlaybackTrace.ms(since: grokStart)
            let convertStart = DispatchTime.now().uptimeNanoseconds
            let frame = try conversion.displayFrame(from: decoded)
            DCPPlaybackTrace.shared.decoded(read: readMs, gate: gateMs, grok: grokMs,
                                            convert: DCPPlaybackTrace.ms(since: convertStart),
                                            total: DCPPlaybackTrace.ms(since: started))
            return frame
          } catch {
            DCPPlaybackTrace.shared.decodeFailed(error)
            throw error
          }
        }
        inFlight[index] = (id, task)
        let generation = colorGeneration
        Task { [weak self] in
            let result = await task.result
            await self?.store(index: index, id: id, generation: generation, result: result)
        }
        return task
    }

    /// What a frame needs: a track file's codestream, read in its turn on the
    /// reader's queue, or a provider to ask.
    private enum Work: Sendable {
        case codestream(CodestreamReader.Request)
        case provided(any DCPPlanarPictureProvider, Int)
    }

    /// Maps a global frame index to its segment. For a track file the read
    /// takes its place in the reader's queue now (see `CodestreamReader`);
    /// for picture that has no track file, names the provider and its frame.
    /// Nil past the end.
    private func work(at globalIndex: Int) -> Work? {
        guard let loc = map.locate(globalIndex) else { return nil }
        let segment = segments[loc.segment]
        if segment.reader != nil {
            return .codestream(reader.request(globalIndex))
        }
        guard let provider = segment.provider else { return nil }
        return .provided(provider, segment.entryPoint + loc.local)
    }

    /// Make every read of the picture files slow, as a busy file server does.
    /// For tests.
    func setReadDelayForTesting(_ delay: (@Sendable (Int) -> TimeInterval)?) {
        reader.setDelayForTesting(delay)
    }

    /// Locates the segment owning a global frame index. Linear scan is fine —
    /// DCPs have at most a handful of reels.
    private func segment(for globalIndex: Int) -> Segment? {
        guard let loc = map.locate(globalIndex) else { return nil }
        return segments[loc.segment]
    }

    private func store(index: Int, id: UUID, generation: Int,
                       result: Result<DisplayFrame, Error>) {
        // Only the task still tracked for this index may clear its slot — a
        // cancelled task's late completion must not drop a replacement.
        if inFlight[index]?.id == id { inFlight[index] = nil }
        guard case .success(let frame) = result else { return }
        // Converted under a colour treatment the operator has since changed:
        // showing it would put a frame of the old look in the middle of the
        // new one, which reads as the setting working intermittently.
        guard generation == colorGeneration else { return }
        cache[index] = frame
        touch(index)
        evictIfNeeded()
    }

    private func touch(_ index: Int) {
        if let pos = lru.firstIndex(of: index) { lru.remove(at: pos) }
        lru.append(index)
    }

    private func evictIfNeeded() {
        while cache.count > capacity, let oldest = lru.first {
            lru.removeFirst()
            cache[oldest] = nil
        }
    }
}

/// Simple async counting semaphore to cap concurrent decodes.
/// Cancellation-aware: a task cancelled while waiting resumes immediately
/// WITHOUT taking a slot (the waiter resumes with `granted == false`), so
/// seek-cancellation frees the gate for the newly visible frame at once
/// instead of leaking a suspended waiter until the next release.
actor DecodeGate {
    private let limit: Int
    private var active = 0
    private var waiters: [(id: UUID, c: CheckedContinuation<Bool, Never>)] = []
    /// IDs cancelled before their continuation was registered (cancel/await
    /// race) — checked when the waiter is appended.
    private var cancelledIDs: Set<UUID> = []

    init(limit: Int) { self.limit = limit }

    /// Slots currently held. Test hook — a healthy gate returns to 0 once
    /// every decode has finished or been cancelled.
    var activeSlots: Int { active }

    /// Returns true when the caller HOLDS a slot and MUST call `release()`,
    /// false when it was cancelled and holds nothing. The caller has to see
    /// this: installing the matching `release` is only correct on the true
    /// branch, and skipping it is only correct on the false branch.
    func acquire() async -> Bool {
        // An already-cancelled task must not take a slot: its next
        // checkCancellation would throw and the slot would never come back.
        if Task.isCancelled { return false }
        if active < limit, waiters.isEmpty { active += 1; return true }
        let id = UUID()
        let granted = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                if cancelledIDs.remove(id) != nil {
                    c.resume(returning: false)
                } else {
                    waiters.append((id, c))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
        if granted { active += 1 }
        // A cancel that landed after the grant left an id behind — drop it.
        if !cancelledIDs.isEmpty { cancelledIDs.remove(id) }
        return granted
    }

    func release() {
        active -= 1
        guard !waiters.isEmpty else { return }
        let w = waiters.removeFirst()
        w.c.resume(returning: true)
    }

    private func cancelWaiter(_ id: UUID) {
        if let i = waiters.firstIndex(where: { $0.id == id }) {
            let w = waiters.remove(at: i)
            w.c.resume(returning: false)
        } else {
            cancelledIDs.insert(id)
        }
    }
}
