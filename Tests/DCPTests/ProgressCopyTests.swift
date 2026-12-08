import XCTest
@testable import AlphaSubDCPWrite

/// "Copy MXF" said nothing while it copied (2026-12-08): from a network share
/// a feature's MXFs are minutes to hours of an export row at zero.
final class ProgressCopyTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("progresscopy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testCopiesTheBytesAndEndsAtOne() throws {
        let source = dir.appendingPathComponent("a.mxf")
        let bytes = Data((0..<3_000_000).map { UInt8($0 % 251) })
        try bytes.write(to: source)
        let destination = dir.appendingPathComponent("b.mxf")
        var reported: [Double] = []
        try ProgressCopy.copy(source, to: destination, progress: { reported.append($0) }, isCancelled: { false })
        XCTAssertEqual(try Data(contentsOf: destination), bytes)
        XCTAssertEqual(reported.last, 1)
        XCTAssertEqual(reported, reported.sorted(), "progress never goes backwards")
    }

    func testACancelledCopyLeavesNothing() throws {
        let source = dir.appendingPathComponent("a.mxf")
        try Data(count: 1_000_000).write(to: source)
        let destination = dir.appendingPathComponent("b.mxf")
        XCTAssertThrowsError(try ProgressCopy.copy(source, to: destination, progress: { _ in }, isCancelled: { true })) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
}
