import XCTest
import CoreVideo
import AlphaSubColor
@testable import AlphaSubDCPPlayback

/// The CPU and GPU converters must produce the same picture for every target
/// space, or the display silently changes depending on whether Metal happened
/// to be available. The old parity test needed a real DCP on the Desktop and
/// only compared mean luma; this one runs on a synthetic frame and compares
/// every pixel, so it actually gates CI.
final class MetalColorParityTests: XCTestCase {

    /// A 3-plane 12-bit X'Y'Z' ramp covering the full code-value range plus a
    /// few deliberately out-of-gamut corners.
    private func syntheticFrame(width: Int, height: Int) -> Data {
        let plane = width * height
        var samples = [UInt16](repeating: 0, count: plane * 3)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                let t = Double(i) / Double(max(1, plane - 1))
                samples[i]             = UInt16((t * 4095).rounded())
                samples[plane + i]     = UInt16(((1 - t) * 4095).rounded())
                samples[2 * plane + i] = UInt16((abs(0.5 - t) * 2 * 4095).rounded())
            }
        }
        return samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    func testGPUMatchesCPUForEveryTargetSpace() throws {
        guard let gpu = MetalXYZConverter.shared else { throw XCTSkip("No Metal device.") }
        let width = 32, height = 16, plane = width * height
        let source = syntheticFrame(width: width, height: height)

        for target in ColorSpace.displayTargets {
            let transform = ColorTransform(from: .dcdmXYZ, to: target)
            guard let parameters = transform.kernelParameters() else {
                return XCTFail("\(target.rawValue) has no GPU form")
            }
            guard let buffer = gpu.pixelBuffer(planar: source, width: width, height: height,
                                               parameters: parameters, target: target) else {
                return XCTFail("GPU conversion returned nil for \(target.rawValue)")
            }

            var expected = [UInt8](repeating: 0, count: plane * 4)
            let pipeline = ColorPipeline(transform: transform)
            source.withUnsafeBytes { raw in
                expected.withUnsafeMutableBufferPointer { out in
                    pipeline.convertPlanar(source: raw, width: width, height: height,
                                           into: out.baseAddress!, destinationStride: width * 4,
                                           order: .bgra)
                }
            }

            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else {
                return XCTFail("no base address")
            }
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            let actual = base.assumingMemoryBound(to: UInt8.self)

            var worst = 0
            for y in 0..<height {
                for x in 0..<width {
                    for channel in 0..<3 {
                        let got = Int(actual[y * stride + x * 4 + channel])
                        let want = Int(expected[(y * width + x) * 4 + channel])
                        worst = max(worst, abs(got - want))
                    }
                }
            }
            // The kernel writes half-precision into a bgra8Unorm texture, the
            // CPU path uses Float and a 4096-entry LUT: a code value or two of
            // disagreement is the arithmetic, anything more is a real drift.
            XCTAssertLessThanOrEqual(worst, 2,
                                     "GPU/CPU differ by \(worst) code values for \(target.rawValue)")
        }
    }

    func testConverterRejectsUndersizedPlanarData() throws {
        guard let gpu = MetalXYZConverter.shared else { throw XCTSkip("No Metal device.") }
        let parameters = ColorTransform(from: .dcdmXYZ, to: .rec709).kernelParameters()!
        XCTAssertNil(gpu.pixelBuffer(planar: Data(count: 16), width: 32, height: 16,
                                     parameters: parameters, target: .rec709))
    }

    func testConvertedBuffersCarryTheTargetColorSpace() throws {
        guard let gpu = MetalXYZConverter.shared else { throw XCTSkip("No Metal device.") }
        let source = syntheticFrame(width: 8, height: 8)
        let parameters = ColorTransform(from: .dcdmXYZ, to: .p3D65).kernelParameters()!
        guard let buffer = gpu.pixelBuffer(planar: source, width: 8, height: 8,
                                           parameters: parameters, target: .p3D65) else {
            return XCTFail("GPU conversion returned nil")
        }
        let attached = CVBufferCopyAttachment(buffer, kCVImageBufferCGColorSpaceKey, nil)
        XCTAssertNotNil(attached, "converted buffer must be tagged or ColorSync will guess")
        // A stale component tag next to the CGColorSpace would make the two
        // descriptions disagree.
        XCTAssertNil(CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil))
    }
}
