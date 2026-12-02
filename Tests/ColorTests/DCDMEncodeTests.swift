import XCTest
@testable import AlphaSubColor

/// The authoring direction: display RGB -> DCDM X'Y'Z' 12-bit, the essence a
/// JPEG 2000 encoder compresses. This is the half of the pipeline that makes
/// AlphaDCP a DCP *writer* rather than a viewer, and it is the exact inverse
/// of the playback path — same matrices, same transfers, run backwards.
final class DCDMEncodeTests: XCTestCase {

    private func encoder(from space: ColorSpace) -> ColorPipeline {
        ColorPipeline(from: space, to: .dcdmXYZ, sourceBitDepth: 8)
    }

    func testTargetDepthDefaultsTo12BitForTheDCDM() {
        XCTAssertEqual(encoder(from: .rec709).targetBitDepth, DCDM.bitDepth)
        XCTAssertEqual(encoder(from: .rec709).maximumTargetCodeValue, 4095)
        // A display target stays 8-bit.
        XCTAssertEqual(ColorPipeline(from: .dcdmXYZ, to: .rec709).targetBitDepth, 8)
    }

    func testDisplayWhiteEncodesToTheDCDMReferenceWhite() {
        // Reference white is 48 cd/m2, which the ST 428-1 curve puts at code
        // 3960 on Y — not 4095. Landing on 4095 would mean the encode is
        // missing the 52.37/48 normalisation.
        for space in ColorSpace.displayTargets {
            let xyz = encoder(from: space).convertWide(codeValues: (255, 255, 255))
            XCTAssertEqual(Int(xyz.1), 3960, accuracy: 2, "Y for \(space.rawValue)")
            let expectedX = TransferFunction.dcdm.encode(WhitePoint.dci.X) * 4095
            let expectedZ = TransferFunction.dcdm.encode(WhitePoint.dci.Z) * 4095
            XCTAssertEqual(Double(xyz.0), expectedX, accuracy: 3, "X for \(space.rawValue)")
            XCTAssertEqual(Double(xyz.2), expectedZ, accuracy: 3, "Z for \(space.rawValue)")
        }
    }

    func testUnadaptedD65WhiteKeepsItsBlueAboveReferenceWhite() {
        // Carried without adaptation, D65 white has Z = 1.089 — above the
        // 48 cd/m2 reference, inside the 52.37 the DCDM curve reaches. The
        // encode used to clamp linear light at 1.0, which put Z on 3960 with
        // Y and turned full white and cyan yellow (a real short's leader,
        // 2026-10-05). It has to land near 4092 and decode back to white.
        let encode = ColorPipeline(from: .rec709, to: .dcdmXYZ,
                                   adaptation: .none, sourceBitDepth: 8)
        let xyz = encode.convertWide(codeValues: (255, 255, 255))
        XCTAssertEqual(Int(xyz.1), 3960, accuracy: 2)
        let expectedZ = TransferFunction.dcdm.encode(WhitePoint.d65.Z) * 4095
        XCTAssertGreaterThan(expectedZ, 4080)
        XCTAssertEqual(Double(xyz.2), expectedZ, accuracy: 3)

        let decode = ColorPipeline(from: .dcdmXYZ, to: .rec709, adaptation: .none)
        for rgb in [(255, 255, 255), (0, 255, 255), (60, 250, 252)] {
            let wide = encode.convertWide(codeValues: rgb)
            let back = decode.convert(codeValues: (Int(wide.0), Int(wide.1), Int(wide.2)))
            XCTAssertEqual(Int(back.0), rgb.0, accuracy: roundTripTolerance(for: rgb.0), "R of \(rgb)")
            XCTAssertEqual(Int(back.1), rgb.1, accuracy: 2, "G of \(rgb)")
            XCTAssertEqual(Int(back.2), rgb.2, accuracy: 2, "B of \(rgb)")
        }
    }

    func testBlackEncodesToZero() {
        for space in ColorSpace.displayTargets {
            let xyz = encoder(from: space).convertWide(codeValues: (0, 0, 0))
            XCTAssertEqual(xyz.0, 0, space.rawValue)
            XCTAssertEqual(xyz.1, 0, space.rawValue)
            XCTAssertEqual(xyz.2, 0, space.rawValue)
        }
    }

