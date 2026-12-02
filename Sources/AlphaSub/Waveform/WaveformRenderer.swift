import Foundation
import AVFoundation
import CoreMedia
import CoreGraphics
import AlphaSubCore

public final class WaveformRenderer: ObservableObject {
    @Published public private(set) var samples: [Float] = []
    @Published public private(set) var isLoaded = false
    @Published public private(set) var duration: Double = 0
    @Published public var speechRegions: [SpeechRegion] = []

    /// The analyzed spectrogram (if any) and its rendered, ready-to-blit image.
    @Published public private(set) var spectrogram: SpectrogramData?
    @Published public private(set) var spectrogramImage: CGImage?
    /// `spectrogramImage` plus its averaged-down levels for zoomed-out drawing.
    /// Set together with `spectrogramImage`; never published separately.
    public private(set) var spectrogramPyramid: SpectrogramImagePyramid?
    /// Opacity multiplier last used to build `spectrogramImage`.
    public private(set) var spectrogramIntensity: Float = 1.0

    private var downsampledCache: [Int: [Float]] = [:]

    /// While audio is being read: how far, 0…1. Nil when idle. The samples
    /// fill in as it goes — a PAD read off a share takes half an hour, and a
    /// waveform shown only at the end looked like no waveform at all.
    @Published public private(set) var loadProgress: Double?
    /// Bumped on every publication of `samples`, partial or final, so a view
    /// caching its drawing knows to redraw.
    public private(set) var revision = 0

    /// Which `loadAudio` call is current. A newer one stops the older one's
    /// reading: it used to run to the end of the old file, for nothing.
    private let generationLock = NSLock()
    private var generation = 0
    private func beginGeneration() -> Int {
        generationLock.lock(); defer { generationLock.unlock() }
        generation += 1
        return generation
    }
    private func isCurrent(_ g: Int) -> Bool {
        generationLock.lock(); defer { generationLock.unlock() }
        return generation == g
    }

    public init() {}

    /// Store an analyzed spectrogram and (re)build its blittable image.
    @MainActor
    public func setSpectrogram(_ data: SpectrogramData?, intensity: Float = 1.0) {
        self.spectrogram = data
        self.spectrogramIntensity = intensity
        if let data {
            self.spectrogramPyramid = SpectrogramImage.makePyramid(from: data, intensity: intensity)
            self.spectrogramImage = spectrogramPyramid?.base
        } else {
            self.spectrogramPyramid = nil
            self.spectrogramImage = nil
        }
    }

    /// Rebuild the image at a new opacity without recomputing the analysis.
    @MainActor
    public func updateSpectrogramIntensity(_ intensity: Float) {
        guard let data = spectrogram else { return }
        spectrogramIntensity = intensity
        spectrogramPyramid = SpectrogramImage.makePyramid(from: data, intensity: intensity)
        spectrogramImage = spectrogramPyramid?.base
    }

    /// Inject precomputed peaks (e.g. restored from a saved `.alphasub` project)
    /// so the timeline draws instantly without rescanning the audio.
    @MainActor
    public func loadCachedSamples(_ samples: [Float], duration: Double) {
        _ = beginGeneration()   // a reading still running must not overwrite these
        self.loadProgress = nil
        self.revision += 1
        self.samples = samples
        self.duration = duration
        self.downsampledCache = [:]
        self.isLoaded = !samples.isEmpty
    }

    public func loadAudio(from url: URL, targetSampleCount: Int = 8000) async {
        let myGeneration = beginGeneration()
        await MainActor.run {
            self.isLoaded = false
            self.loadProgress = nil
            self.revision += 1
            self.samples = []
            self.speechRegions = []
            self.spectrogram = nil
            self.spectrogramPyramid = nil
            self.spectrogramImage = nil
            self.downsampledCache = [:]
        }

        let asset = AVAsset(url: url)

        let assetDuration: Double
        do {
            let dur = try await asset.load(.duration)
            guard dur.seconds > 0 else { return }
            assetDuration = dur.seconds
        } catch {
            return
        }

        let audioTracks: [AVAssetTrack]
        do {
            audioTracks = try await asset.load(.tracks).filter { $0.mediaType == .audio }
        } catch {
            return
        }
        guard let audioTrack = audioTracks.first else { return }

        let outputSetting: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM as UInt32,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false,
        ]

        guard let reader = try? AVAssetReader(asset: asset) else { return }

        let trackOutput = AVAssetReaderTrackOutput(
            track: audioTrack,
            outputSettings: outputSetting
        )
        trackOutput.alwaysCopiesSampleData = true

        guard reader.canAdd(trackOutput) else { return }
        reader.add(trackOutput)

        guard reader.startReading() else { return }

        var channels = 2
        var sampleRate: Double = 48_000
        do {
            let formatDescriptions = try await audioTrack.load(.formatDescriptions)
            if let desc = formatDescriptions.first {
                let cmFormat = desc as CMFormatDescription
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(cmFormat) {
                    channels = Int(asbd.pointee.mChannelsPerFrame)
                    if channels < 1 { channels = 1 }
                    if asbd.pointee.mSampleRate > 0 { sampleRate = asbd.pointee.mSampleRate }
                }
            }
        } catch {
            // use defaults
        }

