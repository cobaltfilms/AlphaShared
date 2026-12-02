import Foundation
import CoreVideo
import CoreGraphics
import Combine

// MARK: - Driving the instruments from a playing picture
//
// Frames arrive on the display queue at frame rate. Scopes do NOT need to be
// rebuilt at frame rate — the eye cannot read a waveform that changes 24 times
// a second, and rebuilding four rasters that often would take the display
// queue's time away from the picture. So the monitor keeps only the LATEST
// frame and rasterises on its own clock, dropping everything in between.
//
// The retained buffer is the reason `submit` is cheap enough to call from the
// display loop: it is a retain and a pointer swap, no copy and no work.

@MainActor
public final class ScopeMonitor: ObservableObject {

    public struct Configuration: Sendable, Equatable, Codable {
        public var showsWaveform: Bool
        public var waveformMode: ScopeWaveform.Mode
        public var showsVectorscope: Bool
        public var showsHistogram: Bool
        /// How often the instruments are rebuilt, in hertz. Twelve is enough
        /// to read and a quarter of the work of doing it per frame.
        public var refreshHz: Double

        /// Trace brightness as the slider holds it: stops either side of the
        /// default, −2…+3. The gain handed to the rasteriser is
        /// `defaultGain × 2^traceBrightness`, so equal steps of the slider are
        /// equal steps to the eye.
        public var traceBrightness: Double = 0
        /// How strongly the graticule is drawn, 0…1. Separate from the trace
        /// on every instrument worth copying: the lines are a reference, and
        /// how much reference someone wants depends on the room.
        public var graticuleBrightness: Double = 0.6
        /// Vectorscope in the picture's own colours rather than one tint.
        public var colourisesVectorscope: Bool = true
        /// Vectorscope magnified ×2 about the neutral centre.
        public var zoomsVectorscope: Bool = false
        /// What the waveform's graticule is labelled in.
        public var waveformScale: WaveformScale = .percent

        public enum WaveformScale: String, Sendable, Codable, CaseIterable {
            case percent
            /// 12-bit code values, 0…4095 — what a DCP's samples are counted in.
            case codeValue12
        }

        public static let traceBrightnessRange: ClosedRange<Double> = -2...3

        /// The rasteriser's gain for the current slider position.
        public var traceGain: Float {
            let stops = min(max(traceBrightness, Self.traceBrightnessRange.lowerBound),
                            Self.traceBrightnessRange.upperBound)
            return ScopeWaveform.defaultGain * Float(pow(2, stops))
        }

        public init(showsWaveform: Bool = true,
                    waveformMode: ScopeWaveform.Mode = .parade,
                    showsVectorscope: Bool = true,
                    showsHistogram: Bool = false,
                    refreshHz: Double = 12) {
            self.showsWaveform = showsWaveform
            self.waveformMode = waveformMode
            self.showsVectorscope = showsVectorscope
            self.showsHistogram = showsHistogram
            self.refreshHz = max(1, refreshHz)
        }

        // Decoded field by field, each falling back to its default: the
        // configuration is saved in preferences, and a build that adds a
        // setting must still read what the previous one wrote.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init()
            showsWaveform = try c.decodeIfPresent(Bool.self, forKey: .showsWaveform) ?? showsWaveform
            waveformMode = try c.decodeIfPresent(ScopeWaveform.Mode.self, forKey: .waveformMode) ?? waveformMode
            showsVectorscope = try c.decodeIfPresent(Bool.self, forKey: .showsVectorscope) ?? showsVectorscope
            showsHistogram = try c.decodeIfPresent(Bool.self, forKey: .showsHistogram) ?? showsHistogram
            refreshHz = max(1, try c.decodeIfPresent(Double.self, forKey: .refreshHz) ?? refreshHz)
            traceBrightness = try c.decodeIfPresent(Double.self, forKey: .traceBrightness) ?? traceBrightness
            graticuleBrightness = try c.decodeIfPresent(Double.self, forKey: .graticuleBrightness) ?? graticuleBrightness
            colourisesVectorscope = try c.decodeIfPresent(Bool.self, forKey: .colourisesVectorscope) ?? colourisesVectorscope
            zoomsVectorscope = try c.decodeIfPresent(Bool.self, forKey: .zoomsVectorscope) ?? zoomsVectorscope
            waveformScale = try c.decodeIfPresent(WaveformScale.self, forKey: .waveformScale) ?? waveformScale
        }

