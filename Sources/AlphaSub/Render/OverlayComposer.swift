import Foundation
import CoreImage
import CoreVideo
import CoreGraphics
import AlphaSubCore
import AlphaSubFormats
import AlphaSubUI

// MARK: - Frame geometry

/// Pure math describing how a source frame maps onto the output canvas.
/// Mirrors the DeckLink bridge's aspect-fit behaviour, plus the fill/crop
/// modes vertical platform presets need.
struct FrameGeometry {
    let outputSize: CGSize
    /// Where the (scaled) picture lands on the output canvas, top-down origin.
    let pictureRect: CGRect
    /// Scale + translate applied to the source image (bottom-up CI space).
    let transform: CGAffineTransform

    /// - Parameters:
    ///   - fill: true = scale-to-fill and crop (centerCrop); false = aspect-fit.
    ///   - pan: -1…1 horizontal pick within the cropped overflow (fill only).
    init(source: CGSize, output: CGSize, fill: Bool, pan: Double = 0) {
        self.outputSize = output
        guard source.width > 0, source.height > 0, output.width > 0, output.height > 0 else {
            pictureRect = CGRect(origin: .zero, size: output)
            transform = .identity
            return
        }
        let sx = output.width / source.width
        let sy = output.height / source.height
        let s = fill ? max(sx, sy) : min(sx, sy)
        let w = source.width * s
        let h = source.height * s
        var x = (output.width - w) / 2
        let y = (output.height - h) / 2
        if fill, w > output.width {
            // Pan slides the crop window across the horizontal overflow.
            x += CGFloat(pan.clamped(to: -1...1)) * ((w - output.width) / 2)
        }
        pictureRect = fill
            ? CGRect(origin: .zero, size: output)
            : CGRect(x: x, y: y, width: w, height: h)
        transform = CGAffineTransform(scaleX: s, y: s).concatenating(
            CGAffineTransform(translationX: x, y: y))
    }

    var isIdentity: Bool {
        transform == .identity && pictureRect == CGRect(origin: .zero, size: outputSize)
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

// MARK: - Overlay composer

/// Blends subtitle/BITC/watermark overlays onto decoded frames and maps them
/// onto the output raster (crop / letterbox / blurred-pad), using a
/// Metal-backed CIContext and a recycled CVPixelBuffer pool. This is the
/// Swift counterpart of the pixel compositing the DeckLink bridge does in
/// Objective-C++.
final class OverlayComposer {
    private let ciContext: CIContext
    private let geometry: FrameGeometry
    /// Scale-to-fill geometry used as the blurred background in blurPad mode.
    private let fillGeometry: FrameGeometry
    private let fillMode: VerticalFillMode
    private var pool: CVPixelBufferPool?
    private let blurRadius: CGFloat

    /// Where the actual picture lands on the output canvas (top-down) — the
    /// rect subtitles should be laid out within.
    let pictureRect: CGRect

    init(source: CGSize, output: CGSize, fillMode: VerticalFillMode, pan: Double) {
        self.fillMode = fillMode
        self.geometry = FrameGeometry(source: source, output: output,
                                      fill: fillMode == .centerCrop, pan: pan)
        self.fillGeometry = FrameGeometry(source: source, output: output, fill: true, pan: 0)
        self.pictureRect = geometry.pictureRect
        self.blurRadius = max(output.height / 1080 * 50, 20)
        // Color management OFF: with a working/output color space set, Core
        // Image converts video pixels through linear light and re-encodes
        // them with a transfer curve that doesn't match the source's,
        // washing out every composed frame (gamma shift visible against the
        // master in pro players). Compositing in device space passes source
        // pixel values through numerically untouched — the same convention
        // as the DeckLink bridge's overlay blend.
        self.ciContext = CIContext(options: [
            .cacheIntermediates: false,
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
        ])

        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(output.width),
            kCVPixelBufferHeightKey as String: Int(output.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
    }

    var isIdentity: Bool { geometry.isIdentity }

    /// True when the source frame needs no processing at all for this job
    /// (identity geometry and nothing to burn) — callers can pass the decoded
    /// buffer straight through.
    func canPassThrough(fullFrame: CGImage?, placed: [PlacedOverlay]) -> Bool {
        fullFrame == nil && placed.isEmpty && geometry.isIdentity
    }

    /// Composites one output frame:
    ///   background (black, or blurred fill in blurPad mode)
    ///   → picture mapped by the geometry
    ///   → `fullFrame` overlay (subtitles, authored at output raster size)
    ///   → `placed` overlays (BITC, watermark) at their top-down origins.
    func compose(source: CVPixelBuffer, fullFrame: CGImage?, placed: [PlacedOverlay]) -> CVPixelBuffer? {
        guard let pool, geometry.outputSize.width > 0 else { return nil }
        var outBuffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outBuffer)
        guard let outBuffer else { return nil }

        let canvas = CGRect(origin: .zero, size: geometry.outputSize)
        let sourceImage = CIImage(cvPixelBuffer: source)

        // Background layer.
        var background = CIImage(color: .black).cropped(to: canvas)
        if fillMode == .blurPad, !geometry.isIdentity, geometry.pictureRect != canvas {
            // The frame itself, scaled to fill, heavily blurred and dimmed —
            // the standard social vertical look.
            let filled = sourceImage
                .transformed(by: fillGeometry.transform)
                .cropped(to: canvas)
                .clampedToExtent()
                .applyingGaussianBlur(sigma: blurRadius)
                .cropped(to: canvas)
            let dim = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.2))
                .cropped(to: canvas)
            background = dim.composited(over: filled)
        }

        var image = sourceImage
            .transformed(by: geometry.transform)
            .composited(over: background)

        if let fullFrame {
            // Authored top-down at output raster size; CIImage(cgImage:)
            // lands it upright and aligned.
            image = CIImage(cgImage: fullFrame).composited(over: image)
        }
        for overlay in placed {
            // Convert the top-down origin to CI's bottom-up space.
            let ciY = geometry.outputSize.height - overlay.origin.y - CGFloat(overlay.image.height)
            image = CIImage(cgImage: overlay.image)
                .transformed(by: CGAffineTransform(translationX: overlay.origin.x, y: ciY))
                .composited(over: image)
        }

        // nil colorSpace = no color matching on output either.
        ciContext.render(image.cropped(to: canvas), to: outBuffer,
                         bounds: canvas, colorSpace: nil)
        // The composite holds the source's own pixel values, so it carries the
        // source's colour tags too. A frame without an overlay reaches the
        // writer as the decoded buffer, tags and all. A composite left untagged
        // was colour-matched differently by the writer: the picture's luma
        // jumped 12–18 code values whenever a subtitle came on (a DCP export,
        // Paul 2026-09-11). Cleared first: pool buffers are reused.
        CVBufferRemoveAllAttachments(outBuffer)
        CVBufferPropagateAttachments(source, outBuffer)
        return outBuffer
    }
}

