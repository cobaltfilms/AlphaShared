import Foundation

// MARK: - The instruments
//
// Each scope is a 2D count over the sample grid, normalised to 0…1 so the
// renderer can be shared. Keeping them as plain arrays — rather than drawing
// straight into a context — is what makes them testable: a waveform of a known
// ramp has a known shape, and that assertion is worth more than a screenshot.

/// A monochrome intensity map, origin top-left, row-major.
public struct ScopeRaster: Sendable {
    public let width: Int
    public let height: Int
    public private(set) var values: [Float]

    public init(width: Int, height: Int) {
        self.width = max(1, width)
        self.height = max(1, height)
        self.values = [Float](repeating: 0, count: self.width * self.height)
    }

    @inline(__always)
    public subscript(x: Int, y: Int) -> Float {
        get { values[y * width + x] }
        set { values[y * width + x] = newValue }
    }

    @inline(__always)
    mutating func add(x: Int, y: Int, _ amount: Float = 1) {
        guard x >= 0, x < width, y >= 0, y < height else { return }
        values[y * width + x] += amount
    }

    /// Turns hit counts into trace brightness: `1 − exp(−gain · count / expected)`.
    ///
    /// `expected` is how many hits a cell gets from an ordinary picture, so
    /// brightness is a property of the picture's density at that level and of
    /// the gain the operator chose — and of nothing else. A single hit is
    /// visible, a busy cell saturates smoothly towards 1, and nothing is ever
    /// divided by the frame's busiest cell.
    ///
    /// That division is what this replaces (`normalise`). Letterbox bars put
    /// several hundred hits in one cell of every column; scaled to that, the
    /// picture itself landed at a few percent and the scope looked dim — and
    /// it pumped, because the busiest cell changes with every cut.
    public mutating func expose(gain: Float, expected: Float) {
        let k = max(0, gain) / max(expected, .leastNormalMagnitude)
        // The saturating curve, then a lift of its low end: one stray hit —
        // a specular highlight, the edge of a title — is exactly what a scope
        // is watched for, and on the curve alone it is two percent grey.
        for i in values.indices where values[i] > 0 {
            values[i] = powf(1 - expf(-k * values[i]), 0.6)
        }
    }

    /// Adds a fraction of each cell's neighbourhood to it — a cheap bloom, in
    /// the count domain so it brightens with the trace. One pixel of spread is
    /// what stops a thin trace reading as loose dots when the raster is
    /// stretched to the panel.
    public mutating func soften(amount: Float = 0.35) {
        guard amount > 0, width > 2, height > 2 else { return }
        var horizontal = [Float](repeating: 0, count: values.count)
        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                let left = values[row + max(0, x - 1)]
                let right = values[row + min(width - 1, x + 1)]
                horizontal[row + x] = (left + values[row + x] + right) / 3
            }
        }
        for y in 0..<height {
            let above = max(0, y - 1) * width, here = y * width, below = min(height - 1, y + 1) * width
            for x in 0..<width {
                let blurred = (horizontal[above + x] + horizontal[here + x] + horizontal[below + x]) / 3
                values[here + x] += amount * blurred
            }
        }
    }

    /// Scales so the busiest cell is 1. Kept for callers that want a relative
    /// picture of one raster; the instruments use `expose`, because this makes
    /// brightness depend on the single busiest cell of the frame.
    public mutating func normalise(gamma: Float = 0.45) {
        guard let peak = values.max(), peak > 0 else { return }
        let inverse = 1 / peak
        for i in values.indices {
            values[i] = powf(values[i] * inverse, gamma)
        }
    }
}

// MARK: - Waveform monitor

public enum ScopeWaveform {

    /// Which trace a waveform draws.
    public enum Mode: String, Sendable, CaseIterable, Codable {
        /// Rec. 709 luma, the classic single green trace.
        case luma
        /// R, G and B overlaid in one graticule.
        case rgbOverlay
        /// R, G and B side by side — the RGB parade.
        case parade
    }

    /// Builds the trace. `height` rows span 0…1 signal with 0 at the BOTTOM,
    /// which is how a waveform monitor reads and the opposite of how a raster
    /// is stored, so the flip happens here once.
    /// The trace gain an untouched scope uses. Chosen on real pictures: at
    /// this value a lone sample is faint but present and a dense band is
    /// bright without burning out.
    public static let defaultGain: Float = 1.5

