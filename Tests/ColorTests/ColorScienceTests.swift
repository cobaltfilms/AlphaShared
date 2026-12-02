import XCTest
@testable import AlphaSubColor

/// Every matrix in the module is derived from chromaticities at run time, so
/// these tests pin the derivation against published reference tables (Bruce
/// Lindbloom for sRGB, the Display P3 and DCI P3 ICC values for the rest). One
/// verified construction validates all six spaces.
final class ColorScienceTests: XCTestCase {

    // MARK: Matrices

    func testSRGBMatrixMatchesLindbloom() {
        let published = Matrix3x3(rows: (0.4124564, 0.3575761, 0.1804375),
                                  (0.2126729, 0.7151522, 0.0721750),
                                  (0.0193339, 0.1191920, 0.9503041))
        let derived = ColorPrimaries.rec709.rgbToXYZ
        XCTAssertLessThan(derived.maximumDifference(from: published), 1e-6,
                          "sRGB RGB->XYZ drifted from the published matrix: \(derived.values)")
    }

    func testSRGBInverseMatchesLindbloom() {
        let published = Matrix3x3(rows: ( 3.2404542, -1.5371385, -0.4985314),
                                  (-0.9692660,  1.8760108,  0.0415560),
                                  ( 0.0556434, -0.2040259,  1.0572252))
        let derived = ColorPrimaries.rec709.xyzToRGB
        XCTAssertLessThan(derived.maximumDifference(from: published), 1e-6)
    }

    func testDisplayP3MatrixMatchesPublished() {
        // Apple's Display P3 ICC values. They are quoted against a marginally
        // different D65, hence the looser tolerance than sRGB.
        let published = Matrix3x3(rows: (0.4865709, 0.2656677, 0.1982173),
                                  (0.2289746, 0.6917385, 0.0792869),
                                  (0.0000000, 0.0451134, 1.0439444))
        let derived = ColorPrimaries.p3D65.rgbToXYZ
        XCTAssertLessThan(derived.maximumDifference(from: published), 3e-4)
    }

    func testDCIP3MatrixMatchesPublished() {
        let published = Matrix3x3(rows: (0.4451698, 0.2771344, 0.1722827),
                                  (0.2094917, 0.7215952, 0.0689131),
                                  (0.0000000, 0.0470606, 0.9073553))
        let derived = ColorPrimaries.dciP3.rgbToXYZ
        XCTAssertLessThan(derived.maximumDifference(from: published), 1e-6)
    }

    func testMatrixRoundTripsToIdentity() {
        for primaries in [ColorPrimaries.rec709, .dciP3, .p3D65] {
            let product = primaries.xyzToRGB.multiplied(by: primaries.rgbToXYZ)
            XCTAssertLessThan(product.maximumDifference(from: .identity), 1e-10)
        }
    }

    func testPrimariesMapWhiteToUnitRGB() {
        for primaries in [ColorPrimaries.rec709, .dciP3, .p3D65] {
            let rgb = primaries.xyzToRGB.apply(primaries.white.xyz)
            XCTAssertEqual(rgb.0, 1.0, accuracy: 1e-9)
            XCTAssertEqual(rgb.1, 1.0, accuracy: 1e-9)
            XCTAssertEqual(rgb.2, 1.0, accuracy: 1e-9)
        }
    }

    func testMatrixInversionRejectsSingular() {
        XCTAssertNil(Matrix3x3([1, 2, 3, 2, 4, 6, 7, 8, 9]).inverted)
    }

    // MARK: Chromatic adaptation

    func testBradfordMapsDCIWhiteOntoD65() {
        let adapt = ChromaticAdaptation.bradford.matrix(from: .dci, to: .d65)
        let adapted = adapt.apply(WhitePoint.dci.xyz)
        XCTAssertEqual(adapted.0, WhitePoint.d65.X, accuracy: 1e-9)
        XCTAssertEqual(adapted.1, WhitePoint.d65.Y, accuracy: 1e-9)
        XCTAssertEqual(adapted.2, WhitePoint.d65.Z, accuracy: 1e-9)
    }

    func testAdaptationIsIdentityForMatchingWhitePoints() {
        let adapt = ChromaticAdaptation.bradford.matrix(from: .d65, to: .d65)
        XCTAssertLessThan(adapt.maximumDifference(from: .identity), 1e-12)
    }

    func testAdaptationRoundTrips() {
        let there = ChromaticAdaptation.bradford.matrix(from: .dci, to: .d65)
        let back = ChromaticAdaptation.bradford.matrix(from: .d65, to: .dci)
        XCTAssertLessThan(back.multiplied(by: there).maximumDifference(from: .identity), 1e-12)
    }