    /// A channel sitting deep in the toe cannot round-trip as tightly as a
    /// mid-tone, and no amount of care in this code changes that: XYZ->RGB is
    /// a difference of large numbers, so one 12-bit step in Z moves a
    /// near-black R by a third of its own value. Widen the tolerance where the
    /// arithmetic says it has to be wide, rather than pretending otherwise.
    private func roundTripTolerance(for channel: Int) -> Int {
        channel < 64 ? 5 : 2
    }

    func testRoundTripThroughTheDCDMPreservesTheColour() {
        // Encode to X'Y'Z', decode straight back, and check we land where we
        // started. This is the property the whole symmetric design exists for.
        for space in ColorSpace.displayTargets {
            let encode = ColorPipeline(from: space, to: .dcdmXYZ, sourceBitDepth: 8)
            let decode = ColorPipeline(from: .dcdmXYZ, to: space)
            for rgb in [(255, 255, 255), (128, 128, 128), (200, 60, 30),
                        (30, 200, 90), (10, 20, 220), (64, 64, 64)] {
                let xyz = encode.convertWide(codeValues: rgb)
                let back = decode.convert(codeValues: (Int(xyz.0), Int(xyz.1), Int(xyz.2)))
                XCTAssertEqual(Int(back.0), rgb.0, accuracy: roundTripTolerance(for: rgb.0),
                               "R \(rgb) in \(space.rawValue)")
                XCTAssertEqual(Int(back.1), rgb.1, accuracy: roundTripTolerance(for: rgb.1),
                               "G \(rgb) in \(space.rawValue)")
                XCTAssertEqual(Int(back.2), rgb.2, accuracy: roundTripTolerance(for: rgb.2),
                               "B \(rgb) in \(space.rawValue)")
            }
        }
    }

    func testWideGamutSourceSurvivesWhereARec709RoundTripWouldNot() {
        // P3 red is outside Rec.709. Encoding it from DCI P3 and decoding back
        // to DCI P3 keeps it; the DCDM is wide enough to hold it because it is
        // XYZ, not a display gamut.
        let encode = ColorPipeline(from: .dciP3, to: .dcdmXYZ, sourceBitDepth: 8)
        let decode = ColorPipeline(from: .dcdmXYZ, to: .dciP3)
        let xyz = encode.convertWide(codeValues: (255, 0, 0))
        let back = decode.convert(codeValues: (Int(xyz.0), Int(xyz.1), Int(xyz.2)))
        XCTAssertEqual(Int(back.0), 255, accuracy: 2)
        XCTAssertLessThan(back.1, 8, "green should stay in the toe")
        XCTAssertLessThan(back.2, 8, "blue should stay in the toe")
    }

    func testPlanarEncodeMatchesTheScalarPath() {
        let width = 4, height = 3, plane = width * height
        let pipeline = encoder(from: .rec709)
        var source = [UInt8](repeating: 0, count: plane * 4)
        for i in 0..<plane {
            source[i * 4 + 0] = 40      // B
            source[i * 4 + 1] = 128     // G
            source[i * 4 + 2] = 200     // R
            source[i * 4 + 3] = 255
        }
        var destination = [UInt16](repeating: 0, count: plane * 3)
        source.withUnsafeBufferPointer { input in
            destination.withUnsafeMutableBufferPointer { output in
                pipeline.convertToPlanar(source: input.baseAddress!, width: width, height: height,
                                         sourceStride: width * 4, order: .bgra,
                                         into: output.baseAddress!)
            }
        }
        let expected = pipeline.convertWide(codeValues: (200, 128, 40))
        for i in 0..<plane {
            XCTAssertEqual(destination[i], expected.0, "X at \(i)")
            XCTAssertEqual(destination[plane + i], expected.1, "Y at \(i)")
            XCTAssertEqual(destination[2 * plane + i], expected.2, "Z at \(i)")
        }
    }

