import XCTest
import CoreVideo
@testable import AlphaSubScopes

/// Reading pixels out of a CVPixelBuffer, which is where a scope silently
/// lies: BGRA and RGBA differ by one swap, and a scope with red and blue
/// exchanged looks entirely plausible until somebody trusts it.
final class ScopeSamplerTests: XCTestCase {

    private func makeBuffer(format: OSType, width: Int, height: Int,
                            fill: (UnsafeMutableRawPointer, Int) -> Void) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, format,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary,
                            &buffer)
        guard let buffer else { fatalError("could not allocate a test buffer") }
        CVPixelBufferLockBaseAddress(buffer, [])
        fill(CVPixelBufferGetBaseAddress(buffer)!, CVPixelBufferGetBytesPerRow(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    /// A pure red frame must read as red. The bytes in memory are B, G, R, A,
    /// so "red" is byte 2 — reading byte 0 would report blue and every scope
    /// downstream would agree with it.
    func testBGRAChannelOrder() {
        let buffer = makeBuffer(format: kCVPixelFormatType_32BGRA, width: 64, height: 64) { base, stride in
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<64 {
                for x in 0..<64 {
                    let o = y * stride + x * 4
                    bytes[o] = 0; bytes[o + 1] = 0; bytes[o + 2] = 255; bytes[o + 3] = 255
                }
            }
        }
        let grid = ScopeSampler.sample(buffer)
        XCTAssertGreaterThan(grid.count, 0)
        let (r, g, b) = grid.rgb(at: 0)
        XCTAssertEqual(r, 1, accuracy: 1e-5)
        XCTAssertEqual(g, 0, accuracy: 1e-5)
        XCTAssertEqual(b, 0, accuracy: 1e-5)
        XCTAssertEqual(grid.peak.r, 1, accuracy: 1e-5)
        XCTAssertEqual(grid.peak.b, 0, accuracy: 1e-5)
    }

    /// The wide path is R, G, B, A — the opposite order, at 16 bits.
    func testWideChannelOrderAndScaling() {
        let buffer = makeBuffer(format: kCVPixelFormatType_64RGBALE, width: 32, height: 32) { base, stride in
            for y in 0..<32 {
                let line = base.advanced(by: y * stride).assumingMemoryBound(to: UInt16.self)
                for x in 0..<32 {
                    let o = x * 4
                    line[o] = 65535; line[o + 1] = 32768; line[o + 2] = 0; line[o + 3] = 65535
                }
            }
        }
        let grid = ScopeSampler.sample(buffer)
        let (r, g, b) = grid.rgb(at: 0)
        XCTAssertEqual(r, 1, accuracy: 1e-4)
        XCTAssertEqual(g, 0.5, accuracy: 1e-3)
        XCTAssertEqual(b, 0, accuracy: 1e-5)
    }

    /// The budget holds the cost flat: a 4K frame must not cost sixteen times
    /// what a 1080 one does.
    func testSubsamplingHoldsTheCostFlat() {
        func gridSize(width: Int, height: Int) -> Int {
            let buffer = makeBuffer(format: kCVPixelFormatType_32BGRA,
                                    width: width, height: height) { base, stride in
                memset(base, 0, stride * height)
            }
            return ScopeSampler.sample(buffer).count
        }
        let hd = gridSize(width: 1920, height: 1080)
        let uhd = gridSize(width: 3840, height: 2160)
        XCTAssertLessThanOrEqual(hd, ScopeSampler.defaultBudget * 2)
        XCTAssertLessThanOrEqual(uhd, ScopeSampler.defaultBudget * 2)
        XCTAssertLessThan(Double(uhd), Double(hd) * 1.6,
                          "four times the pixels must not be four times the work")
    }

    /// A format the sampler cannot walk has to come back EMPTY rather than as
    /// a confident wrong reading.
    func testAnUnsupportedFormatIsRefusedRatherThanMisread() {
        let buffer = makeBuffer(format: kCVPixelFormatType_32ARGB, width: 16, height: 16) { base, stride in
            memset(base, 200, stride * 16)
        }
        XCTAssertFalse(ScopeSampler.canSample(buffer))
        XCTAssertEqual(ScopeSampler.sample(buffer).count, 0)

        let good = makeBuffer(format: kCVPixelFormatType_32BGRA, width: 16, height: 16) { base, stride in
            memset(base, 0, stride * 16)
        }
        XCTAssertTrue(ScopeSampler.canSample(good))
    }

    /// A frame with one clipped pixel among two million: the trace may miss
    /// it, and the peak readout must not.
    func testThePeakSeesWhatItSampled() {
        let buffer = makeBuffer(format: kCVPixelFormatType_32BGRA, width: 64, height: 64) { base, stride in
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            memset(base, 0, stride * 64)
            for y in 0..<64 {
                for x in 0..<64 where x == 0 {
                    let o = y * stride + x * 4
                    bytes[o + 1] = 255; bytes[o + 3] = 255
                }
            }
        }
        let grid = ScopeSampler.sample(buffer)
        XCTAssertEqual(grid.peak.g, 1, accuracy: 1e-5)
        XCTAssertEqual(grid.peak.r, 0, accuracy: 1e-5)
    }

    /// The luma readout is the brightest PIXEL, not the luma of the three
    /// channel peaks: a pure red, a pure green and a pure blue pixel peak at
    /// 1, 1, 1 between them, and the brightest of them is green at 0.7152.
    func testThePeakLumaIsOfOnePixelNotOfTheChannelPeaks() {
        let buffer = makeBuffer(format: kCVPixelFormatType_32BGRA, width: 3, height: 1) { base, _ in
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let pixels: [[UInt8]] = [[0, 0, 255, 255], [0, 255, 0, 255], [255, 0, 0, 255]]   // B, G, R, A
            for (x, pixel) in pixels.enumerated() {
                for (c, value) in pixel.enumerated() { bytes[x * 4 + c] = value }
            }
        }
        let grid = ScopeSampler.sample(buffer)
        XCTAssertEqual(grid.peak.r, 1, accuracy: 1e-5)
        XCTAssertEqual(grid.peak.g, 1, accuracy: 1e-5)
        XCTAssertEqual(grid.peak.b, 1, accuracy: 1e-5)
        XCTAssertEqual(grid.peakLuma, 0.7152, accuracy: 1e-4)
    }

    /// A grid built by hand measures its own luma peak; white is 1.
    func testAGridBuiltFromSamplesMeasuresItsLumaPeak() {
        let grid = ScopeSampleGrid(samples: [0.2, 0.2, 0.2, 1, 1, 1, 0, 0, 1], columns: 3, rows: 1,
                                   peak: (1, 1, 1))
        XCTAssertEqual(grid.peakLuma, 1, accuracy: 1e-5)
        XCTAssertEqual(ScopeSampleGrid().peakLuma, 0)
        XCTAssertEqual(ScopeSampleGrid(samples: [1, 1, 1], columns: 1, rows: 1, peakLuma: 0.25).peakLuma, 0.25)
    }
}