    public static func raster(from grid: ScopeSampleGrid,
                              mode: Mode,
                              width: Int,
                              height: Int,
                              gain: Float = ScopeWaveform.defaultGain,
                              softened: Bool = false) -> [ScopeRaster] {
        guard grid.count > 0 else { return [] }
        let channels: [Int]
        switch mode {
        case .luma: channels = [-1]
        case .rgbOverlay, .parade: channels = [0, 1, 2]
        }
        // A parade divides the horizontal space between its three panels; an
        // overlay gives all three the full width.
        let panelWidth = mode == .parade ? max(1, width / 3) : width

        var rasters = channels.map { _ in ScopeRaster(width: panelWidth, height: height) }
        let lastRow = height - 1
        let lastColumn = panelWidth - 1

        // A full-width waveform is wider than the grid it is drawn from, so
        // each picture column covers more than one raster column. Dropped on a
        // single one, every sixth raster column stayed empty and the trace was
        // a comb — dimmer, and striped — which is how the overlay and the
        // luma trace looked beside the parade. Spread evenly over the raster
        // columns it covers, the trace is continuous at any width.
        let spread = panelWidth > grid.columns
        let columnScale = Float(panelWidth) / Float(max(1, grid.columns))
        for row in 0..<grid.rows {
            for column in 0..<grid.columns {
                let index = row * grid.columns + column
                let position = grid.columns > 1
                    ? Float(column) * Float(lastColumn) / Float(grid.columns - 1)
                    : 0
                let x = spread ? min(lastColumn, Int(Float(column) * columnScale)) : Int(position.rounded())
                let end = spread
                    ? min(panelWidth, max(x + 1, Int(Float(column + 1) * columnScale)))
                    : x + 1
                let share = 1 / Float(end - x)
                for (slot, channel) in channels.enumerated() {
                    let value: Float
                    if channel < 0 {
                        value = grid.luma(at: index)
                    } else {
                        let rgb = grid.rgb(at: index)
                        value = channel == 0 ? rgb.0 : (channel == 1 ? rgb.1 : rgb.2)
                    }
                    let clamped = max(0, min(1, value))
                    let y = lastRow - Int((clamped * Float(lastRow)).rounded())
                    for target in x..<end { rasters[slot].add(x: target, y: y, share) }
                }
            }
        }
        // A sixteenth of one column's samples: a level a sixteenth of the
        // picture's height sits at is already a solid line.
        let perColumn = Float(grid.rows) * Float(grid.columns) / Float(panelWidth)
        for i in rasters.indices {
            // Softening spreads a trace one cell each way, so it is the
            // display's choice: a measurement asks for the trace where it is.
            if softened { rasters[i].soften() }
            rasters[i].expose(gain: gain, expected: max(1, perColumn / 16))
        }
        return rasters
    }
}

// MARK: - Vectorscope

public enum ScopeVectorscope {

    /// Rec. 709 colour-difference coordinates of one RGB triple, each in
    /// -0.5…0.5.
    @inline(__always)
    public static func chroma(r: Float, g: Float, b: Float) -> (cb: Float, cr: Float) {
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return (cb: (b - y) / 1.8556, cr: (r - y) / 1.5748)
    }

    /// A square raster with the neutral axis at the centre. `size` is both
    /// dimensions; a vectorscope that is not square lies about hue.
    public static func raster(from grid: ScopeSampleGrid, size: Int,
                              gain: Float = ScopeWaveform.defaultGain,
                              zoom: Float = 1) -> ScopeRaster {
        colourRaster(from: grid, size: size, gain: gain, zoom: zoom).intensity
    }

    /// How much of the panel the ±0.5 chroma range spans. Red at 100 % sits at
    /// Cr = 0.5 — on the very edge — so at full scale the outer ring and the
    /// 100 % marks were cut off by the panel. The trace and the graticule
    /// both use this, so they cannot drift apart.
    public static let fit: Float = 0.86

    /// A vectorscope trace and the colour of the picture at each point of it.
    public struct ColourRaster: Sendable {
        /// Trace brightness, 0…1, after the exposure curve.
        public var intensity: ScopeRaster
        /// The mean R, G and B of the samples that landed in each cell, 0…1,
        /// three values per cell. A trace drawn in these reads as the picture:
        /// the skin of a face is a skin-coloured smear on the skin line.
        public var colour: [Float]
    }

