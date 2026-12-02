import Foundation
import CoreVideo

// MARK: - Reading a frame into something a scope can count
//
// A scope is a histogram, and a histogram over 2 megapixels sixty times a
// second is not a thing to do per pixel on the main thread. Every scope here
// therefore reads the SAME subsampled grid: one pass over the frame produces
// normalised RGB triples, and the waveform, parade, vectorscope and histogram
// all count over that one array.
//
// Subsampling is honest for these instruments — a waveform is a distribution,
// and a stratified sample of a few hundred thousand pixels has the same shape
// as all of them — but it is NOT honest for clipping detection, which is about
// the extremes rather than the shape. `peak` is therefore accumulated over
// every sampled pixel and reported separately, and the sampler takes whole
// rows so a thin clipped highlight cannot fall between columns.

public struct ScopeSampleGrid: Sendable {

    /// Interleaved R, G, B in 0…1, `count` triples.
    public private(set) var samples: [Float]
    /// Samples along each axis of the grid actually read.
    public private(set) var columns: Int
    public private(set) var rows: Int
    /// The largest value seen in each channel, over the sampled pixels.
    public private(set) var peak: (r: Float, g: Float, b: Float)
    /// The largest Rec. 709 luma of any one sampled pixel — what a luma
    /// waveform's readout shows. It is NOT the luma of `peak`: the three
    /// channel peaks usually come from three different pixels, and weighting
    /// them together reports a brightness nothing in the picture has.
    public private(set) var peakLuma: Float

    public var count: Int { columns * rows }

    /// `peakLuma` left out is measured from `samples`.
    public init(samples: [Float] = [], columns: Int = 0, rows: Int = 0,
                peak: (r: Float, g: Float, b: Float) = (0, 0, 0),
                peakLuma: Float? = nil) {
        self.samples = samples
        self.columns = columns
        self.rows = rows
        self.peak = peak
        if let peakLuma {
            self.peakLuma = peakLuma
        } else {
            var highest: Float = 0
            var i = 0
            while i + 2 < samples.count {
                let y = 0.2126 * samples[i] + 0.7152 * samples[i + 1] + 0.0722 * samples[i + 2]
                if y > highest { highest = y }
                i += 3
            }
            self.peakLuma = highest
        }
    }

    /// Rec. 709 luma of the sample at `index`.
    @inline(__always)
    public func luma(at index: Int) -> Float {
        let i = index * 3
        return 0.2126 * samples[i] + 0.7152 * samples[i + 1] + 0.0722 * samples[i + 2]
    }

    @inline(__always)
    public func rgb(at index: Int) -> (Float, Float, Float) {
        let i = index * 3
        return (samples[i], samples[i + 1], samples[i + 2])
    }
}

public enum ScopeSampler {

    /// Roughly this many pixels are read per frame regardless of resolution,
    /// so a 4K scope costs what a 2K one does.
    public static let defaultBudget = 240_000

    static let supportedFormats: Set<OSType> = [
        kCVPixelFormatType_32BGRA,
        kCVPixelFormatType_64RGBALE,
    ]

    /// Whether a buffer of this format can be measured. Public so a caller can
    /// tell "nothing to show yet" from "this picture cannot be scoped".
    public static func canSample(_ buffer: CVPixelBuffer) -> Bool {
        supportedFormats.contains(CVPixelBufferGetPixelFormatType(buffer))
    }

    /// Reads a pixel buffer into a grid. Supports the two formats the players
    /// produce: 32-bit BGRA for display frames and 64-bit RGBA for the wide
    /// authoring path.
    public static func sample(_ buffer: CVPixelBuffer,
                              budget: Int = defaultBudget) -> ScopeSampleGrid {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0 else { return ScopeSampleGrid() }

        // One step for both axes keeps the sample square, so the waveform's
        // horizontal position still means "this part of the picture".
        let step = max(1, Int((Double(width * height) / Double(max(1, budget))).squareRoot().rounded(.up)))
        let columns = (width + step - 1) / step
        let rows = (height + step - 1) / step

        // Only the two interleaved formats the players produce. A planar or
        // YUV buffer has no single base address to walk this way, and reading
        // one as if it were BGRA does not fail — it draws a confident,
        // completely wrong trace, which is worse than no scope at all.
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard supportedFormats.contains(format) else { return ScopeSampleGrid() }

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return ScopeSampleGrid() }
        let stride = CVPixelBufferGetBytesPerRow(buffer)

        var samples = [Float](repeating: 0, count: columns * rows * 3)
        var peakR: Float = 0, peakG: Float = 0, peakB: Float = 0, peakY: Float = 0

        samples.withUnsafeMutableBufferPointer { out in
            var o = 0
            switch format {
            case kCVPixelFormatType_64RGBALE:
                let scale = Float(1.0 / 65535.0)
                for row in 0..<rows {
                    let y = min(height - 1, row * step)
                    let line = base.advanced(by: y * stride).assumingMemoryBound(to: UInt16.self)
                    for column in 0..<columns {
                        let x = min(width - 1, column * step) * 4
                        let r = Float(line[x]) * scale
                        let g = Float(line[x + 1]) * scale
                        let b = Float(line[x + 2]) * scale
                        out[o] = r; out[o + 1] = g; out[o + 2] = b; o += 3
                        if r > peakR { peakR = r }
                        if g > peakG { peakG = g }
                        if b > peakB { peakB = b }
                        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                        if luma > peakY { peakY = luma }
                    }
                }
            default:
                // 32BGRA: B, G, R, A.
                let scale = Float(1.0 / 255.0)
                for row in 0..<rows {
                    let y = min(height - 1, row * step)
                    let line = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
                    for column in 0..<columns {
                        let x = min(width - 1, column * step) * 4
                        let b = Float(line[x]) * scale
                        let g = Float(line[x + 1]) * scale
                        let r = Float(line[x + 2]) * scale
                        out[o] = r; out[o + 1] = g; out[o + 2] = b; o += 3
                        if r > peakR { peakR = r }
                        if g > peakG { peakG = g }
                        if b > peakB { peakB = b }
                        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                        if luma > peakY { peakY = luma }
                    }
                }
            }
        }

        return ScopeSampleGrid(samples: samples, columns: columns, rows: rows,
                               peak: (peakR, peakG, peakB), peakLuma: peakY)
    }
}