    func testNoAdaptationLeavesTheWhiteCastThatBradfordRemoves() {
        // Documents why Bradford is the default: feeding DCI-white XYZ straight
        // to the D65 matrix renders reference white as a green-biased,
        // blue-deficient RGB rather than a neutral (1,1,1).
        let legacy = ColorTransform(from: .dcdmXYZ, to: .sRGB, adaptation: .none)
        let rgb = legacy.applyLinear(WhitePoint.dci.xyz)
        XCTAssertEqual(rgb.0, 0.8859, accuracy: 1e-3)
        XCTAssertEqual(rgb.1, 1.0486, accuracy: 1e-3)
        XCTAssertEqual(rgb.2, 0.8548, accuracy: 1e-3)

        let corrected = ColorTransform(from: .dcdmXYZ, to: .sRGB, adaptation: .bradford)
        let neutral = corrected.applyLinear(WhitePoint.dci.xyz)
        XCTAssertEqual(neutral.0, 1.0, accuracy: 1e-9)
        XCTAssertEqual(neutral.1, 1.0, accuracy: 1e-9)
        XCTAssertEqual(neutral.2, 1.0, accuracy: 1e-9)
    }

    // MARK: Transfer functions

    func testTransferFunctionsRoundTrip() {
        for function in TransferFunction.allCases {
            for value in stride(from: 0.0, through: 1.0, by: 0.05) {
                let linear = function.decode(value)
                XCTAssertEqual(function.encode(linear), value, accuracy: 1e-9,
                               "\(function.rawValue) failed to round-trip \(value)")
            }
        }
    }

    func testSRGBTransferKnownValues() {
        // IEC 61966-2-1 reference points.
        XCTAssertEqual(TransferFunction.sRGB.decode(0.0), 0.0, accuracy: 1e-12)
        XCTAssertEqual(TransferFunction.sRGB.decode(1.0), 1.0, accuracy: 1e-12)
        XCTAssertEqual(TransferFunction.sRGB.decode(0.5), 0.2140, accuracy: 1e-4)
        // The linear toe: below the breakpoint the curve is a straight 1/12.92.
        XCTAssertEqual(TransferFunction.sRGB.decode(0.02), 0.02 / 12.92, accuracy: 1e-12)
    }

    func testTheThreeRec709CurvesAreDistinct() {
        // Conflating these is the classic DCP colour bug: same primaries, three
        // different pictures. Mid-grey is where they diverge most visibly.
        let sRGB = TransferFunction.sRGB.decode(0.5)
        let bt1886 = TransferFunction.bt1886.decode(0.5)
        let gamma22 = TransferFunction.gamma22.decode(0.5)
        XCTAssertGreaterThan(abs(sRGB - bt1886), 0.02)
        XCTAssertGreaterThan(abs(gamma22 - bt1886), 0.02)
        // sRGB tracks gamma 2.2 closely at mid-grey — they part company in the
        // shadows, where sRGB's linear toe lifts detail that a pure power law
        // crushes. That is the region worth asserting on.
        XCTAssertEqual(sRGB, gamma22, accuracy: 0.01)
        XCTAssertGreaterThan(TransferFunction.sRGB.decode(0.05) / TransferFunction.gamma22.decode(0.05), 2.0)
    }

    func testDCDMTransferMatchesST428() {
        // E = 52.37 * V^2.6, normalised by the 48 cd/m2 reference white.
        XCTAssertEqual(TransferFunction.dcdm.decode(1.0), 52.37 / 48.0, accuracy: 1e-12)
        XCTAssertEqual(TransferFunction.dcdm.decode(0.0), 0.0, accuracy: 1e-12)
        // Reference white (linear 1.0) sits at the well-known 12-bit code 3960.
        let white = TransferFunction.dcdm.encode(1.0) * Double(DCDM.maximumCodeValue)
        XCTAssertEqual(white.rounded(), 3960, accuracy: 1)
    }

    // MARK: Colour space definitions

    func testEachSpaceHasTheExpectedTransfer() {
        XCTAssertEqual(ColorSpace.sRGB.transfer, .sRGB)
        XCTAssertEqual(ColorSpace.rec709.transfer, .bt1886)
        XCTAssertEqual(ColorSpace.rec709Gamma22.transfer, .gamma22)
        XCTAssertEqual(ColorSpace.dciP3.transfer, .gamma26)
        XCTAssertEqual(ColorSpace.p3D65.transfer, .sRGB)
        XCTAssertEqual(ColorSpace.dcdmXYZ.transfer, .dcdm)
    }

    func testOnlyDCDMIsAnXYZSpace() {
        XCTAssertTrue(ColorSpace.dcdmXYZ.isXYZ)
        XCTAssertNil(ColorSpace.dcdmXYZ.primaries)
        for space in ColorSpace.displayTargets {
            XCTAssertFalse(space.isXYZ)
            XCTAssertNotNil(space.primaries)
        }
    }

