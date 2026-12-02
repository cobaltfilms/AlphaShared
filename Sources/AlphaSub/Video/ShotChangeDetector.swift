import Foundation
import AVFoundation
import CoreVideo

/// Detects hard cuts (shot changes) in a video file.
///
/// Pure AVFoundation: an `AVAssetReader` decodes heavily downscaled BGRA
/// frames (160×90) and we measure the difference between consecutive frames
/// as the L1 distance of coarse luma histograms. A cut is a difference spike
/// that clears an adaptive threshold (mean + k·stddev over a sliding window,
/// plus an absolute floor) and is a local peak; a minimum spacing between
/// accepted cuts suppresses flashes and strobes.
///
/// The frame-decoding loop runs on a detached task, so the async entry point
/// is safe to call from the main actor. The pure decision logic
/// (`cutIndices(from:...)`) is exposed separately so it can be unit-tested
/// with synthetic distance arrays, without any video.
public enum ShotChangeDetector {

    // MARK: - Tuning

    public struct Tuning: Sendable {
        /// Number of luma histogram bins per frame (coarse on purpose —
        /// small lighting shifts shouldn't register as cuts).
        public var histogramBins: Int
        /// Decoded frame size. Small frames make the histogram cheap and
        /// insensitive to fine motion.
        public var frameWidth: Int
        public var frameHeight: Int
        /// Sliding-window radius (frames on each side of the candidate)
        /// used for the adaptive threshold statistics.
        public var windowRadius: Int
        /// A candidate must exceed `mean + k·stddev` of its window.
        public var k: Double
        /// Absolute minimum distance (0…1) a candidate must reach, so
        /// near-static footage doesn't fire on sensor noise.
        public var absoluteFloor: Double
        /// Minimum frames between two accepted cuts (~1/3 s at 24 fps);
        /// suppresses camera flashes, which spike twice in quick succession.
        public var minSpacing: Int

        public init(
            histogramBins: Int = 32,
            frameWidth: Int = 160,
            frameHeight: Int = 90,
            windowRadius: Int = 24,
            k: Double = 3.0,
            absoluteFloor: Double = 0.18,
            minSpacing: Int = 8
        ) {
            self.histogramBins = histogramBins
            self.frameWidth = frameWidth
            self.frameHeight = frameHeight
            self.windowRadius = windowRadius
            self.k = k
            self.absoluteFloor = absoluteFloor
            self.minSpacing = minSpacing
        }

        public static let `default` = Tuning()
    }

    public enum DetectionError: LocalizedError {
        case noVideoTrack
        case readerFailed(String)

        public var errorDescription: String? {
            switch self {
            case .noVideoTrack:
                return String(localized: "The media has no video track to analyze.")
            case .readerFailed(let detail):
                return String(localized: "Couldn't read the video for shot-change detection: \(detail)")
            }
        }
    }

    // MARK: - Public API

