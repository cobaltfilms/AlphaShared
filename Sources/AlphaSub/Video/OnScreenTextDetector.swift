import Foundation
import AVFoundation
import CoreGraphics
import CoreVideo
import Vision
import AlphaSubCore

/// One piece of on-screen text (a sign, chyron, text message, …) that
/// persisted across video frames — the raw material for a forced-narrative
/// cue proposal.
public struct OnScreenTextEvent: Equatable, Sendable {
    /// The recognized text (whitespace-collapsed, case preserved; taken from
    /// the highest-confidence OCR reading across the event's samples).
    public var text: String
    /// First moment the text is considered visible, in media seconds
    /// (first OCR sample that saw it, padded by half a sample interval).
    public var startSeconds: Double
    /// Last moment the text is considered visible, in media seconds
    /// (last OCR sample that saw it, padded by half a sample interval).
    public var endSeconds: Double
    /// Union of the text's bounding boxes, normalized to the frame with the
    /// origin at the TOP-left (y = 0 is the top edge, y = 1 the bottom) —
    /// note this is flipped from Vision's bottom-left convention, so
    /// "`midY < 1/3` means the top third of the picture" reads naturally.
    public var boundingBox: CGRect
    /// Mean OCR confidence (0…1) over the event's samples.
    public var confidence: Double

    public init(text: String, startSeconds: Double, endSeconds: Double,
                boundingBox: CGRect, confidence: Double) {
        self.text = text
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.boundingBox = boundingBox
        self.confidence = confidence
    }
}

/// Finds on-screen text events (signs, texts, chyrons) in a video file so
/// they can be proposed as forced-narrative cues.
///
/// An `AVAssetReader` decodes downscaled BGRA frames and a sparse subset
/// (~2 fps) is OCR'd on-device with Vision's `VNRecognizeTextRequest`
/// (`.accurate`, no network). Text persistence across consecutive samples is
/// what turns raw recognitions into events: the same (jitter-tolerant) string
/// seen in at least two samples becomes one event whose in/out timing spans
/// the samples that saw it.
///
/// The frame-decoding loop runs on a detached task, so the async entry point
/// is safe to call from the main actor. The pure event-building logic
/// (`events(from:tuning:)`) is exposed separately so it can be unit-tested
/// with synthetic OCR samples, without any video. Mirrors
/// `ShotChangeDetector`'s architecture (and reuses its
/// `ShotChangeCancellationFlag` for cancellation).
public enum OnScreenTextDetector {

    /// One OCR recognition in one sampled frame — a plain struct so the pure
    /// event-building logic is testable without Vision.
    public struct RecognizedText: Equatable, Sendable {
        /// The recognized string, as produced by the OCR engine.
        public var string: String
        /// OCR confidence, 0…1.
        public var confidence: Double
        /// Normalized bounding box, origin at the TOP-left (see
        /// `OnScreenTextEvent.boundingBox`).
        public var boundingBox: CGRect

        public init(string: String, confidence: Double, boundingBox: CGRect) {
            self.string = string
            self.confidence = confidence
            self.boundingBox = boundingBox
        }
    }

    // MARK: - Tuning

    public struct Tuning: Sendable {
        /// Seconds between OCR'd frames (~2 fps by default — on-screen text
        /// worth a forced cue is visible far longer than half a second).
        public var sampleInterval: Double
        /// Minimum OCR confidence (0…1) for a recognition to count.
        public var minConfidence: Double
        /// Minimum characters (after whitespace collapsing) for a
        /// recognition to count — kills lone-letter noise.
        public var minCharacters: Int
        /// A text must be seen in at least this many samples to become an
        /// event (2 ⇒ visible for roughly a second at the default interval).
        public var minSampleCount: Int
        /// How many consecutive samples a text may be *missed* in without
        /// its run closing — tolerates OCR flicker on low-contrast frames.
        public var maxMissedSamples: Int
        /// Skip recognitions whose box center sits in the bottom
        /// `lowerRegionFraction` of the frame. Bottom text is usually
        /// burned-in subtitles or credits, not forced-narrative material.
        public var skipLowerRegion: Bool
        /// Fraction of the frame height treated as "lower region" (0.2 =
        /// the bottom fifth).
        public var lowerRegionFraction: Double
        /// Decoded frames are scaled so their longest side is at most this —
        /// enough resolution for OCR without decoding full 4K frames.
        public var maxFrameDimension: Int

