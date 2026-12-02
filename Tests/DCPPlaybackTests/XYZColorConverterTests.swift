import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import AlphaSubDCPPlayback

final class XYZColorConverterTests: XCTestCase {

    private var sampleMXF: URL? {
        let candidates = [
            PrivateFixtures.fixture("short-iop-picture.mxf").path,
            PrivateFixtures.fixture("short-smpte-picture.mxf").path,
        ]
        return candidates.map(URL.init(fileURLWithPath:))
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func testConvertsRealFrameToPixelBufferAndImage() throws {
        guard let url = sampleMXF else { throw XCTSkip("No sample DCP MXF.") }
        let decoder = GrokDecoder()
        guard decoder.isAvailable else { throw XCTSkip("grk_decompress not installed.") }

        let reader = try MXFPictureReader(url: url)
        // A mid-reel frame — well past any black leader/fade-in.
        let mid = try reader.frameCount() / 2
        let frame = try decoder.decodeToPlanar(try reader.codestream(at: mid))
        let converter = XYZColorConverter()

        // CVPixelBuffer path (display).
        let pb = try converter.pixelBuffer(from: frame)
        XCTAssertEqual(CVPixelBufferGetWidth(pb), frame.info.width)
        XCTAssertEqual(CVPixelBufferGetHeight(pb), frame.info.height)

        // CGImage path (thumbnails/tests). Don't assert a fixed brightness —
        // a legitimately dark scene is valid. Instead require real, varied
        // content: a non-trivial luma spread (not a flat/black buffer).
        let img = try converter.cgImage(from: frame)
        XCTAssertEqual(img.width, frame.info.width)
        let (mean, spread) = Self.lumaStats(img)
        XCTAssertGreaterThan(spread, 6, "converted frame has no tonal variation (flat) mean=\(mean) spread=\(spread)")
        XCTAssertLessThan(mean, 252, "converted frame is blown out (mean=\(mean))")

        // Write out for eyeballing during development (ignored by CI).
        if let dir = ProcessInfo.processInfo.environment["DCP_DUMP_DIR"] {
            let out = URL(fileURLWithPath: dir).appendingPathComponent("dcp_frame_converted.png")
            if let d = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(d, img, nil)
                CGImageDestinationFinalize(d)
            }
        }
    }

    /// Returns (mean luma, standard deviation) over a downsampled copy.
    func testGPUMatchesCPU() throws {
        guard let url = sampleMXF else { throw XCTSkip("No sample DCP MXF.") }
        let decoder = GrokDecoder()
        guard decoder.isAvailable else { throw XCTSkip("grk_decompress not installed.") }
        guard let gpu = MetalXYZConverter.shared else { throw XCTSkip("No Metal device.") }

        let reader = try MXFPictureReader(url: url)
        let frame = try decoder.decodeToPlanar(try reader.codestream(at: reader.frameCount() / 2), reduce: 1)

        let cpuImg = try XYZColorConverter().cgImage(from: frame)
        let (cpuMean, _) = Self.lumaStats(cpuImg)

        guard let gpuPB = gpu.pixelBuffer(from: frame) else {
            return XCTFail("GPU converter returned nil")
        }
        let gpuMean = Self.meanLuma(ofBGRA: gpuPB)
        // Same maths, different precision (half vs float) — expect a close match.
        XCTAssertEqual(gpuMean, cpuMean, accuracy: 8,
                       "GPU (\(gpuMean)) should match CPU (\(cpuMean)) conversion")
    }

    private static func meanLuma(ofBGRA pb: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return 0 }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let stride = CVPixelBufferGetBytesPerRow(pb)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0.0, n = 0.0
        for y in Swift.stride(from: 0, to: h, by: 8) {
            for x in Swift.stride(from: 0, to: w, by: 8) {
                let p = y * stride + x * 4
                let b = Double(ptr[p]), g = Double(ptr[p + 1]), r = Double(ptr[p + 2])
                sum += 0.299 * r + 0.587 * g + 0.114 * b; n += 1
            }
        }
        return n > 0 ? sum / n : 0
    }

    private static func lumaStats(_ img: CGImage) -> (Double, Double) {
        let w = 64, h = 32
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        var lumas: [Double] = []
        lumas.reserveCapacity(w * h)
        for p in stride(from: 0, to: buf.count, by: 4) {
            lumas.append(0.299 * Double(buf[p]) + 0.587 * Double(buf[p + 1]) + 0.114 * Double(buf[p + 2]))
        }
        let mean = lumas.reduce(0, +) / Double(lumas.count)
        let variance = lumas.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(lumas.count)
        return (mean, variance.squareRoot())
    }
}
