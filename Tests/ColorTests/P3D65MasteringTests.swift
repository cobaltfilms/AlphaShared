import XCTest
@testable import AlphaSubColor

/// P3-D65 as mastering means it — P3 primaries, D65 white, gamma 2.6 — and
/// what the DCP makes of its white with and without adaptation.
final class P3D65MasteringTests: XCTestCase {

    func testItIsP3PrimariesAtD65WithGamma26() {
        XCTAssertEqual(ColorSpace.p3D65Gamma26.primaries, .p3D65)
        XCTAssertEqual(ColorSpace.p3D65Gamma26.whitePoint, .d65)
        XCTAssertEqual(ColorSpace.p3D65Gamma26.transfer, .gamma26)
        XCTAssertNotEqual(ColorSpace.p3D65.transfer, .gamma26, "Display P3 is the sRGB curve")
        XCTAssertTrue(ColorSpace.displayTargets.contains(.p3D65Gamma26))
    }

    /// Without adaptation the master's white is carried as D65 into the DCDM.
    func testWithoutAdaptationTheWhiteStaysD65() {
        let white = ColorTransform(from: .p3D65Gamma26, to: .dcdmXYZ, adaptation: .none)
            .matrix.apply((1, 1, 1))
        XCTAssertEqual(white.0 / (white.0 + white.1 + white.2), 0.3127, accuracy: 0.0005)
        XCTAssertEqual(white.1 / (white.0 + white.1 + white.2), 0.3290, accuracy: 0.0005)
    }

    /// With Bradford the white becomes DCI white.
    func testBradfordMovesTheWhiteToDCIWhite() {
        let white = ColorTransform(from: .p3D65Gamma26, to: .dcdmXYZ, adaptation: .bradford)
            .matrix.apply((1, 1, 1))
        XCTAssertEqual(white.0 / (white.0 + white.1 + white.2), 0.314, accuracy: 0.0005)
        XCTAssertEqual(white.1 / (white.0 + white.1 + white.2), 0.351, accuracy: 0.0005)
    }
}