    /// `zoom` magnifies about the neutral centre — 2 shows the inner half,
    /// where nearly all of a graded picture lives. Samples that leave the
    /// raster are dropped, not folded back in.
    public static func colourRaster(from grid: ScopeSampleGrid, size: Int,
                                    gain: Float = ScopeWaveform.defaultGain,
                                    zoom: Float = 1) -> ColourRaster {
        var raster = ScopeRaster(width: size, height: size)
        var sums = [Float](repeating: 0, count: raster.width * raster.height * 3)
        guard grid.count > 0 else { return ColourRaster(intensity: raster, colour: sums) }
        let side = raster.width
        let centre = Float(side - 1) / 2
        let scale = Float(side - 1) * fit * max(0.1, zoom)
        for index in 0..<grid.count {
            let (r, g, b) = grid.rgb(at: index)
            let c = chroma(r: r, g: g, b: b)
            // Cr upwards: a vectorscope's positive Cr is up, and a raster's
            // positive y is down.
            let x = Int((centre + c.cb * scale).rounded())
            let y = Int((centre - c.cr * scale).rounded())
            guard x >= 0, x < side, y >= 0, y < side else { continue }
            raster.add(x: x, y: y)
            let o = (y * side + x) * 3
            sums[o] += r; sums[o + 1] += g; sums[o + 2] += b
        }
        for cell in 0..<(side * side) where raster.values[cell] > 0 {
            let inverse = 1 / raster.values[cell]
            sums[cell * 3] *= inverse; sums[cell * 3 + 1] *= inverse; sums[cell * 3 + 2] *= inverse
        }
        // Eight times an even spread: the neutral core is always far above
        // that, and a saturated object a few percent of the frame is on it.
        let expected = Float(grid.count) / Float(side * side) * 8
        raster.expose(gain: gain, expected: max(0.05, expected))
        return ColourRaster(intensity: raster, colour: sums)
    }

    /// Where the skin-tone line points, as a unit vector in raster space
    /// (x right, y down). 123° anticlockwise from +Cb — between red and
    /// yellow — which is where skin of every complexion falls.
    public static let skinToneDirection: (x: Float, y: Float) = {
        let angle = Float(123) * .pi / 180
        return (cosf(angle), -sinf(angle))
    }()

    /// The six colour-bar targets, as fractions of the raster (0…1, y down),
    /// for the graticule. 75% bars, which is what a vectorscope is calibrated
    /// against.
    public static func targets(saturation: Float = 0.75) -> [(name: String, x: Float, y: Float)] {
        let bars: [(String, Float, Float, Float)] = [
            ("R", 1, 0, 0), ("Yl", 1, 1, 0), ("G", 0, 1, 0),
            ("Cy", 0, 1, 1), ("B", 0, 0, 1), ("Mg", 1, 0, 1),
        ]
        return bars.map { name, r, g, b in
            let c = chroma(r: r * saturation, g: g * saturation, b: b * saturation)
            return (name, 0.5 + c.cb * fit, 0.5 - c.cr * fit)
        }
    }
}

// MARK: - Histogram

public enum ScopeHistogram {

    /// Per-channel counts over `bins`, each normalised to its own peak so a
    /// channel that occupies a narrow range is still readable.
    public static func channels(from grid: ScopeSampleGrid, bins: Int = 256) -> [[Float]] {
        channels(from: grid, bins: bins, sharedPeak: false)
    }

    /// With `sharedPeak` the three channels are scaled by ONE number, so
    /// their heights can be compared — the reading a histogram is for. The
    /// very top bin of each channel is left out of that number: clipped
    /// highlights pile into it and would flatten everything else.
    public static func channels(from grid: ScopeSampleGrid, bins: Int, sharedPeak: Bool) -> [[Float]] {
        guard sharedPeak else { return ownPeakChannels(from: grid, bins: bins) }
        var counts = rawCounts(from: grid, bins: bins)
        guard bins > 3 else { return counts }
        let peak = counts.map { $0[1..<(bins - 1)].max() ?? 0 }.max() ?? 0
        guard peak > 0 else { return ownPeakChannels(from: grid, bins: bins) }
        for channel in 0..<3 {
            for i in 0..<bins { counts[channel][i] = min(1, counts[channel][i] / peak) }
        }
        return counts
    }

    private static func rawCounts(from grid: ScopeSampleGrid, bins: Int) -> [[Float]] {
        var counts = [[Float]](repeating: [Float](repeating: 0, count: bins), count: 3)
        guard grid.count > 0, bins > 1 else { return counts }
        let last = Float(bins - 1)
        for index in 0..<grid.count {
            let (r, g, b) = grid.rgb(at: index)
            counts[0][Int((max(0, min(1, r)) * last).rounded())] += 1
            counts[1][Int((max(0, min(1, g)) * last).rounded())] += 1
            counts[2][Int((max(0, min(1, b)) * last).rounded())] += 1
        }
        return counts
    }

    private static func ownPeakChannels(from grid: ScopeSampleGrid, bins: Int) -> [[Float]] {
        var counts = [[Float]](repeating: [Float](repeating: 0, count: bins), count: 3)
        guard grid.count > 0, bins > 1 else { return counts }
        let last = Float(bins - 1)
        for index in 0..<grid.count {
            let (r, g, b) = grid.rgb(at: index)
            counts[0][Int((max(0, min(1, r)) * last).rounded())] += 1
            counts[1][Int((max(0, min(1, g)) * last).rounded())] += 1
            counts[2][Int((max(0, min(1, b)) * last).rounded())] += 1
        }
        for channel in 0..<3 {
            if let peak = counts[channel].max(), peak > 0 {
                for i in 0..<bins { counts[channel][i] /= peak }
            }
        }
        return counts
    }
}
