import XCTest
@testable import AlphaSubJ2K

/// A grk_compress that dies before reading its frame. The 2K frame is far
/// more than a pipe holds, so the write reaches a reader that has gone: that
/// raised SIGPIPE, which ends the app, where it has to be an error carrying
/// what the tool said.
final class J2KEncoderDeadToolTests: XCTestCase {

    func testAnEncoderThatExitsAtOnceIsAnErrorNotASignal() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("j2k-dead-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tool = dir.appendingPathComponent("grk_compress")
        try "#!/bin/sh\necho boom >&2\nexit 3\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)

        let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24)
        let (w, h) = profile.size
        let planar = Data(count: w * h * 3 * MemoryLayout<UInt16>.size)
        let encoder = J2KEncoder(binaryOverride: tool.path, threadCount: 1)
        XCTAssertThrowsError(try encoder.encode(planar: planar, profile: profile,
                                                to: dir.appendingPathComponent("out.j2c"))) {
            guard case J2KEncoder.EncodeError.encodeFailed(let message) = $0 else {
                return XCTFail("expected encodeFailed, got \($0)")
            }
            XCTAssertTrue(message.contains("boom"), message)
        }
    }
}
