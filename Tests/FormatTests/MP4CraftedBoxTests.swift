import XCTest
@testable import AlphaSubFormats

/// Box sizes an MP4 states are checked against the bytes present (security
/// review 2026-12-01, L6). A 64-bit size past Int.max trapped in Int(_:).
final class MP4CraftedBoxTests: XCTestCase {

    func testLargeSizePastTheDataIsMalformedNotATrap() {
        let box: [UInt8] = [0, 0, 0, 1] + Array("free".utf8) + [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xF0]
        XCTAssertThrowsError(try MP4Box.parse(box))
        let short: [UInt8] = [0xFF, 0xFF, 0xFF, 0xF0] + Array("free".utf8)
        XCTAssertThrowsError(try MP4Box.parse(short))
    }
}
