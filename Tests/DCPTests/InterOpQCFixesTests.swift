import XCTest
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// Two defects an InterOp export showed on 2026-11-06.
final class InterOpQCFixesTests: XCTestCase {

    /// Every InterOp schema error names the PROTO-ASDCP namespace. Matching on
    /// "asdcp" alone turned those into a "missing tool", dropped them from the
    /// report and stopped the report from being saved.
    func testOnlyAMissingToolIsAToolGap() {
        XCTAssertTrue(DCPValidator.isMissingToolMessage("asdcp-unwrap not available"))
        XCTAssertTrue(DCPValidator.isMissingToolMessage("asdcp-info not available"))
        XCTAssertFalse(DCPValidator.isMissingToolMessage(
            "Schema validation error : Element '{http://www.digicine.com/PROTO-ASDCP-CPL-20040511#}ScreenAspectRatio': '2048 858' is not a valid value of the atomic type 'xs:decimal'., line 27"))
        XCTAssertFalse(DCPValidator.isMissingToolMessage("Using schema : http://www.digicine.com/PROTO-ASDCP-PKL-20040311#"))
    }

    /// InterOp types ScreenAspectRatio as xs:decimal; SMPTE takes "w h".
    func testInterOpAspectIsADecimal() {
        XCTAssertEqual(DCPPackageWriter.interopAspect("2048 858"), "2.39")
        XCTAssertEqual(DCPPackageWriter.interopAspect("1998 1080"), "1.85")
        XCTAssertEqual(DCPPackageWriter.interopAspect("2048 1080"), "1.90")
        XCTAssertEqual(DCPPackageWriter.interopAspect("1.85"), "1.85")
    }

    /// The reverse crossing: an InterOp package exported as SMPTE carried its
    /// decimal into a CPL whose schema takes a rational.
    func testASMPTECPLNeverCarriesADecimalAspect() {
        XCTAssertEqual(DCPPackageWriter.smpteAspect("2048 858", width: nil, height: nil), "2048 858")
        XCTAssertEqual(DCPPackageWriter.smpteAspect("2.39", width: 2048, height: 858), "2048 858")
        XCTAssertEqual(DCPPackageWriter.smpteAspect("2.39", width: nil, height: nil), "239 100")
        XCTAssertEqual(DCPPackageWriter.smpteAspect("1.85", width: 0, height: 0), "185 100")
    }

}
