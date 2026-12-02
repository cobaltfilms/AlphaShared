import XCTest
@testable import AlphaSubColor

/// The pipeline is the LUT-driven fast path over `ColorTransform`. These tests
/// pin it to the scalar reference implementation, so a future optimisation of
/// the inner loop cannot quietly change the picture.
final class ColorPipelineTests: XCTestCase {

    /// 12-bit DCDM code values for DCI reference white at the given fraction of
    /// reference luminance.
    private func dcdmWhiteCodes(scale: Double = 1.0) -> (Int, Int, Int) {
        let white = WhitePoint.dci.xyz
        func code(_ linear: Double) -> Int {
            Int((TransferFunction.dcdm.encode(linear * scale) * Double(DCDM.maximumCodeValue)).rounded())
        }
        return (code(white.X), code(white.Y), code(white.Z))
    }

    func testReferenceWhiteConvertsToDisplayWhite() {
        for target in ColorSpace.displayTargets {
            let pipeline = ColorPipeline(from: .dcdmXYZ, to: target)
            let rgb = pipeline.convert(codeValues: dcdmWhiteCodes())
            XCTAssertEqual(rgb.0, 255, target.rawValue)
            XCTAssertEqual(rgb.1, 255, target.rawValue)
            XCTAssertEqual(rgb.2, 255, target.rawValue)
        }
    }

    func testMidGreyStaysNeutral() {
        for target in ColorSpace.displayTargets {
            let pipeline = ColorPipeline(from: .dcdmXYZ, to: target)
            let rgb = pipeline.convert(codeValues: dcdmWhiteCodes(scale: 0.5))
            XCTAssertEqual(Int(rgb.0), Int(rgb.1), accuracy: 1, target.rawValue)
            XCTAssertEqual(Int(rgb.1), Int(rgb.2), accuracy: 1, target.rawValue)
            // Half reference luminance must not land near black or clip.
            XCTAssertGreaterThan(rgb.1, 100, target.rawValue)
            XCTAssertLessThan(rgb.1, 230, target.rawValue)
        }
    }

    func testBlackStaysBlack() {
        for target in ColorSpace.displayTargets {
            let rgb = ColorPipeline(from: .dcdmXYZ, to: target).convert(codeValues: (0, 0, 0))
            XCTAssertEqual(rgb.0, 0)
            XCTAssertEqual(rgb.1, 0)
            XCTAssertEqual(rgb.2, 0)
        }
    }

    func testPipelineMatchesScalarTransform() {
        let transform = ColorTransform(from: .dcdmXYZ, to: .rec709)
        let pipeline = ColorPipeline(transform: transform)
        for codes in [(1000, 2000, 1500), (3000, 3000, 3000), (500, 900, 3800), (4095, 0, 0)] {
            let fast = pipeline.convert(codeValues: codes)
            let maximum = Double(DCDM.maximumCodeValue)
            let slow = transform.apply((Double(codes.0) / maximum,
                                        Double(codes.1) / maximum,
                                        Double(codes.2) / maximum))
            XCTAssertEqual(Double(fast.0), slow.0 * 255, accuracy: 1.5)
            XCTAssertEqual(Double(fast.1), slow.1 * 255, accuracy: 1.5)
            XCTAssertEqual(Double(fast.2), slow.2 * 255, accuracy: 1.5)
        }
    }

    func testPlanarConversionMatchesScalarConversion() {
        let width = 4, height = 3
        let plane = width * height
        let codes = dcdmWhiteCodes(scale: 0.6)
        var source = [UInt16](repeating: 0, count: plane * 3)
        for i in 0..<plane {
            source[i] = UInt16(codes.0)
            source[plane + i] = UInt16(codes.1)
            source[2 * plane + i] = UInt16(codes.2)
        }

        let pipeline = ColorPipeline(from: .dcdmXYZ, to: .rec709)
        let expected = pipeline.convert(codeValues: codes)
        var destination = [UInt8](repeating: 0, count: plane * 4)

        source.withUnsafeBytes { raw in
            destination.withUnsafeMutableBufferPointer { out in
                pipeline.convertPlanar(source: raw, width: width, height: height,
                                       into: out.baseAddress!, destinationStride: width * 4,
                                       order: .bgra)
            }
        }

        for pixel in 0..<plane {
            XCTAssertEqual(destination[pixel * 4 + 2], expected.0, "R at \(pixel)")
            XCTAssertEqual(destination[pixel * 4 + 1], expected.1, "G at \(pixel)")
            XCTAssertEqual(destination[pixel * 4 + 0], expected.2, "B at \(pixel)")
            XCTAssertEqual(destination[pixel * 4 + 3], 255)
        }
    }

