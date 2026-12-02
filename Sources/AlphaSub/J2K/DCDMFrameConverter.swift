import Foundation
import CoreImage
import CoreVideo
import AlphaSubColor

// MARK: - A decoded video frame becomes DCDM essence
//
// Three things happen between an AVFoundation pixel buffer and the planar
// X'Y'Z' the encoder wants, and all three are places a DCP goes wrong:
//
//   1. GEOMETRY. The source is fitted into the DCI aspect it was assigned,
//      letterboxed or pillarboxed, never stretched. A 16:9 master in a Flat
//      container is 1998x1080 with black at top and bottom, not a squeezed
//      1.78 picture claiming to be 1.85.
//   2. RANGE AND DEPTH. Core Image renders into a 16-bit buffer, so a 10-bit
//      ProRes keeps its ten bits all the way to a 12-bit essence instead of
//      being flattened to 8 on the way past.
//   3. COLOUR. `ColorPipeline` does the transfer -> linear -> matrix ->
//      transfer conversion, with the source space and the chromatic
//      adaptation both named by the caller rather than guessed.
//
// Core Image's own colour management is switched OFF — working and output
// colour spaces are null — so the scale is a resampling of the numbers we
// were given and nothing else. Leaving it on is what once shipped washed-out
// video exports: CI helpfully converts to its working space, and every value
// the colour pipeline then reads has already been changed behind its back.

public final class DCDMFrameConverter {

    public enum ConversionError: LocalizedError {
        case bufferAllocationFailed
        case renderFailed

        public var errorDescription: String? {
            switch self {
            case .bufferAllocationFailed:
                return String(localized: "Couldn't allocate a frame buffer for the conversion.")
            case .renderFailed:
                return String(localized: "Couldn't render the video frame for encoding.")
            }
        }
    }

    public let profile: DCIProfile
    public let sourceSpace: ColorSpace
    public let adaptation: ChromaticAdaptation
    /// The part of the source that is the picture, in source pixels with the
    /// origin at the TOP left (as a frame is described, not as Core Image
    /// counts). Nil is the whole frame. A 2.39 film delivered inside an HD
    /// master is 1920x803 of picture between two bars: cropped to that, it
    /// fills a Scope container instead of arriving letterboxed inside it.
    public let sourceCrop: CGRect?

    private let pipeline: ColorPipeline
    private let context: CIContext
    private var scratch: CVPixelBuffer?
    /// One reusable output allocation. A feature is six figures of frames, and
    /// a fresh 2048x1080 16-bit buffer per frame is 35 MB of churn a second.
    private var planarScratch: [UInt16]

    public init(profile: DCIProfile,
                sourceSpace: ColorSpace = .rec709,
                sourceRange: ColorRange = .full,
                adaptation: ChromaticAdaptation = .bradford,
                sourceCrop: CGRect? = nil) {
        self.profile = profile
        self.sourceSpace = sourceSpace
        self.adaptation = adaptation
        self.sourceCrop = sourceCrop
        self.pipeline = ColorPipeline(from: sourceSpace,
                                      to: .dcdmXYZ,
                                      adaptation: adaptation,
                                      sourceBitDepth: 16,
                                      targetBitDepth: profile.bitDepth,
                                      targetRange: .full)
        self.context = CIContext(options: [
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
            .cacheIntermediates: false,
        ])
        let (w, h) = profile.size
        self.planarScratch = [UInt16](repeating: 0, count: w * h * 3)
        _ = sourceRange   // reserved: a limited-range source is expanded by the
                          // decoder before it reaches us; the parameter exists
                          // so a raw path can say otherwise without a new API.
    }

    /// The rect the source occupies inside the DCI frame, and the scale that
    /// puts it there. Pure arithmetic, so the fit can be tested and shown in
    /// the UI without decoding anything.
    public static func fit(sourceWidth: Int, sourceHeight: Int,
                           into target: (width: Int, height: Int)) -> CGRect {
        guard sourceWidth > 0, sourceHeight > 0 else { return .zero }
        let scale = min(Double(target.width) / Double(sourceWidth),
                        Double(target.height) / Double(sourceHeight))
        let w = (Double(sourceWidth) * scale).rounded()
        let h = (Double(sourceHeight) * scale).rounded()
        return CGRect(x: ((Double(target.width) - w) / 2).rounded(),
                      y: ((Double(target.height) - h) / 2).rounded(),
                      width: w, height: h)
    }