    /// Detect shot changes in the video at `url`.
    ///
    /// - Parameters:
    ///   - progress: called periodically with 0…1 (on the decoding thread).
    ///   - isCancelled: polled between frames; return `true` to abort
    ///     (throws `CancellationError`).
    /// - Returns: cut times in seconds — the presentation time of the FIRST
    ///   frame of each new shot, ascending.
    public static func detectShotChanges(
        in url: URL,
        tuning: Tuning = .default,
        progress: @escaping @Sendable (Double) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> [Double] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw DetectionError.noVideoTrack
        }
        let durationSeconds = try await asset.load(.duration).seconds
        return try await Task.detached(priority: .userInitiated) {
            try Self.run(
                asset: asset, track: track, durationSeconds: durationSeconds,
                tuning: tuning, progress: progress, isCancelled: isCancelled
            )
        }.value
    }

    // MARK: - Decoding loop (off-main, synchronous)

    private static func run(
        asset: AVAsset,
        track: AVAssetTrack,
        durationSeconds: Double,
        tuning: Tuning,
        progress: @escaping @Sendable (Double) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> [Double] {
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw DetectionError.readerFailed(error.localizedDescription)
        }
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: tuning.frameWidth,
            kCVPixelBufferHeightKey as String: tuning.frameHeight,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw DetectionError.readerFailed("track output rejected")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw DetectionError.readerFailed(reader.error?.localizedDescription ?? "startReading failed")
        }

        var previousHistogram: [Double]?
        var distances: [Double] = []
        var frameTimes: [Double] = []
        var frameCount = 0

        while let sample = output.copyNextSampleBuffer() {
            if isCancelled() {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let histogram = lumaHistogram(of: pixelBuffer, bins: tuning.histogramBins)
            guard !histogram.isEmpty else { continue }
            if let prev = previousHistogram {
                distances.append(histogramDistance(prev, histogram))
            }
            frameTimes.append(pts)
            previousHistogram = histogram
            frameCount += 1
            if frameCount % 30 == 0, durationSeconds > 0 {
                progress(min(1, max(0, pts / durationSeconds)))
            }
        }
        if reader.status == .failed {
            throw DetectionError.readerFailed(reader.error?.localizedDescription ?? "unknown")
        }
        if isCancelled() { throw CancellationError() }
        progress(1)

        let indices = cutIndices(
            from: distances,
            minSpacing: tuning.minSpacing,
            windowRadius: tuning.windowRadius,
            k: tuning.k,
            absoluteFloor: tuning.absoluteFloor
        )
        // distances[i] compares frame i with frame i+1, so the cut lands on
        // the first frame of the new shot: frameTimes[i + 1].
        return indices.compactMap { i in
            i + 1 < frameTimes.count ? frameTimes[i + 1] : nil
        }
    }

    // MARK: - Pure decision logic (unit-testable)

    /// Pick cut positions from a series of consecutive-frame distances.
    ///
    /// `distances[i]` is the difference between frame `i` and frame `i + 1`.
    /// A cut at returned index `i` means "frame `i + 1` starts a new shot".
    ///
    /// Rules, in order:
    /// 1. The candidate must reach `absoluteFloor`.
    /// 2. It must be a local peak (`d >= left neighbour`, `d > right
    ///    neighbour`), so a two-frame dissolve ramp fires once, on the peak.
    /// 3. It must exceed the adaptive threshold `mean + k·stddev` computed
    ///    over the surrounding `±windowRadius` frames (candidate excluded),
    ///    so busy, high-motion content doesn't fire on normal motion.
    /// 4. Accepted cuts must be at least `minSpacing` frames apart (greedy,
    ///    left to right) — this suppresses flash/strobe double-spikes.
    public static func cutIndices(
        from distances: [Double],
        minSpacing: Int = 8,
        windowRadius: Int = 24,
        k: Double = 3.0,
        absoluteFloor: Double = 0.18
    ) -> [Int] {
        guard !distances.isEmpty else { return [] }
        var cuts: [Int] = []
        for i in distances.indices {
            let d = distances[i]
            // 1. Absolute floor.
            guard d >= absoluteFloor else { continue }
            // 2. Local peak.
            if i > 0, distances[i - 1] > d { continue }
            if i + 1 < distances.count, distances[i + 1] >= d { continue }
            // 3. Adaptive threshold over the sliding window (excluding i).
            let lo = max(0, i - windowRadius)
            let hi = min(distances.count, i + windowRadius + 1)
            var sum = 0.0, sumSq = 0.0
            var n = 0
            for j in lo..<hi where j != i {
                sum += distances[j]
                sumSq += distances[j] * distances[j]
                n += 1
            }
            if n > 0 {
                let mean = sum / Double(n)
                let variance = max(0, sumSq / Double(n) - mean * mean)
                let threshold = mean + k * variance.squareRoot()
                guard d > threshold else { continue }
            }
            // 4. Minimum spacing.
            if let last = cuts.last, i - last < minSpacing { continue }
            cuts.append(i)
        }
        return cuts
    }

    // MARK: - Frame math

    /// Normalized luma histogram (`bins` buckets, sums to 1) of a BGRA buffer.
    static func lumaHistogram(of buffer: CVPixelBuffer, bins: Int) -> [Double] {
        guard bins > 0 else { return [] }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0 else { return [] }

        var counts = [Int](repeating: 0, count: bins)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            let row = ptr + y * bytesPerRow
            for x in 0..<width {
                let b = Int(row[x * 4])
                let g = Int(row[x * 4 + 1])
                let r = Int(row[x * 4 + 2])
                // BT.601 integer luma.
                let luma = (299 * r + 587 * g + 114 * b) / 1000
                counts[min(bins - 1, luma * bins / 256)] += 1
            }
        }
        let total = Double(width * height)
        return counts.map { Double($0) / total }
    }

    /// Half the L1 distance between two normalized histograms — 0 for
    /// identical frames, 1 for completely disjoint luma distributions.
    static func histogramDistance(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count else { return 0 }
        var sum = 0.0
        for i in a.indices { sum += abs(a[i] - b[i]) }
        return sum / 2
    }
}

/// Thread-safe cancel flag handed to `ShotChangeDetector.detectShotChanges`'s
/// `isCancelled` closure. The view model keeps a reference and flips it when
/// the user cancels; the decoding loop polls it between frames.
public final class ShotChangeCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}