    func testPixelOrderSwapsRedAndBlue() {
        let width = 2, height = 1, plane = 2
        var source = [UInt16](repeating: 0, count: plane * 3)
        // A strongly red XYZ triple so R and B are far apart.
        let red = ColorPrimaries.dciP3.rgbToXYZ.apply((0.8, 0.05, 0.05))
        let maximum = Double(DCDM.maximumCodeValue)
        let codes = (UInt16(TransferFunction.dcdm.encode(red.0) * maximum),
                     UInt16(TransferFunction.dcdm.encode(red.1) * maximum),
                     UInt16(TransferFunction.dcdm.encode(red.2) * maximum))
        for i in 0..<plane {
            source[i] = codes.0
            source[plane + i] = codes.1
            source[2 * plane + i] = codes.2
        }

        let pipeline = ColorPipeline(from: .dcdmXYZ, to: .rec709)
        var bgra = [UInt8](repeating: 0, count: plane * 4)
        var rgba = [UInt8](repeating: 0, count: plane * 4)
        source.withUnsafeBytes { raw in
            bgra.withUnsafeMutableBufferPointer { out in
                pipeline.convertPlanar(source: raw, width: width, height: height,
                                       into: out.baseAddress!, destinationStride: width * 4, order: .bgra)
            }
            rgba.withUnsafeMutableBufferPointer { out in
                pipeline.convertPlanar(source: raw, width: width, height: height,
                                       into: out.baseAddress!, destinationStride: width * 4, order: .rgba)
            }
        }
        XCTAssertEqual(bgra[2], rgba[0])
        XCTAssertEqual(bgra[1], rgba[1])
        XCTAssertEqual(bgra[0], rgba[2])
        XCTAssertGreaterThan(rgba[0], rgba[2], "the sample should be clearly red")
    }

    func testShortSourceBufferIsIgnoredRatherThanOverrun() {
        let pipeline = ColorPipeline(from: .dcdmXYZ, to: .rec709)
        var source = [UInt16](repeating: 100, count: 5)   // far too small for 4x3
        var destination = [UInt8](repeating: 7, count: 4 * 3 * 4)
        source.withUnsafeBytes { raw in
            destination.withUnsafeMutableBufferPointer { out in
                pipeline.convertPlanar(source: raw, width: 4, height: 3,
                                       into: out.baseAddress!, destinationStride: 16)
            }
        }
        XCTAssertTrue(destination.allSatisfy { $0 == 7 }, "destination must be left untouched")
    }

    func testLimitedRangeCompressesTheCodeValueSpan() {
        let full = ColorPipeline(from: .dcdmXYZ, to: .rec709, targetRange: .full)
        let limited = ColorPipeline(from: .dcdmXYZ, to: .rec709, targetRange: .limited)
        let white = dcdmWhiteCodes()
        XCTAssertEqual(full.convert(codeValues: white).1, 255)
        XCTAssertEqual(limited.convert(codeValues: white).1, 235)
        XCTAssertEqual(full.convert(codeValues: (0, 0, 0)).1, 0)
        XCTAssertEqual(limited.convert(codeValues: (0, 0, 0)).1, 16)
    }

    func testOutOfRangeCodeValuesAreClamped() {
        let pipeline = ColorPipeline(from: .dcdmXYZ, to: .rec709)
        let overflow = pipeline.convert(codeValues: (99_999, 99_999, 99_999))
        let ceiling = pipeline.convert(codeValues: (4095, 4095, 4095))
        XCTAssertEqual([overflow.0, overflow.1, overflow.2], [ceiling.0, ceiling.1, ceiling.2])
        let underflow = pipeline.convert(codeValues: (-5, -5, -5))
        XCTAssertEqual([underflow.0, underflow.1, underflow.2], [0, 0, 0])
    }

    func testLegacyAdaptationReproducesThePreviousConverterOutput() {
        // The pre-refactor converter used the direct XYZ(D65)->sRGB matrix with
        // a gamma-2.4 encode. `.rec709` with `.none` is exactly that pipeline,
        // and this test is what lets the DCP playback path keep its calibrated
        // look while the default moves to Bradford.
        let legacy = ColorPipeline(from: .dcdmXYZ, to: .rec709, adaptation: .none)
        let rgb = legacy.convert(codeValues: dcdmWhiteCodes())
        XCTAssertEqual(rgb.1, 255)
        XCTAssertLessThan(rgb.2, 250, "no adaptation leaves blue below white")
        XCTAssertLessThan(rgb.0, 250, "no adaptation leaves red below white")
    }
}