    /// The largest centred rect of `ratio` inside a source frame, top-left
    /// origin: bars removed from the long side, nothing stretched. A source
    /// already at the ratio (within half a percent) is left whole.
    public static func centeredCrop(sourceWidth: Int, sourceHeight: Int, ratio: Double) -> CGRect {
        let full = CGRect(x: 0, y: 0, width: sourceWidth, height: sourceHeight)
        guard sourceWidth > 0, sourceHeight > 0, ratio > 0 else { return full }
        let sourceRatio = Double(sourceWidth) / Double(sourceHeight)
        if abs(sourceRatio - ratio) / ratio < 0.005 { return full }
        if sourceRatio > ratio {
            let w = (Double(sourceHeight) * ratio).rounded()
            return CGRect(x: ((Double(sourceWidth) - w) / 2).rounded(), y: 0,
                          width: w, height: Double(sourceHeight))
        }
        let h = (Double(sourceWidth) / ratio).rounded()
        return CGRect(x: 0, y: ((Double(sourceHeight) - h) / 2).rounded(),
                      width: Double(sourceWidth), height: h)
    }

    /// `crop` made usable: whole pixels, inside the frame, at least 2x2. Nil
    /// is the whole frame.
    public static func clampedCrop(_ crop: CGRect?, sourceWidth: Int, sourceHeight: Int) -> CGRect {
        let full = CGRect(x: 0, y: 0, width: sourceWidth, height: sourceHeight)
        guard let crop else { return full }
        let inside = crop.integral.intersection(full)
        guard !inside.isNull, inside.width >= 2, inside.height >= 2 else { return full }
        return inside
    }

    /// Converts one decoded frame into planar X'Y'Z' samples: the X plane,
    /// then Y, then Z, `profile.bitDepth` significant bits in each 16-bit
    /// sample — exactly what `J2KEncoder` feeds to `grk_compress`.
    public func planarFrame(from source: CVPixelBuffer) throws -> Data {
        let (tw, th) = profile.size
        let buffer = try scaledBuffer(from: source, width: tw, height: th)

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            throw ConversionError.renderFailed
        }
        let stride = CVPixelBufferGetBytesPerRow(buffer)

        planarScratch.withUnsafeMutableBufferPointer { out in
            guard let outBase = out.baseAddress else { return }
            pipeline.convertToPlanar(source: base.assumingMemoryBound(to: UInt16.self),
                                     width: tw, height: th,
                                     sourceStride: stride,
                                     componentsPerPixel: 4,
                                     into: outBase)
        }
        return planarScratch.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    // MARK: Geometry

    private func scaledBuffer(from source: CVPixelBuffer,
                              width: Int, height: Int) throws -> CVPixelBuffer {
        if scratch == nil {
            var created: CVPixelBuffer?
            let attributes: [CFString: Any] = [
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ]
            let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                             kCVPixelFormatType_64RGBALE,
                                             attributes as CFDictionary, &created)
            guard status == kCVReturnSuccess, let created else {
                throw ConversionError.bufferAllocationFailed
            }
            scratch = created
        }
        guard let destination = scratch else { throw ConversionError.bufferAllocationFailed }

        let sw = CVPixelBufferGetWidth(source)
        let sh = CVPixelBufferGetHeight(source)
        let crop = Self.clampedCrop(sourceCrop, sourceWidth: sw, sourceHeight: sh)
        let rect = Self.fit(sourceWidth: Int(crop.width), sourceHeight: Int(crop.height),
                            into: (width, height))

        // Core Image counts from the bottom left; the crop is given from the
        // top left, as a frame is described.
        let ciCrop = CGRect(x: crop.minX, y: Double(sh) - crop.maxY,
                            width: crop.width, height: crop.height)
        var image = CIImage(cvPixelBuffer: source)
            .cropped(to: ciCrop)
            // Clamped before scaling, so the resampler's edge taps read the
            // picture's own edge and not the bar just outside it — a line of
            // letterbox grey along the top of a cropped Scope frame otherwise.
            .clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -ciCrop.minX, y: -ciCrop.minY))
        let scaleX = rect.width / crop.width
        let scaleY = rect.height / crop.height
        image = image
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
            .cropped(to: rect)

        // Black outside the fitted rect: the letterbox and pillarbox bars. The
        // composite is over an opaque black of the full frame, so nothing is
        // left holding whatever the reused buffer contained last time.
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1))
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        image = image.composited(over: black)

        context.render(image, to: destination)
        return destination
    }
}