        // Bucket peaks directly in a single pass — no giant intermediate array.
        // Resolution scales with duration (~120 buckets/sec) so zooming stays sharp,
        // capped to keep memory bounded for very long files.
        let buckets = max(targetSampleCount,
                          min(1_500_000, Int(assetDuration * 120)))
        let expectedFrames = max(1, Int(assetDuration * sampleRate))
        var peaks = [Float](repeating: 0, count: buckets)
        var globalFrame = 0
        var lastPublication = Date()
        var superseded = false

        peaks.withUnsafeMutableBufferPointer { peakBuf in
            while let sampleBuffer = trackOutput.copyNextSampleBuffer() {
                // Every two seconds: show what has been read, and stop if a
                // newer load has started.
                if Date().timeIntervalSince(lastPublication) >= 2 {
                    lastPublication = Date()
                    guard isCurrent(myGeneration) else { superseded = true; break }
                    let snapshot = Array(peakBuf)
                    let progress = min(1, Double(globalFrame) / Double(expectedFrames))
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.isCurrent(myGeneration) else { return }
                        self.samples = snapshot
                        self.duration = assetDuration
                        self.downsampledCache = [:]
                        self.loadProgress = progress
                        self.revision += 1
                    }
                }
                let frameCount = sampleBuffer.numSamples
                guard frameCount > 0, let blockBuffer = sampleBuffer.dataBuffer else { continue }

                let bufferLength = CMBlockBufferGetDataLength(blockBuffer)
                guard bufferLength > 0 else { continue }

                var data = [UInt8](repeating: 0, count: bufferLength)
                let status = data.withUnsafeMutableBytes { ptr in
                    CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: bufferLength, destination: ptr.baseAddress!)
                }
                guard status == kCMBlockBufferNoErr else { continue }

                data.withUnsafeBytes { rawPtr in
                    let floatPtr = rawPtr.baseAddress!.assumingMemoryBound(to: Float.self)
                    let totalFloats = bufferLength / MemoryLayout<Float>.size
                    let frames = min(frameCount, totalFloats / channels)

                    for f in 0..<frames {
                        let v = abs(floatPtr[f * channels])
                        let b = min(buckets - 1, globalFrame * buckets / expectedFrames)
                        if v > peakBuf[b] { peakBuf[b] = v }
                        globalFrame += 1
                    }
                }
            }
        }

        reader.cancelReading()

        guard !superseded, isCurrent(myGeneration) else { return }
        guard globalFrame > 0 else {
            await MainActor.run { if self.isCurrent(myGeneration) { self.loadProgress = nil } }
            return
        }

        let finalSamples = peaks
        let finalDuration = assetDuration

        await MainActor.run {
            guard self.isCurrent(myGeneration) else { return }
            self.samples = finalSamples
            self.duration = finalDuration
            self.isLoaded = true
            self.loadProgress = nil
            self.revision += 1
            self.downsampledCache = [:]
        }
    }

    /// Downsample (or upsample) the samples in [startFraction, endFraction] to exactly `count` values.
    /// Always returns exactly `count` elements so the caller fills the full view width.
    public func downsampledRange(count: Int, startFraction: Double, endFraction: Double) -> [Float] {
        guard !samples.isEmpty, count > 0, startFraction < endFraction else { return [] }
        let sf = max(0.0, min(1.0, startFraction))
        let ef = max(sf,  min(1.0, endFraction))
        let si = Int(sf * Double(samples.count))
        let ei = min(samples.count, max(si + 1, Int(ef * Double(samples.count))))
        guard si < ei else { return [] }

        let rangeCount = ei - si
        var result = [Float](repeating: 0, count: count)

        if count <= rangeCount {
            // Downsample: peak per bucket
            let bucket = Double(rangeCount) / Double(count)
            for i in 0..<count {
                let a = si + Int(Double(i)     * bucket)
                let b = si + min(Int(Double(i + 1) * bucket), rangeCount)
                var peak: Float = 0
                for j in a..<b { if samples[j] > peak { peak = samples[j] } }
                result[i] = peak
            }
        } else {
            // Upsample: nearest-neighbour (zoomed past sample resolution)
            for i in 0..<count {
                let src = si + Int(Double(i) / Double(count) * Double(rangeCount))
                result[i] = samples[min(src, ei - 1)]
            }
        }
        return result
    }

    public func downsampled(count: Int) -> [Float] {
        if let cached = downsampledCache[count] {
            return cached
        }
        guard !samples.isEmpty else { return [] }
        guard count < samples.count else { return samples }

        var result = [Float](repeating: 0, count: count)
        let bucketSize = Float(samples.count) / Float(count)

        for i in 0..<count {
            let start = Int(Float(i) * bucketSize)
            let end = min(Int(Float(i + 1) * bucketSize), samples.count)
            var peak: Float = 0
            for j in start..<end {
                if samples[j] > peak { peak = samples[j] }
            }
            result[i] = peak
        }

        downsampledCache[count] = result
        return result
    }

    public func sampleAt(time: Double) -> Float? {
        guard !samples.isEmpty, duration > 0 else { return nil }
        let index = Int((time / duration) * Double(samples.count))
        guard index >= 0, index < samples.count else { return nil }
        return samples[index]
    }
}