// MARK: - Subtitle overlay provider

/// Resolves and caches the burned-in subtitle overlay for a frame time —
/// the offline counterpart of DeckLinkOutputController.currentOverlay.
/// Appearance is snapshotted per job, so the cache key is just the cue.
final class SubtitleOverlayProvider {
    private let subtitles: [Subtitle]
    private let intervals: [(Double, Double)]
    private let track: Track?
    private let appearance: SubtitleAppearance
    private let display: SubtitleDisplaySettings
    private let activeInsets: PlayerMath.ActivePictureInsets
    private let timecodeOffset: Double
    private let pixelSize: CGSize
    private let naturalSize: CGSize
    private let activePictureRect: CGRect?
    /// Non-nil when the burn-in came out of a DCP, in which case the cues are
    /// drawn through the player's own renderer.
    private let dcpStyle: DCPOverlayStyle?
    private let storedPictureSize: CGSize?
    private let dcpActivePictureSize: CGSize?

    /// One provider serves every export worker at once: the DCP export
    /// composes on one thread per core. Without this lock one worker released
    /// the cached image while another was retaining it, and AlphaDCP 1.2.2
    /// crashed exporting a DCP with burned-in subtitles (Paul, 2026-09-11).
    /// A new cue is also drawn once, not once per worker.
    private let cacheLock = NSLock()
    private var cachedKey: String?
    private var cachedOverlay: CGImage?

    init(job: VideoExportJob, pixelSize: CGSize, naturalSize: CGSize, activePictureRect: CGRect?) {
        let track = job.burnInTrack
        self.subtitles = track?.subtitles ?? []
        self.intervals = subtitles.map { ($0.startTime.seconds, $0.endTime.seconds) }
        self.track = track
        self.appearance = job.appearance
        self.display = job.display
        self.activeInsets = job.activeInsets
        self.timecodeOffset = job.timecodeOffset
        self.pixelSize = pixelSize
        self.naturalSize = naturalSize
        self.activePictureRect = activePictureRect
        self.dcpStyle = job.dcpOverlayStyle
        self.storedPictureSize = job.storedPictureSize
        self.dcpActivePictureSize = job.activePictureSize
    }

    func overlay(at time: Double) -> CGImage? {
        guard !subtitles.isEmpty else { return nil }
        guard let idx = PlayerMath.subtitleIndex(at: time,
                                                 timecodeOffset: timecodeOffset,
                                                 intervals: intervals) else {
            return nil
        }
        let sub = subtitles[idx]
        let key = "\(sub.id.uuidString)-\(sub.plainText.hashValue)"
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if key == cachedKey { return cachedOverlay }

        let pos: (vertical: VerticalPosition, horizontal: HorizontalPosition, alignment: AlphaSubCore.TextAlignment)
        if let track {
            pos = track.effectivePosition(for: sub)
        } else {
            pos = (sub.verticalPosition, sub.horizontalPosition, sub.alignment)
        }
        let image: CGImage?
        if let dcpStyle {
            // The package's own look, drawn by the same three steps the player
            // takes. Two renderers cannot be made to agree by tuning one of
            // them; this uses the player's, so a reference file shows what the
            // projector will.
            let lines = DCPLineResolver.lines(
                for: sub,
                cuePosition: DCPResolvedPosition(vertical: pos.vertical,
                                                 horizontal: pos.horizontal,
                                                 alignment: pos.alignment))
            let picture = DCPOverlayGeometry.pictureRect(
                in: pixelSize,
                storedPictureSize: storedPictureSize,
                activePictureSize: dcpActivePictureSize,
                videoAspect: naturalSize.height > 0 ? naturalSize.width / naturalSize.height : nil)
            image = DCPOverlayRenderer.render(lines: lines,
                                              style: dcpStyle,
                                              canvasSize: pixelSize,
                                              pictureRect: picture)
        } else {
            image = SubtitleFrameCompositor.renderOverlay(
                subtitle: sub,
                effectiveVertical: pos.vertical,
                effectiveHorizontal: pos.horizontal,
                effectiveAlignment: pos.alignment,
                appearance: appearance,
                display: display,
                activeInsets: activeInsets,
                pixelSize: pixelSize,
                videoNaturalSize: naturalSize,
                activePictureRect: activePictureRect)
        }
        cachedKey = key
        cachedOverlay = image
        return image
    }
}