        public init(
            sampleInterval: Double = 0.5,
            minConfidence: Double = 0.45,
            minCharacters: Int = 2,
            minSampleCount: Int = 2,
            maxMissedSamples: Int = 1,
            skipLowerRegion: Bool = true,
            lowerRegionFraction: Double = 0.2,
            maxFrameDimension: Int = 1024
        ) {
            self.sampleInterval = sampleInterval
            self.minConfidence = minConfidence
            self.minCharacters = minCharacters
            self.minSampleCount = minSampleCount
            self.maxMissedSamples = maxMissedSamples
            self.skipLowerRegion = skipLowerRegion
            self.lowerRegionFraction = lowerRegionFraction
            self.maxFrameDimension = maxFrameDimension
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
                return String(localized: "Couldn't read the video for on-screen text detection: \(detail)")
            }
        }
    }

    // MARK: - Public API

    /// Detect on-screen text events in the video at `url`.
    ///
    /// - Parameters:
    ///   - progress: called periodically with 0…1 (on the decoding thread).
    ///   - isCancelled: polled between frames; return `true` to abort
    ///     (throws `CancellationError`).
    /// - Returns: text events, ascending by `startSeconds`.
    public static func detectOnScreenText(
        in url: URL,
        tuning: Tuning = .default,
        progress: @escaping @Sendable (Double) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> [OnScreenTextEvent] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw DetectionError.noVideoTrack
        }
        let durationSeconds = try await asset.load(.duration).seconds
        let naturalSize = try await track.load(.naturalSize)
        return try await Task.detached(priority: .userInitiated) {
            try Self.run(
                asset: asset, track: track, naturalSize: naturalSize,
                durationSeconds: durationSeconds,
                tuning: tuning, progress: progress, isCancelled: isCancelled
            )
        }.value
    }

    // MARK: - Decoding loop (off-main, synchronous)

    private static func run(
        asset: AVAsset,
        track: AVAssetTrack,
        naturalSize: CGSize,
        durationSeconds: Double,
        tuning: Tuning,
        progress: @escaping @Sendable (Double) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> [OnScreenTextEvent] {
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw DetectionError.readerFailed(error.localizedDescription)
        }
        // Downscale during decode so OCR never sees full 4K frames. Aspect
        // ratio is preserved; even dimensions keep the decoder happy.
        let (frameWidth, frameHeight) = decodedFrameSize(
            for: naturalSize, maxDimension: tuning.maxFrameDimension)
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: frameWidth,
            kCVPixelBufferHeightKey as String: frameHeight,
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

        // Decode every frame (cheap, hardware-accelerated) but only OCR the
        // ones that cross the sampling interval — Vision's .accurate pass is
        // the expensive part.
        var samples: [(time: Double, texts: [RecognizedText])] = []
        var nextSampleTime = 0.0

        while let sample = output.copyNextSampleBuffer() {
            if isCancelled() {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard pts >= nextSampleTime else { continue }
            nextSampleTime = pts + tuning.sampleInterval
            samples.append((time: pts, texts: recognizeText(in: pixelBuffer)))
            if durationSeconds > 0 {
                progress(min(1, max(0, pts / durationSeconds)))
            }
        }
        if reader.status == .failed {
            throw DetectionError.readerFailed(reader.error?.localizedDescription ?? "unknown")
        }
        if isCancelled() { throw CancellationError() }
        progress(1)

        return events(from: samples, tuning: tuning)
    }

    /// Even-sized decode dimensions with the longest side capped at
    /// `maxDimension`, preserving aspect ratio. Falls back to 1024×576 when
    /// the track reports no size.
    static func decodedFrameSize(for naturalSize: CGSize, maxDimension: Int) -> (width: Int, height: Int) {
        let w = abs(naturalSize.width)
        let h = abs(naturalSize.height)
        guard w > 0, h > 0 else { return (1024, 576) }
        let scale = min(1, Double(maxDimension) / Double(max(w, h)))
        let even = { (v: Double) in max(2, Int(v.rounded()) & ~1) }
        return (even(w * scale), even(h * scale))
    }

    /// Run Vision's on-device text recognizer on one frame. Bounding boxes
    /// are flipped to the top-left-origin convention used throughout.
    static func recognizeText(in pixelBuffer: CVPixelBuffer) -> [RecognizedText] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:])
        guard (try? handler.perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let b = observation.boundingBox   // Vision: origin bottom-left
            return RecognizedText(
                string: candidate.string,
                confidence: Double(candidate.confidence),
                boundingBox: CGRect(x: b.minX, y: 1 - b.maxY,
                                    width: b.width, height: b.height))
        }
    }

    // MARK: - Pure event building (unit-testable)

    /// Turn per-sample OCR results into persistence events.
    ///
    /// Rules:
    /// 1. Recognitions shorter than `minCharacters`, below `minConfidence`,
    ///    or (when `skipLowerRegion`) centered in the bottom
    ///    `lowerRegionFraction` of the frame are ignored.
    /// 2. Consecutive samples showing the same text — compared normalized
    ///    (trimmed, whitespace-collapsed, case-insensitive) with Levenshtein
    ///    and prefix tolerance for OCR jitter — extend one *run*. A run
    ///    survives up to `maxMissedSamples` consecutive samples in which its
    ///    text wasn't recognized.
    /// 3. A run seen in at least `minSampleCount` samples becomes an event:
    ///    start = first sample time − half the sample interval (clamped to
    ///    0), end = last sample time + half the interval. The interval is
    ///    the median spacing of the given samples.
    /// 4. Overlapping events with matching text are merged.
    public static func events(
        from samples: [(time: Double, texts: [RecognizedText])],
        tuning: Tuning = .default
    ) -> [OnScreenTextEvent] {
        guard !samples.isEmpty else { return [] }

        // Half sample interval used to pad event edges: the text appeared
        // some time between the previous (unseen) sample and the first seen
        // one, so splitting the difference is the best estimate.
        let times = samples.map(\.time)
        var deltas: [Double] = []
        for i in 1..<times.count { deltas.append(times[i] - times[i - 1]) }
        let interval = deltas.isEmpty ? tuning.sampleInterval : deltas.sorted()[deltas.count / 2]
        let pad = max(0, interval / 2)

        struct Run {
            var key: String            // normalized comparison key
            var displayText: String    // best (highest-confidence) reading
            var displayConfidence: Double
            var startTime: Double
            var lastTime: Double
            var lastSampleIndex: Int
            var sampleCount: Int
            var box: CGRect
            var confidenceSum: Double
        }

        var active: [Run] = []
        var finished: [OnScreenTextEvent] = []

        func close(_ run: Run) {
            guard run.sampleCount >= tuning.minSampleCount else { return }
            finished.append(OnScreenTextEvent(
                text: run.displayText,
                startSeconds: max(0, run.startTime - pad),
                endSeconds: run.lastTime + pad,
                boundingBox: run.box,
                confidence: run.confidenceSum / Double(run.sampleCount)))
        }

        for (i, sample) in samples.enumerated() {
            // Close runs whose text has been missing for too many samples.
            var stillActive: [Run] = []
            for run in active {
                if i - run.lastSampleIndex > tuning.maxMissedSamples + 1 {
                    close(run)
                } else {
                    stillActive.append(run)
                }
            }
            active = stillActive

            for text in sample.texts {
                let cleaned = cleanedText(text.string)
                guard cleaned.count >= tuning.minCharacters,
                      text.confidence >= tuning.minConfidence else { continue }
                if tuning.skipLowerRegion,
                   text.boundingBox.midY > 1 - tuning.lowerRegionFraction { continue }
                let key = cleaned.uppercased()

                if let idx = active.firstIndex(where: { similarKeys($0.key, key) && $0.lastSampleIndex < i }) {
                    // The run continues in this sample.
                    active[idx].lastTime = sample.time
                    active[idx].lastSampleIndex = i
                    active[idx].sampleCount += 1
                    active[idx].confidenceSum += text.confidence
                    active[idx].box = active[idx].box.union(text.boundingBox)
                    if text.confidence > active[idx].displayConfidence {
                        active[idx].displayConfidence = text.confidence
                        active[idx].displayText = cleaned
                    }
                } else if let idx = active.firstIndex(where: { similarKeys($0.key, key) }) {
                    // A second recognition of the same text within this sample
                    // (Vision sometimes splits/duplicates) — fold it in
                    // without inflating the sample count.
                    active[idx].box = active[idx].box.union(text.boundingBox)
                    if text.confidence > active[idx].displayConfidence {
                        active[idx].displayConfidence = text.confidence
                        active[idx].displayText = cleaned
                    }
                } else {
                    active.append(Run(
                        key: key, displayText: cleaned,
                        displayConfidence: text.confidence,
                        startTime: sample.time, lastTime: sample.time,
                        lastSampleIndex: i, sampleCount: 1,
                        box: text.boundingBox, confidenceSum: text.confidence))
                }
            }
        }
        for run in active { close(run) }

        return mergeOverlappingDuplicates(finished)
    }

    /// Merge events whose text matches and whose time ranges overlap (a text
    /// that flickered out longer than the gap tolerance and came back, or
    /// duplicated recognitions). Kept separate from `events(from:)` for
    /// direct unit testing.
    static func mergeOverlappingDuplicates(_ events: [OnScreenTextEvent]) -> [OnScreenTextEvent] {
        let sorted = events.sorted { $0.startSeconds < $1.startSeconds }
        var merged: [OnScreenTextEvent] = []
        for event in sorted {
            // Look back through accepted events for a matching, overlapping one
            // (a different text may sit between duplicates, so check them all).
            if let idx = merged.lastIndex(where: {
                event.startSeconds <= $0.endSeconds
                    && similarKeys(cleanedText($0.text).uppercased(),
                                   cleanedText(event.text).uppercased())
            }) {
                merged[idx].endSeconds = max(merged[idx].endSeconds, event.endSeconds)
                merged[idx].boundingBox = merged[idx].boundingBox.union(event.boundingBox)
                merged[idx].confidence = max(merged[idx].confidence, event.confidence)
                if event.text.count > merged[idx].text.count { merged[idx].text = event.text }
            } else {
                merged.append(event)
            }
        }
        return merged
    }

    // MARK: - Text normalization + jitter-tolerant comparison

    /// Trim and collapse all whitespace runs (including newlines) to single
    /// spaces — the canonical form for display and, uppercased, for comparison.
    static func cleanedText(_ s: String) -> String {
        s.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Jitter-tolerant comparison of two normalized (uppercased) keys:
    /// exact match, prefix match (OCR often loses trailing characters as
    /// text fades), or Levenshtein distance within ~20% of the shorter key.
    static func similarKeys(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        if short.count >= 4, long.hasPrefix(short), short.count * 3 >= long.count * 2 {
            return true
        }
        let tolerance = max(1, min(a.count, b.count) / 5)
        guard abs(a.count - b.count) <= tolerance else { return false }
        return levenshtein(a, b, limit: tolerance) <= tolerance
    }

    /// Classic two-row Levenshtein distance with an early exit once every
    /// entry of a row exceeds `limit` (the exact value no longer matters).
    static func levenshtein(_ a: String, _ b: String, limit: Int = .max) -> Int {
        let aa = Array(a.unicodeScalars)
        let bb = Array(b.unicodeScalars)
        if aa.isEmpty { return bb.count }
        if bb.isEmpty { return aa.count }
        var prev = Array(0...bb.count)
        var cur = [Int](repeating: 0, count: bb.count + 1)
        for i in 1...aa.count {
            cur[0] = i
            var rowMin = cur[0]
            for j in 1...bb.count {
                let cost = aa[i - 1] == bb[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
                rowMin = min(rowMin, cur[j])
            }
            if rowMin > limit { return rowMin }
            swap(&prev, &cur)
        }
        return prev[bb.count]
    }
}

// MARK: - Forced-narrative cue building (pure, unit-testable)

/// Maps `OnScreenTextEvent`s to forced-narrative `Subtitle` proposals and
/// answers the review sheet's questions ("already covered by an existing
/// forced cue?", "would it overlap one?"). Pure functions, no view-model
/// state, so the mapping is unit-testable next to the detector.
public enum ForcedNarrativeCueBuilder {

    /// Text in the top third of the picture suggests a top-positioned cue
    /// (so the forced narrative sits near the sign/chyron it translates).
    public static func suggestsTopPosition(boundingBox box: CGRect) -> Bool {
        box.midY < 1.0 / 3.0
    }

    /// Build a forced cue from an event.
    ///
    /// - Parameters:
    ///   - text: override for the event's text (the review sheet lets the
    ///     user edit it); `nil` uses `event.text`.
    ///   - minDurationSeconds: the display-settings minimum — shorter events
    ///     are extended to it.
    ///   - timecodeOffset: the timeline's timecode origin in seconds (event
    ///     times are media-relative; cue timecodes are absolute).
    public static func makeCue(
        from event: OnScreenTextEvent,
        text: String? = nil,
        frameRate: FrameRate,
        minDurationSeconds: Double,
        timecodeOffset: Double = 0
    ) -> Subtitle {
        let content = text ?? event.text
        let startSec = max(0, event.startSeconds + timecodeOffset)
        var endSec = max(startSec, event.endSeconds + timecodeOffset)
        if endSec - startSec < minDurationSeconds {
            endSec = startSec + minDurationSeconds
        }
        let start = Timecode.fromSeconds(startSec, frameRate: frameRate)
        var end = Timecode.fromSeconds(endSec, frameRate: frameRate)
        if end.totalFrames <= start.totalFrames {
            end = Timecode(totalFrames: start.totalFrames + 1, frameRate: frameRate)
        }
        // One TextBlock per display line — the model invariant every
        // exporter relies on.
        let blocks = content.components(separatedBy: "\n").map { TextBlock(plainText: $0) }
        let top = suggestsTopPosition(boundingBox: event.boundingBox)
        return Subtitle(
            startTime: start,
            endTime: end,
            textBlocks: blocks,
            verticalPosition: top ? .safeArea(.top) : .safeArea(.bottom),
            useCustomPosition: top,
            isForced: true)
    }

    /// Existing forced cues whose time range overlaps the event's.
    static func overlappingForcedCues(
        _ event: OnScreenTextEvent, in subtitles: [Subtitle], timecodeOffset: Double
    ) -> [Subtitle] {
        let start = event.startSeconds + timecodeOffset
        let end = event.endSeconds + timecodeOffset
        return subtitles.filter {
            $0.isForced && $0.startTime.seconds < end && $0.endTime.seconds > start
        }
    }

    /// True when the event's time range overlaps any existing forced cue —
    /// inserting it into the same track would stack forced narratives.
    public static func overlapsAnyForcedCue(
        _ event: OnScreenTextEvent, in subtitles: [Subtitle], timecodeOffset: Double = 0
    ) -> Bool {
        !overlappingForcedCues(event, in: subtitles, timecodeOffset: timecodeOffset).isEmpty
    }

    /// True when an existing forced cue in the overlapping time range
    /// already carries (jitter-tolerantly) the same text — the event is
    /// "already covered", useful when re-running detection on a recut.
    public static func isCovered(
        _ event: OnScreenTextEvent, byForcedCuesIn subtitles: [Subtitle], timecodeOffset: Double = 0
    ) -> Bool {
        let eventKey = OnScreenTextDetector.cleanedText(event.text).uppercased()
        return overlappingForcedCues(event, in: subtitles, timecodeOffset: timecodeOffset)
            .contains { cue in
                OnScreenTextDetector.similarKeys(
                    OnScreenTextDetector.cleanedText(cue.plainText).uppercased(),
                    eventKey)
            }
    }
}
