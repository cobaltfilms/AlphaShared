import XCTest
@testable import AlphaSubScopes

/// A scope is only useful if it is TRUE, and "looks about right" is not a test.
/// Each of these feeds a picture whose correct trace is known from first
/// principles — a ramp, a flat field, a primary — and checks the instrument
/// against it.
final class ScopeRasterTests: XCTestCase {

    /// A grid of `columns` x `rows` built from a generator, so a test can say
    /// what picture it is measuring.
    private func grid(columns: Int, rows: Int,
                      _ pixel: (Int, Int) -> (Float, Float, Float)) -> ScopeSampleGrid {
        var samples = [Float](repeating: 0, count: columns * rows * 3)
        var peak: (Float, Float, Float) = (0, 0, 0)
        var o = 0
        for y in 0..<rows {
            for x in 0..<columns {
                let (r, g, b) = pixel(x, y)
                samples[o] = r; samples[o + 1] = g; samples[o + 2] = b; o += 3
                peak = (max(peak.0, r), max(peak.1, g), max(peak.2, b))
            }
        }
        return ScopeSampleGrid(samples: samples, columns: columns, rows: rows, peak: peak)
    }

    // MARK: Luma

    func testLumaUsesRec709Weights() {
        let white = grid(columns: 1, rows: 1) { _, _ in (1, 1, 1) }
        XCTAssertEqual(white.luma(at: 0), 1, accuracy: 1e-5)

        let green = grid(columns: 1, rows: 1) { _, _ in (0, 1, 0) }
        XCTAssertEqual(green.luma(at: 0), 0.7152, accuracy: 1e-5)

        let blue = grid(columns: 1, rows: 1) { _, _ in (0, 0, 1) }
        XCTAssertEqual(blue.luma(at: 0), 0.0722, accuracy: 1e-5)
    }

    // MARK: Waveform

    /// A vertical black-to-white ramp is FLAT on a waveform: every column
    /// contains the same distribution of levels, so the trace fills the
    /// graticule evenly from bottom to top. Getting the axes swapped — the
    /// most likely mistake — turns this into a diagonal.
    func testVerticalRampFillsEveryColumnEvenly() {
        let g = grid(columns: 64, rows: 64) { _, y in
            let v = Float(y) / 63
            return (v, v, v)
        }
        let raster = ScopeWaveform.raster(from: g, mode: .luma, width: 64, height: 64)[0]
        for x in 0..<raster.width {
            var hits = 0
            for y in 0..<raster.height where raster[x, y] > 0 { hits += 1 }
            XCTAssertGreaterThan(hits, 50, "column \(x) should be lit top to bottom")
        }
    }

    /// A horizontal ramp is a DIAGONAL: black at the left column, white at the
    /// right. And a waveform reads with 0 at the BOTTOM, so the left column's
    /// energy is at the bottom of the raster and a raster stores row 0 at the
    /// top — the flip that is easy to get backwards.
    func testHorizontalRampReadsAsADiagonalWithZeroAtTheBottom() {
        let g = grid(columns: 64, rows: 8) { x, _ in
            let v = Float(x) / 63
            return (v, v, v)
        }
        let raster = ScopeWaveform.raster(from: g, mode: .luma, width: 64, height: 64)[0]

        func litRow(_ x: Int) -> Int? {
            (0..<raster.height).first { raster[x, $0] > 0 }
        }
        XCTAssertEqual(litRow(0), raster.height - 1, "black sits on the bottom line")
        XCTAssertEqual(litRow(raster.width - 1), 0, "white sits on the top line")
        // Monotonic in between: brighter to the right means higher up.
        var previous = raster.height
        for x in 0..<raster.width {
            guard let row = litRow(x) else { return XCTFail("column \(x) is dark") }
            XCTAssertLessThanOrEqual(row, previous)
            previous = row
        }
    }

    func testParadeSplitsTheWidthIntoThreePanels() {
        let g = grid(columns: 32, rows: 32) { _, _ in (1, 0.5, 0) }
        let parade = ScopeWaveform.raster(from: g, mode: .parade, width: 300, height: 64)
        XCTAssertEqual(parade.count, 3)
        for raster in parade { XCTAssertEqual(raster.width, 100) }

        // Red at the top of its panel, green halfway, blue on the floor.
        func onlyLitRow(_ raster: ScopeRaster) -> Int? {
            (0..<raster.height).first { raster[0, $0] > 0 }
        }
        XCTAssertEqual(onlyLitRow(parade[0]), 0)
        XCTAssertEqual(onlyLitRow(parade[2]), 63)
        let green = onlyLitRow(parade[1]) ?? -1
        XCTAssertEqual(green, 32, accuracy: 1, "0.5 lands halfway up")
    }

