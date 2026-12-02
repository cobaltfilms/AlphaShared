import Foundation
import CoreGraphics

// MARK: - Raster to image
//
// One 8-bit RGBA bitmap per scope, built on whatever thread produced the
// raster. Drawing the trace as an IMAGE rather than as thousands of SwiftUI
// shapes is the difference between a scope that runs at frame rate and one
// that does not: a 512-column waveform is 512 x 256 cells, and no shape-based
// renderer survives that sixty times a second.

public enum ScopeImage {

    /// Tints for the parade, in R, G, B order: the primaries, lifted enough
    /// to stay legible on a dark panel — pure blue on near-black is the
    /// dimmest thing a display can show.
    public static let channelTints: [(r: Double, g: Double, b: Double)] = [
        (1.0, 0.23, 0.19),
        (0.19, 0.88, 0.38),
        (0.24, 0.48, 1.0),
    ]

    /// Tints for the overlay, where the three traces share one graticule.
    /// Nearly pure, so that where all three coincide the sum is white and
    /// where two do it is their secondary — which is the whole reading of an
    /// overlay: white is neutral, a tinge is a cast.
    public static let overlayTints: [(r: Double, g: Double, b: Double)] = [
        (1.0, 0.12, 0.12),
        (0.12, 1.0, 0.12),
        (0.12, 0.12, 1.0),
    ]

    /// The single luma trace: white with a breath of green, brighter than the
    /// old phosphor green for the same count.
    public static let lumaTint: (r: Double, g: Double, b: Double) = (0.85, 1.0, 0.88)

    /// Renders a vectorscope trace in the picture's own colours. Each cell is
    /// its mean colour, pulled towards full brightness (hue and saturation
    /// kept, so a dark blue is still seen) and mixed a little towards white
    /// so the near-neutral core is not a grey nobody can see.
    public static func image(colourRaster raster: ScopeVectorscope.ColourRaster) -> CGImage? {
        let width = raster.intensity.width, height = raster.intensity.height
        guard width > 0, height > 0, raster.colour.count == width * height * 3 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for cell in 0..<(width * height) {
            let v = Double(min(1, raster.intensity.values[cell]))
            if v <= 0 { continue }
            var r = Double(raster.colour[cell * 3])
            var g = Double(raster.colour[cell * 3 + 1])
            var b = Double(raster.colour[cell * 3 + 2])
            let top = max(r, g, b, 0.0001)
            r /= top; g /= top; b /= top
            let white = 0.28
            r = r * (1 - white) + white; g = g * (1 - white) + white; b = b * (1 - white) + white
            pixels[cell * 4] = saturate(v * r * 255)
            pixels[cell * 4 + 1] = saturate(v * g * 255)
            pixels[cell * 4 + 2] = saturate(v * b * 255)
            pixels[cell * 4 + 3] = 255
        }
        return bitmap(pixels: pixels, width: width, height: height)
    }

    /// Renders one or more rasters into a single image, additively, each in
    /// its own tint. Additive is right for a scope: where two channels land on
    /// the same cell the trace goes white, which is exactly the reading a
    /// colourist wants (that part of the picture is neutral).
    public static func image(rasters: [ScopeRaster],
                             tints: [(r: Double, g: Double, b: Double)],
                             sideBySide: Bool) -> CGImage? {
        guard let first = rasters.first else { return nil }
        let panelWidth = first.width
        let height = first.height
        let width = sideBySide ? panelWidth * rasters.count : panelWidth
        guard width > 0, height > 0 else { return nil }

        // Summed in floating point and clamped ONCE. Clamping each trace into
        // 8 bits as it was added made the result depend on the order the
        // channels were drawn in.
        var sums = [Float](repeating: 0, count: width * height * 3)
        var lit = [Bool](repeating: false, count: width * height)
        for (slot, raster) in rasters.enumerated() {
            let tint = tints[min(slot, tints.count - 1)]
            let xOffset = sideBySide ? slot * panelWidth : 0
            for y in 0..<height {
                let rowBase = y * width
                for x in 0..<raster.width {
                    let value = raster[x, y]
                    if value <= 0 { continue }
                    let v = min(1, value)
                    let cell = rowBase + xOffset + x
                    sums[cell * 3] += v * Float(tint.r)
                    sums[cell * 3 + 1] += v * Float(tint.g)
                    sums[cell * 3 + 2] += v * Float(tint.b)
                    lit[cell] = true
                }
            }
        }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for cell in 0..<(width * height) where lit[cell] {
            pixels[cell * 4] = saturate(Double(sums[cell * 3]) * 255)
            pixels[cell * 4 + 1] = saturate(Double(sums[cell * 3 + 1]) * 255)
            pixels[cell * 4 + 2] = saturate(Double(sums[cell * 3 + 2]) * 255)
            pixels[cell * 4 + 3] = 255
        }
        return bitmap(pixels: pixels, width: width, height: height)
    }

    @inline(__always)
    private static func saturate(_ value: Double) -> UInt8 {
        UInt8(max(0, min(255, value)))
    }

    private static func bitmap(pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        // CFData COPIES, and that is the point: a provider built over the
        // local array's storage outlives the array, and the image then reads
        // freed memory — intermittently, and only under load, which is the
        // worst way for this to show up.
        guard let data = CFDataCreate(nil, pixels, pixels.count),
              let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: width, height: height,
                       bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil,
                       shouldInterpolate: true,
                       intent: .defaultIntent)
    }
}
