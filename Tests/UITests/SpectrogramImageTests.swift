import XCTest
import CoreGraphics
import AlphaSubCore
import AlphaSubWaveform

final class SpectrogramImageTests: XCTestCase {

    private func rawBytes(of image: CGImage) -> [UInt8] {
        guard let cf = image.dataProvider?.data else { return [] }
        let length = CFDataGetLength(cf)
        var bytes = [UInt8](repeating: 0, count: length)
        CFDataGetBytes(cf, CFRange(location: 0, length: length), &bytes)
        return bytes
    }

    func testImageDimensionsMatchData() {
        let frames = 5, bins = 8
        let data = SpectrogramData(
            frames: frames, bins: bins, sampleRate: 16_000, hopSeconds: 0.02,
            minFrequency: 60, maxFrequency: 8_000,
            magnitudes: [UInt8](repeating: 128, count: frames * bins), voiceness: [])
        let img = SpectrogramImage.make(from: data)
        XCTAssertNotNil(img)
        XCTAssertEqual(img?.width, frames)
        XCTAssertEqual(img?.height, bins)
    }

    func testHighFrequencyMapsToTopRow() {
        // Only the highest frequency bin is bright. After rendering it must land
        // on the top row of the image (row 0), so low frequencies sit at the
        // bottom when drawn upright in the waveform view.
        let frames = 2, bins = 4
        var mags = [UInt8](repeating: 0, count: frames * bins)
        for f in 0..<frames { mags[f * bins + (bins - 1)] = 255 }   // highest bin
        let data = SpectrogramData(
            frames: frames, bins: bins, sampleRate: 16_000, hopSeconds: 0.02,
            minFrequency: 60, maxFrequency: 8_000, magnitudes: mags, voiceness: [])

        guard let img = SpectrogramImage.make(from: data, intensity: 1.0) else {
            return XCTFail("image not created")
        }
        let bytes = rawBytes(of: img)
        let bpr = img.bytesPerRow
        // premultipliedLast → alpha is the 4th byte of each RGBA pixel.
        func alpha(x: Int, row: Int) -> UInt8 { bytes[row * bpr + x * 4 + 3] }

        XCTAssertGreaterThan(alpha(x: 0, row: 0), 200, "top row should be bright (high freq)")
        XCTAssertEqual(alpha(x: 0, row: bins - 1), 0, "bottom row should be dark (low freq)")
    }
}

final class SpectrogramImagePyramidTests: XCTestCase {

    private func data(frames: Int, bins: Int, fill: (Int, Int) -> UInt8) -> SpectrogramData {
        var mags = [UInt8](repeating: 0, count: frames * bins)
        for f in 0..<frames { for b in 0..<bins { mags[f * bins + b] = fill(f, b) } }
        return SpectrogramData(
            frames: frames, bins: bins, sampleRate: 16_000, hopSeconds: 0.02,
            minFrequency: 60, maxFrequency: 8_000, magnitudes: mags, voiceness: [])
    }

    func testLevelsHalveInWidthDownToTwoColumns() {
        let d = data(frames: 37, bins: 4) { _, _ in 100 }
        guard let p = SpectrogramImage.makePyramid(from: d) else { return XCTFail("no pyramid") }
        XCTAssertEqual(p.levels.map(\.width), [37, 18, 9, 4, 2])
        XCTAssertTrue(p.levels.allSatisfy { $0.height == 4 })
        XCTAssertEqual(p.base.width, 37)
    }

    func testMaxLevelsCapsThePyramid() {
        let d = data(frames: 1024, bins: 2) { _, _ in 1 }
        let p = SpectrogramImage.makePyramid(from: d, maxLevels: 3)
        XCTAssertEqual(p?.levels.count, 3)
    }

    func testHalvingAveragesAdjacentColumns() {
        // Columns alternate 0 / 200 → every averaged column is 100.
        let halved = SpectrogramImage.halveColumns(
            [0, 0, 200, 200, 0, 0, 200, 200, 7, 7], width: 5, height: 2)
        XCTAssertEqual(halved, [100, 100, 100, 100])   // the odd trailing column is dropped
    }

    func testLevelSelectionMatchesColumnDensity() {
        let d = data(frames: 64, bins: 2) { _, _ in 1 }
        guard let p = SpectrogramImage.makePyramid(from: d) else { return XCTFail("no pyramid") }
        XCTAssertEqual(p.level(forColumnsPerPixel: 0.25).columnsPerImageColumn, 1)   // zoomed in
        XCTAssertEqual(p.level(forColumnsPerPixel: 1.0).columnsPerImageColumn, 1)
        XCTAssertEqual(p.level(forColumnsPerPixel: 3.9).columnsPerImageColumn, 2)
        XCTAssertEqual(p.level(forColumnsPerPixel: 4.0).columnsPerImageColumn, 4)
        XCTAssertEqual(p.level(forColumnsPerPixel: 1_000).columnsPerImageColumn,
                       1 << (p.levels.count - 1), "clamps to the coarsest level")
    }
}