    /// A 4K frame is cut into row bands converted in parallel; every pixel
    /// must still be the scalar path's, and every row written exactly once.
    /// Rows carry different values so a band writing the wrong rows shows.
    func testBandedWideEncodeMatchesTheScalarPathOnA4KFrame() {
        let width = 4096, height = 1716, plane = width * height
        let pipeline = ColorPipeline(from: .rec709, to: .dcdmXYZ, sourceBitDepth: 16)
        let components = 4
        var source = [UInt16](repeating: 0, count: plane * components)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * components
                source[i] = UInt16((y * 37) & 0xFFFF)
                source[i + 1] = UInt16((x * 13 + y) & 0xFFFF)
                source[i + 2] = UInt16((x * 7) & 0xFFFF)
                source[i + 3] = 0xFFFF
            }
        }
        var destination = [UInt16](repeating: 0xBEEF, count: plane * 3)
        source.withUnsafeBufferPointer { input in
            destination.withUnsafeMutableBufferPointer { output in
                pipeline.convertToPlanar(source: input.baseAddress!, width: width, height: height,
                                         sourceStride: width * components * 2,
                                         componentsPerPixel: components,
                                         into: output.baseAddress!)
            }
        }
        var mismatches = 0
        for y in stride(from: 0, to: height, by: 7) {
            for x in stride(from: 0, to: width, by: 11) {
                let i = y * width + x
                let s = i * components
                let e = pipeline.convertWide(codeValues: (Int(source[s]), Int(source[s + 1]), Int(source[s + 2])))
                if destination[i] != e.0 || destination[plane + i] != e.1 || destination[2 * plane + i] != e.2 {
                    mismatches += 1
                }
            }
        }
        XCTAssertEqual(mismatches, 0)
        let unwritten = (0..<height).filter { destination[$0 * width + width - 1] == 0xBEEF }
        XCTAssertEqual(unwritten, [], "rows never written")
    }

    func testBandedConversionCoversEveryRowOnce() {
        var seen = [Int](repeating: 0, count: 1716)
        let lock = NSLock()
        ColorPipeline.inRowBands(height: 1716) { rows in
            lock.lock(); defer { lock.unlock() }
            for y in rows { seen[y] += 1 }
        }
        XCTAssertEqual(Set(seen), [1])
    }

    func testPlanarEncodeThenPlanarDecodeIsAnIdentity() {
        // The full frame-level round trip: interleaved RGB in, planar X'Y'Z',
        // and back out to interleaved RGB through the playback pipeline.
        let width = 8, height = 4, plane = width * height
        var source = [UInt8](repeating: 0, count: plane * 4)
        for i in 0..<plane {
            source[i * 4 + 0] = UInt8(20 + i * 5)
            source[i * 4 + 1] = UInt8(200 - i * 3)
            source[i * 4 + 2] = UInt8(60 + i * 4)
            source[i * 4 + 3] = 255
        }

        var xyz = [UInt16](repeating: 0, count: plane * 3)
        let encode = ColorPipeline(from: .rec709, to: .dcdmXYZ, sourceBitDepth: 8)
        source.withUnsafeBufferPointer { input in
            xyz.withUnsafeMutableBufferPointer { output in
                encode.convertToPlanar(source: input.baseAddress!, width: width, height: height,
                                       sourceStride: width * 4, into: output.baseAddress!)
            }
        }

        var round = [UInt8](repeating: 0, count: plane * 4)
        let decode = ColorPipeline(from: .dcdmXYZ, to: .rec709)
        xyz.withUnsafeBytes { raw in
            round.withUnsafeMutableBufferPointer { output in
                decode.convertPlanar(source: raw, width: width, height: height,
                                     into: output.baseAddress!, destinationStride: width * 4)
            }
        }

        for i in 0..<plane {
            for channel in 0..<3 {
                let expected = Int(source[i * 4 + channel])
                XCTAssertEqual(Int(round[i * 4 + channel]), expected,
                               accuracy: roundTripTolerance(for: expected),
                               "pixel \(i) channel \(channel)")
            }
        }
    }

    func testEncodedValuesStayInsideTheTwelveBitRange() {
        let pipeline = encoder(from: .p3D65)
        for r in stride(from: 0, through: 255, by: 51) {
            for g in stride(from: 0, through: 255, by: 51) {
                for b in stride(from: 0, through: 255, by: 51) {
                    let xyz = pipeline.convertWide(codeValues: (r, g, b))
                    XCTAssertLessThanOrEqual(Int(xyz.0), 4095)
                    XCTAssertLessThanOrEqual(Int(xyz.1), 4095)
                    XCTAssertLessThanOrEqual(Int(xyz.2), 4095)
                }
            }
        }
    }
}