    func testOverlayKeepsTheFullWidth() {
        let g = grid(columns: 32, rows: 32) { _, _ in (1, 0.5, 0) }
        let overlay = ScopeWaveform.raster(from: g, mode: .rgbOverlay, width: 300, height: 64)
        XCTAssertEqual(overlay.count, 3)
        for raster in overlay { XCTAssertEqual(raster.width, 300) }
    }

    // MARK: Vectorscope

    /// Neutral has no chroma at all, so every grey — black, mid, white —
    /// lands on the same point at the centre. A vectorscope that spreads
    /// greys is measuring luma by mistake.
    func testNeutralsCollapseToTheCentre() {
        for level in [Float(0), 0.18, 0.5, 1.0] {
            let c = ScopeVectorscope.chroma(r: level, g: level, b: level)
            XCTAssertEqual(c.cb, 0, accuracy: 1e-6, "grey \(level)")
            XCTAssertEqual(c.cr, 0, accuracy: 1e-6, "grey \(level)")
        }

        let g = grid(columns: 8, rows: 8) { x, _ in
            let v = Float(x) / 7
            return (v, v, v)
        }
        let raster = ScopeVectorscope.raster(from: g, size: 65)
        XCTAssertEqual(raster[32, 32], 1, accuracy: 1e-5, "all of it is at the centre")
        var lit = 0
        for y in 0..<65 { for x in 0..<65 where raster[x, y] > 0 { lit += 1 } }
        XCTAssertEqual(lit, 1)
    }

    /// The six 75% bar targets have to sit where a vectorscope's graticule
    /// says: red up-and-right of centre, cyan diametrically opposite it, and
    /// each complementary pair mirrored through the middle.
    func testColourTargetsAreOppositeTheirComplements() {
        let targets = ScopeVectorscope.targets()
        XCTAssertEqual(targets.count, 6)
        let byName = Dictionary(uniqueKeysWithValues: targets.map { ($0.name, ($0.x, $0.y)) })

        for (a, b) in [("R", "Cy"), ("G", "Mg"), ("B", "Yl")] {
            guard let first = byName[a], let second = byName[b] else { return XCTFail("missing \(a)/\(b)") }
            XCTAssertEqual(first.0 - 0.5, -(second.0 - 0.5), accuracy: 1e-5, "\(a)/\(b) x")
            XCTAssertEqual(first.1 - 0.5, -(second.1 - 0.5), accuracy: 1e-5, "\(a)/\(b) y")
        }

        // Red is above and to the right of centre (positive Cr, positive Cb
        // is wrong for red — red is +Cr, -Cb).
        guard let red = byName["R"] else { return XCTFail("no red target") }
        XCTAssertLessThan(red.0, 0.5, "red is negative Cb")
        XCTAssertLessThan(red.1, 0.5, "red is positive Cr, which is UP")
    }

    // MARK: Histogram

    func testHistogramPutsAFlatFieldInOneBin() {
        let g = grid(columns: 16, rows: 16) { _, _ in (0.5, 0.5, 0.5) }
        let bins = ScopeHistogram.channels(from: g, bins: 256)
        XCTAssertEqual(bins.count, 3)
        for channel in bins {
            let occupied = channel.enumerated().filter { $0.element > 0 }
            XCTAssertEqual(occupied.count, 1)
            XCTAssertEqual(occupied[0].offset, 128, accuracy: 1)
            XCTAssertEqual(occupied[0].element, 1, accuracy: 1e-6, "normalised to its own peak")
        }
    }

    func testClippedHighlightsShowAtTheTopBin() {
        let g = grid(columns: 16, rows: 16) { x, _ in
            x < 8 ? (0.2, 0.2, 0.2) : (1.0, 1.0, 1.0)
        }
        let bins = ScopeHistogram.channels(from: g, bins: 256)
        XCTAssertGreaterThan(bins[0][255], 0, "the clipped half must reach the last bin")
        XCTAssertEqual(g.peak.r, 1, accuracy: 1e-6)
    }