    func testDCIP3TargetNeedsNoAdaptationFromTheDCDM() {
        // Both sit at DCI white, so the transform must reduce to the bare
        // XYZ->RGB matrix — no adaptation step to introduce error.
        let transform = ColorTransform(from: .dcdmXYZ, to: .dciP3)
        XCTAssertLessThan(transform.matrix.maximumDifference(from: ColorPrimaries.dciP3.xyzToRGB), 1e-12)
    }

    func testLimitedRangeBounds() {
        XCTAssertEqual(ColorRange.full.bounds(bitDepth: 8).low, 0)
        XCTAssertEqual(ColorRange.full.bounds(bitDepth: 8).high, 255)
        XCTAssertEqual(ColorRange.limited.bounds(bitDepth: 8).low, 16)
        XCTAssertEqual(ColorRange.limited.bounds(bitDepth: 8).high, 235)
        XCTAssertEqual(ColorRange.limited.bounds(bitDepth: 10).low, 64)
        XCTAssertEqual(ColorRange.limited.bounds(bitDepth: 10).high, 940)
    }

    // MARK: Transforms

    func testTransformInverseRoundTripsThroughTheDCDM() {
        // The encode direction (AlphaDCP authoring) is the exact inverse of the
        // decode direction (AlphaSUB display).
        for space in ColorSpace.displayTargets {
            let encode = ColorTransform(from: space, to: .dcdmXYZ)
            let decode = encode.inverse
            for value in [0.05, 0.25, 0.5, 0.75, 0.9] {
                let source = (value, value * 0.8, value * 0.6)
                let xyz = encode.apply(source, clip: false)
                let back = decode.apply(xyz, clip: false)
                XCTAssertEqual(back.0, source.0, accuracy: 1e-6, "\(space.rawValue)")
                XCTAssertEqual(back.1, source.1, accuracy: 1e-6, "\(space.rawValue)")
                XCTAssertEqual(back.2, source.2, accuracy: 1e-6, "\(space.rawValue)")
            }
        }
    }

    func testSameSpaceTransformIsIdentity() {
        for space in ColorSpace.allCases {
            let transform = ColorTransform(from: space, to: space)
            XCTAssertTrue(transform.isIdentity)
            XCTAssertLessThan(transform.matrix.maximumDifference(from: .identity), 1e-12)
        }
    }

    func testDCDMReferenceWhiteBecomesDisplayWhiteInEveryTarget() {
        let white = WhitePoint.dci.xyz
        let encoded = (TransferFunction.dcdm.encode(white.X),
                       TransferFunction.dcdm.encode(white.Y),
                       TransferFunction.dcdm.encode(white.Z))
        for target in ColorSpace.displayTargets {
            let rgb = ColorTransform(from: .dcdmXYZ, to: target).apply(encoded)
            XCTAssertEqual(rgb.0, 1.0, accuracy: 1e-6, target.rawValue)
            XCTAssertEqual(rgb.1, 1.0, accuracy: 1e-6, target.rawValue)
            XCTAssertEqual(rgb.2, 1.0, accuracy: 1e-6, target.rawValue)
        }
    }

    func testMidGreyStaysNeutralThroughEveryTarget() {
        let half = (WhitePoint.dci.X * 0.5, 0.5, WhitePoint.dci.Z * 0.5)
        let encoded = (TransferFunction.dcdm.encode(half.0),
                       TransferFunction.dcdm.encode(half.1),
                       TransferFunction.dcdm.encode(half.2))
        for target in ColorSpace.displayTargets {
            let rgb = ColorTransform(from: .dcdmXYZ, to: target).apply(encoded)
            XCTAssertEqual(rgb.0, rgb.1, accuracy: 1e-6, target.rawValue)
            XCTAssertEqual(rgb.1, rgb.2, accuracy: 1e-6, target.rawValue)
        }
    }

    func testPureRedStaysInGamutForTheWidestTarget() {
        // P3 red is outside Rec.709, so the Rec.709 target must clip while the
        // P3 target keeps it. Confirms clipping happens on the target side.
        let p3Red = ColorPrimaries.dciP3.rgbToXYZ.apply((1, 0, 0))
        let encoded = (TransferFunction.dcdm.encode(p3Red.0),
                       TransferFunction.dcdm.encode(p3Red.1),
                       TransferFunction.dcdm.encode(p3Red.2))
        let toP3 = ColorTransform(from: .dcdmXYZ, to: .dciP3).apply(encoded)
        XCTAssertEqual(toP3.0, 1.0, accuracy: 1e-5)
        XCTAssertEqual(toP3.1, 0.0, accuracy: 1e-5)

        let unclipped = ColorTransform(from: .dcdmXYZ, to: .rec709).applyLinear(p3Red)
        XCTAssertLessThan(unclipped.1, 0, "P3 red should fall outside Rec.709 green")
    }
}
