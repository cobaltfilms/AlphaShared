import XCTest
@testable import AlphaSubLanguage

final class DCPSchemaVersionTests: XCTestCase {

    func testNamespaceURIs() {
        XCTAssertEqual(DCPSchemaVersion.v2007.namespaceURI, "http://www.smpte-ra.org/schemas/428-7/2007/DCST")
        XCTAssertEqual(DCPSchemaVersion.v2010.namespaceURI, "http://www.smpte-ra.org/schemas/428-7/2010/DCST")
        XCTAssertEqual(DCPSchemaVersion.v2014.namespaceURI, "http://www.smpte-ra.org/schemas/428-7/2014/DCST")
        XCTAssertEqual(DCPSchemaVersion.latest.namespaceURI, "http://www.smpte-ra.org/schemas/428-7/2014/DCST")
    }

    func testSupportsTextDirection() {
        XCTAssertFalse(DCPSchemaVersion.v2007.supportsTextDirection)
        XCTAssertTrue(DCPSchemaVersion.v2010.supportsTextDirection)
        XCTAssertTrue(DCPSchemaVersion.v2014.supportsTextDirection)
        XCTAssertTrue(DCPSchemaVersion.latest.supportsTextDirection)
    }

    func testSupportsFadeTimes() {
        XCTAssertFalse(DCPSchemaVersion.v2007.supportsFadeTimes)
        XCTAssertTrue(DCPSchemaVersion.v2010.supportsFadeTimes)
        XCTAssertTrue(DCPSchemaVersion.v2014.supportsFadeTimes)
    }

    /// Only 2010 is mixed-case. 2014 is `ID` — pinned against an
    /// EasyDCP-accepted sample; `Id` there is EasyDCP error 60003.
    func testLoadFontAttributeCase() {
        XCTAssertEqual(DCPSchemaVersion.v2007.loadFontAttributeCase, "ID")
        XCTAssertEqual(DCPSchemaVersion.v2010.loadFontAttributeCase, "Id")
        XCTAssertEqual(DCPSchemaVersion.v2014.loadFontAttributeCase, "ID")
        XCTAssertEqual(DCPSchemaVersion.latest.loadFontAttributeCase, "ID")
    }

    func testDisplayName() {
        XCTAssertEqual(DCPSchemaVersion.v2007.displayName, "SMPTE 428-7:2007")
        XCTAssertEqual(DCPSchemaVersion.latest.displayName, "Latest (2014)")
    }
}
