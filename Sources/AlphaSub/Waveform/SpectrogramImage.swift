import Foundation
import CoreGraphics
import AlphaSubCore

// MARK: - Spectrogram image rendering

/// Turns a quantized `SpectrogramData` into a `CGImage` ready to blend under the
/// timeline waveform, using an iZotope-RX-style colormap (black → indigo →
/// magenta → orange → near-white). Quiet cells are made transparent so the
/// image lays over the waveform without hiding it.
///
/// Layout: image is `frames` wide × `bins` tall. Byte row 0 is the **top** of
/// the image and maps to the **highest** frequency, so when drawn upright in the
/// (non-flipped) waveform view low frequencies sit at the bottom — DAW convention.
///
/// A `SpectrogramImagePyramid` holds the same picture at halving time
/// resolutions. Zoomed out, the timeline shows several analysis columns per
/// screen pixel; blitting the full-resolution image there lets CoreGraphics
/// decimate — keeping one column in four and throwing the rest away — which
/// reads as grain and shimmer. Drawing from the level whose column density
/// matches the screen averages the columns instead.
public enum SpectrogramImage {

    /// Build the full-resolution image. `intensity` (≥0) scales opacity.
    /// Returns nil if the data is empty or a bitmap context can't be created.
    public static func make(from data: SpectrogramData, intensity: Float = 1.0) -> CGImage? {
        guard hasGrid(data) else { return nil }
        return colorize(magnitudes: data.magnitudes, width: data.frames, height: data.bins,
                        intensity: intensity)
    }

    /// Build the image at every time resolution the timeline might need: level
    /// 0 is `make(from:)`, level k averages 2^k adjacent columns. Levels stop
    /// at `maxLevels` or when a level would be narrower than two columns.
    public static func makePyramid(
        from data: SpectrogramData, intensity: Float = 1.0, maxLevels: Int = 8
    ) -> SpectrogramImagePyramid? {
        guard hasGrid(data) else { return nil }
        let bins = data.bins
        var levels: [CGImage] = []
        var mags = Array(data.magnitudes.prefix(data.frames * bins))
        var width = data.frames
        while levels.count < maxLevels {
            guard let img = colorize(magnitudes: mags, width: width, height: bins,
                                     intensity: intensity) else { break }
            levels.append(img)
            let half = width / 2
            if half < 2 { break }
            mags = halveColumns(mags, width: width, height: bins)
            width = half
        }
        return levels.isEmpty ? nil : SpectrogramImagePyramid(levels: levels)
    }

    /// Whether `data` holds the `frames × bins` grid it claims. The counts
    /// come from a project file, and their product overflowed — a trap —
    /// for two values near 2^32 (security review 2026-12-02, L-1).
    static func hasGrid(_ data: SpectrogramData) -> Bool {
        guard data.frames > 0, data.bins > 0 else { return false }
        let (cells, overflow) = data.frames.multipliedReportingOverflow(by: data.bins)
        return !overflow && data.magnitudes.count >= cells
    }

    /// Box-filter pairs of adjacent columns (column-major `x * height + bin`);
    /// a trailing odd column is dropped.
    public static func halveColumns(_ mags: [UInt8], width: Int, height: Int) -> [UInt8] {
        let outWidth = width / 2
        var out = [UInt8](repeating: 0, count: outWidth * height)
        mags.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for x in 0..<outWidth {
                    let a = (2 * x) * height, b = (2 * x + 1) * height, o = x * height
                    for bin in 0..<height {
                        dst[o + bin] = UInt8((Int(src[a + bin]) + Int(src[b + bin]) + 1) / 2)
                    }
                }
            }
        }
        return out
    }

    /// Colour one column-major magnitude grid into a premultiplied RGBA image.
    private static func colorize(
        magnitudes: [UInt8], width: Int, height: Int, intensity: Float
    ) -> CGImage? {
        let lut = colormapLUT()   // 256 × (r,g,b) in 0…1
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)

        pixels.withUnsafeMutableBufferPointer { buf in
            for row in 0..<height {
                // Top row (row 0) = highest frequency = highest bin index.
                let bin = height - 1 - row
                let rowBase = row * bytesPerRow
                for x in 0..<width {
                    let v = magnitudes[x * height + bin]                 // 0…255
                    let vf = Float(v) / 255.0
                    // Quiet → transparent; emphasise energy with a mild gamma.
                    let alpha = min(1.0, powf(vf, 0.85) * intensity)
                    let c = lut[Int(v)]
                    let o = rowBase + x * bytesPerPixel
                    // Premultiplied RGBA.
                    buf[o]     = UInt8(c.0 * alpha * 255.0)
                    buf[o + 1] = UInt8(c.1 * alpha * 255.0)
                    buf[o + 2] = UInt8(c.2 * alpha * 255.0)
                    buf[o + 3] = UInt8(alpha * 255.0)
                }
            }
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: colorSpace, bitmapInfo: bitmapInfo.rawValue) else { return nil }
        pixels.withUnsafeMutableBytes { raw in
            ctx.data?.copyMemory(from: raw.baseAddress!, byteCount: raw.count)
        }
        return ctx.makeImage()
    }

    // MARK: Colormap

    /// 256-entry RGB lookup table interpolated from RX-style control points.
    private static func colormapLUT() -> [(Float, Float, Float)] {
        // (position, r, g, b) with components in 0…1.
        let stops: [(Float, Float, Float, Float)] = [
            (0.00, 0.00, 0.00, 0.00),
            (0.15, 0.04, 0.02, 0.16),
            (0.35, 0.24, 0.04, 0.43),
            (0.55, 0.63, 0.08, 0.51),
            (0.75, 0.90, 0.35, 0.16),
            (0.90, 0.98, 0.78, 0.24),
            (1.00, 1.00, 1.00, 0.90),
        ]
        var lut = [(Float, Float, Float)](repeating: (0, 0, 0), count: 256)
        for i in 0..<256 {
            let t = Float(i) / 255.0
            var lo = stops[0], hi = stops[stops.count - 1]
            for s in 0..<(stops.count - 1) where t >= stops[s].0 && t <= stops[s + 1].0 {
                lo = stops[s]; hi = stops[s + 1]; break
            }
            let span = max(1e-6, hi.0 - lo.0)
            let f = (t - lo.0) / span
            lut[i] = (lo.1 + (hi.1 - lo.1) * f,
                      lo.2 + (hi.2 - lo.2) * f,
                      lo.3 + (hi.3 - lo.3) * f)
        }
        return lut
    }
}

/// The spectrogram image at halving time resolutions. `levels[k]` is
/// `levels[0]` with every 2^k adjacent columns averaged into one.
public struct SpectrogramImagePyramid {
    public let levels: [CGImage]

    public init(levels: [CGImage]) {
        precondition(!levels.isEmpty, "a pyramid needs at least its base level")
        self.levels = levels
    }

    /// Full-resolution image (one column per analysis frame).
    public var base: CGImage { levels[0] }

    /// The level to draw when `columnsPerPixel` analysis columns land on one
    /// device pixel, and how many analysis columns each of its columns spans.
    /// Picks the finest level that still has at most ~one column per pixel,
    /// so the drawing context interpolates rather than decimates.
    public func level(forColumnsPerPixel columnsPerPixel: Double) -> (image: CGImage, columnsPerImageColumn: Int) {
        guard columnsPerPixel.isFinite, columnsPerPixel > 1 else { return (levels[0], 1) }
        let k = min(levels.count - 1, Int(log2(columnsPerPixel).rounded(.down)))
        return (levels[k], 1 << k)
    }
}
