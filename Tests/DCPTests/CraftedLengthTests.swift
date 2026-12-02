import XCTest
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPPlayback

/// Lengths a crafted MXF states are bounded before arithmetic uses them
/// (security review 2026-12-01, L6). Each of these trapped or crashed.
final class CraftedLengthTests: XCTestCase {

    func testEightByteBERLengthIsRefusedNotOverflowed() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ber-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([0x88, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xF0]).write(to: file)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        XCTAssertThrowsError(try MXFKLVReader.readBERLength(handle))
    }

    func testTripletWithNegativeOrHugeLengthsIsRefused() {
        // ContextID BER 16 + 16 bytes, then a PlaintextOffset whose BER
        // length is eight 0xFF bytes: used to come back negative.
        var triplet = Data([0x10]) + Data(count: 16)
        triplet += Data([0x88, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        XCTAssertNil(DCPEssenceDecryptor.parseTriplet(triplet))

        // A well-formed header whose SourceLength is 2^63: not an Int.
        var big = Data([0x10]) + Data(count: 16)
        big += Data([0x08]) + Data(count: 8)                     // PlaintextOffset 0
        big += Data([0x10]) + Data(count: 16)                    // SourceKey
        big += Data([0x08, 0x80, 0, 0, 0, 0, 0, 0, 0])          // SourceLength 2^63
        big += Data([0x20]) + Data(count: 32)                    // ESV
        XCTAssertNil(DCPEssenceDecryptor.parseTriplet(big))
    }
}