        /// For preferences: the whole configuration as one string.
        public var encoded: String {
            (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }

        public init?(encoded: String) {
            guard let data = encoded.data(using: .utf8), !data.isEmpty,
                  let value = try? JSONDecoder().decode(Configuration.self, from: data) else { return nil }
            self = value
        }

        public var wantsAnything: Bool {
            showsWaveform || showsVectorscope || showsHistogram
        }
    }

    @Published public var configuration: Configuration {
        didSet {
            guard configuration != oldValue else { return }
            if configuration.refreshHz != oldValue.refreshHz { restart() }
            // A setting changed: draw it now, from the frame already on
            // screen. The instruments were only rebuilt when a NEW frame
            // arrived, so on a paused picture — which is when anyone adjusts
            // a scope — choosing RGB Waveform or Luma, or moving the
            // brightness slider, did nothing at all until playback resumed.
            rebuildFromLastFrame()
        }
    }

    @Published public private(set) var waveform: CGImage?
    @Published public private(set) var vectorscope: CGImage?
    @Published public private(set) var histogram: [[Float]] = []
    /// The largest value each channel reached in the last measured frame —
    /// the clipping readout, which a subsampled trace cannot be trusted for
    /// on its own.
    @Published public private(set) var peak: (r: Float, g: Float, b: Float) = (0, 0, 0)
    /// The largest luma of any one pixel in the last measured frame: the
    /// readout of the luma waveform, where three channel peaks say nothing
    /// about the single trace on show.
    @Published public private(set) var peakLuma: Float = 0

    /// Raster sizes. Wider than they are displayed, so the image can be scaled
    /// down cleanly rather than up.
    public var waveformSize = (width: 768, height: 384)
    public var vectorscopeSize = 384