    // MARK: Trace brightness

    /// Letterbox bars must not dim the picture's trace. Scaled to the busiest
    /// cell — which the bars own — the same picture came out several times
    /// darker with bars than without.
    func testLetterboxBarsDoNotDimTheTrace() {
        func brightnessOfThePicture(bars: Bool) -> Float {
            let g = grid(columns: 64, rows: 64) { x, y in
                if bars, y < 16 || y >= 48 { return (0, 0, 0) }
                let v = 0.3 + 0.4 * Float(x % 8) / 7
                return (v, v, v)
            }
            let raster = ScopeWaveform.raster(from: g, mode: .luma, width: 64, height: 64)[0]
            // The brightest cell above the floor, i.e. of the picture itself.
            var best: Float = 0
            for x in 0..<64 { for y in 0..<60 { best = max(best, raster[x, y]) } }
            return best
        }
        let plain = brightnessOfThePicture(bars: false)
        let boxed = brightnessOfThePicture(bars: true)
        XCTAssertGreaterThan(boxed, 0.5 * plain, "half the rows of picture is not a tenth of the brightness")
        XCTAssertGreaterThan(boxed, 0.2, "and the picture is plainly visible")
    }

    /// A waveform wider than its grid has no empty columns: the overlay and
    /// the luma trace are drawn full width and were a comb.
    func testAWaveformWiderThanItsGridHasNoEmptyColumns() {
        let g = grid(columns: 50, rows: 40) { _, _ in (0.5, 0.5, 0.5) }
        for mode in [ScopeWaveform.Mode.luma, .rgbOverlay] {
            let raster = ScopeWaveform.raster(from: g, mode: mode, width: 128, height: 64)[0]
            for x in 0..<raster.width {
                XCTAssertTrue((0..<raster.height).contains { raster[x, $0] > 0 }, "\(mode) column \(x) is empty")
            }
        }
    }

    func testGainBrightensAndNeverExceedsOne() {
        let g = grid(columns: 64, rows: 64) { _, y in
            let v = Float(y) / 63
            return (v, v, v)
        }
        func level(_ gain: Float) -> Float {
            ScopeWaveform.raster(from: g, mode: .luma, width: 64, height: 64, gain: gain)[0][10, 30]
        }
        XCTAssertGreaterThan(level(1.5), level(0.4))
        XCTAssertGreaterThan(level(8), level(1.5))
        XCTAssertLessThanOrEqual(level(1000), 1)
        XCTAssertGreaterThan(level(0.4), 0, "one hit is never nothing")
    }

    func testTheConfigurationSurvivesPreferencesAndOlderBuilds() throws {
        var configuration = ScopeMonitor.Configuration()
        configuration.traceBrightness = 1.5
        configuration.zoomsVectorscope = true
        configuration.waveformScale = .codeValue12
        let restored = try XCTUnwrap(ScopeMonitor.Configuration(encoded: configuration.encoded))
        XCTAssertEqual(restored, configuration)
        // What a build without the new settings would have written.
        let old = try XCTUnwrap(ScopeMonitor.Configuration(encoded: #"{"showsWaveform":true,"waveformMode":"luma"}"#))
        XCTAssertEqual(old.waveformMode, .luma)
        XCTAssertEqual(old.traceBrightness, 0)
        XCTAssertNil(ScopeMonitor.Configuration(encoded: ""))
        XCTAssertEqual(ScopeMonitor.Configuration().traceGain, ScopeWaveform.defaultGain)
    }

    // MARK: Rendering

    func testTheParadeImageIsThreePanelsWide() {
        let g = grid(columns: 32, rows: 32) { _, _ in (1, 0.5, 0) }
        let parade = ScopeWaveform.raster(from: g, mode: .parade, width: 300, height: 64)
        let image = ScopeImage.image(rasters: parade,
                                     tints: ScopeImage.channelTints,
                                     sideBySide: true)
        XCTAssertEqual(image?.width, 300)
        XCTAssertEqual(image?.height, 64)
    }

    func testAnEmptyGridProducesNoTrace() {
        let empty = ScopeSampleGrid()
        XCTAssertTrue(ScopeWaveform.raster(from: empty, mode: .luma, width: 64, height: 64).isEmpty)
        let vector = ScopeVectorscope.raster(from: empty, size: 33)
        XCTAssertEqual(vector.values.max(), 0)
    }
}