    private let latest = LatestFrame()
    /// One build at a time. Without it a machine that cannot rasterise inside
    /// the tick interval queues a second build behind the first and a third
    /// behind that, and the scopes fall further behind the picture the harder
    /// they are working — the failure mode where the fix looks like "the
    /// scopes are slow" and the cause is that there are four of them.
    private var isBuilding = false
    /// Moved on by `stop`, so a build that finishes after it is thrown away
    /// instead of being published by a monitor that is no longer running.
    private var generation = 0
    /// A setting changed while a build was running.
    private var needsRebuild = false
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "com.alphasub.scopes", qos: .utility)

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    deinit { timer?.cancel() }

    /// Call from anywhere, including a display queue at frame rate.
    public nonisolated func submit(_ pixelBuffer: CVPixelBuffer) {
        latest.store(pixelBuffer)
    }

    public func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        let interval = 1.0 / configuration.refreshHz
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(20))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    public func stop() {
        timer?.cancel()
        timer = nil
        latest.store(nil)
        isBuilding = false
        // A build that is still running belongs to the monitor as it was.
        generation &+= 1
        // And what it last drew belongs to the picture it was watching: a new
        // project opened on the previous film's traces and peak readout, over
        // "No picture in this composition".
        waveform = nil
        vectorscope = nil
        histogram = []
        peak = (0, 0, 0)
        peakLuma = 0
    }

    private func restart() {
        guard timer != nil else { return }
        let frame = latest.last()
        stop()
        start()
        // Only the clock changed: keep showing the frame that is on screen.
        if let frame { latest.store(frame) }
    }

    /// Runs on `queue`. Reads the configuration through a snapshot taken on
    /// the main actor, so the raster work never touches published state.
    private nonisolated func tick() {
        guard let buffer = latest.take() else { return }
        rebuild(from: buffer)
    }

    /// Rebuilds from the last frame submitted, if the monitor is running and
    /// has seen one.
    private func rebuildFromLastFrame() {
        guard timer != nil, let buffer = latest.last() else { return }
        // Asked again once the build in flight (if any) has finished, so the
        // final position of a dragged slider is the one that is drawn.
        if isBuilding { needsRebuild = true; return }
        rebuild(from: buffer)
    }

    private nonisolated func rebuild(from buffer: CVPixelBuffer) {
        Task { @MainActor [weak self] in
            guard let self, self.configuration.wantsAnything, !self.isBuilding else { return }
            self.isBuilding = true
            defer {
                self.isBuilding = false
                if self.needsRebuild {
                    self.needsRebuild = false
                    self.rebuildFromLastFrame()
                }
            }
            let configuration = self.configuration
            let generation = self.generation
            let waveformSize = self.waveformSize
            let vectorscopeSize = self.vectorscopeSize
            let result = await Self.build(buffer: buffer,
                                          configuration: configuration,
                                          waveformSize: waveformSize,
                                          vectorscopeSize: vectorscopeSize)
            guard generation == self.generation else { return }
            self.waveform = result.waveform
            self.vectorscope = result.vectorscope
            self.histogram = result.histogram
            self.peak = result.peak
            self.peakLuma = result.peakLuma
        }
    }

    private struct Built: Sendable {
        var waveform: CGImage?
        var vectorscope: CGImage?
        var histogram: [[Float]]
        var peak: (r: Float, g: Float, b: Float)
        var peakLuma: Float
    }

    private static func build(buffer: CVPixelBuffer,
                              configuration: Configuration,
                              waveformSize: (width: Int, height: Int),
                              vectorscopeSize: Int) async -> Built {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let grid = ScopeSampler.sample(buffer)
                var built = Built(waveform: nil, vectorscope: nil,
                                  histogram: [], peak: grid.peak,
                                  peakLuma: grid.peakLuma)

                if configuration.showsWaveform {
                    let rasters = ScopeWaveform.raster(from: grid,
                                                       mode: configuration.waveformMode,
                                                       width: waveformSize.width,
                                                       height: waveformSize.height,
                                                       gain: configuration.traceGain,
                                                       softened: true)
                    let tints: [(r: Double, g: Double, b: Double)]
                    switch configuration.waveformMode {
                    case .luma: tints = [ScopeImage.lumaTint]
                    case .rgbOverlay: tints = ScopeImage.overlayTints
                    case .parade: tints = ScopeImage.channelTints
                    }
                    built.waveform = ScopeImage.image(
                        rasters: rasters, tints: tints,
                        sideBySide: configuration.waveformMode == .parade)
                }
                if configuration.showsVectorscope {
                    var raster = ScopeVectorscope.colourRaster(
                        from: grid, size: vectorscopeSize,
                        gain: configuration.traceGain,
                        zoom: configuration.zoomsVectorscope ? 2 : 1)
                    if configuration.colourisesVectorscope {
                        built.vectorscope = ScopeImage.image(colourRaster: raster)
                    } else {
                        raster.intensity.soften()
                        built.vectorscope = ScopeImage.image(rasters: [raster.intensity],
                                                             tints: [ScopeImage.lumaTint],
                                                             sideBySide: false)
                    }
                }
                if configuration.showsHistogram {
                    built.histogram = ScopeHistogram.channels(from: grid, bins: 256, sharedPeak: true)
                }
                continuation.resume(returning: built)
            }
        }
    }
}

/// A one-slot mailbox for the newest frame. The display loop writes, the scope
/// clock reads, and everything the reader missed is simply gone — which is the
/// correct behaviour here: a scope shows the picture NOW, not a backlog.
private final class LatestFrame: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?
    /// The newest frame ever stored, kept after it has been taken: what a
    /// change of settings is redrawn from while the picture is paused.
    private var newest: CVPixelBuffer?

    func store(_ pixelBuffer: CVPixelBuffer?) {
        lock.lock(); buffer = pixelBuffer; newest = pixelBuffer; lock.unlock()
    }

    func last() -> CVPixelBuffer? {
        lock.lock(); defer { lock.unlock() }
        return newest
    }

    func take() -> CVPixelBuffer? {
        lock.lock(); defer { lock.unlock() }
        let value = buffer
        buffer = nil
        return value
    }
}
