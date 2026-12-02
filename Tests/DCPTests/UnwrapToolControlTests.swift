import XCTest
@testable import AlphaSubDCPRead

/// The unwrap tool runs on a file someone sent: it can be stopped while it
/// runs, and what it prints is not held whole (security review 2026-12-02,
/// L-1). Cancellation used to be checked only after the tool exited, so a
/// tool stuck on a crafted file could not be stopped at all.
final class UnwrapToolControlTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("unwrap-control-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func tool(_ body: String) throws -> String {
        let url = scratch.appendingPathComponent("fake-unwrap-\(UUID().uuidString)")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url.path
    }

    private func mxf() throws -> URL {
        let url = scratch.appendingPathComponent("demo.mxf")
        try Data("not really an mxf".utf8).write(to: url)
        return url
    }

    func testCancellingStopsATool() throws {
        let hung = try tool("exec /bin/sleep 60")
        let started = Date()
        var asked = 0
        XCTAssertThrowsError(try MXFEssenceUnwrapper.unwrap(mxf: try mxf(), into: scratch.appendingPathComponent("out"),
                                                            toolOverride: hung,
                                                            isCancelled: { asked += 1; return asked > 2 })) { error in
            guard case MXFEssenceUnwrapper.UnwrapError.cancelled = error else { return XCTFail("\(error)") }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 20, "stopped, not waited for")
    }

    /// A tool that ignores SIGTERM is killed once the grace period is over.
    func testAToolIgnoringTerminateIsKilled() throws {
        let stubborn = try tool("trap '' TERM\nexec /bin/sleep 60")
        let started = Date()
        var asked = 0
        XCTAssertThrowsError(try MXFEssenceUnwrapper.unwrap(mxf: try mxf(), into: scratch.appendingPathComponent("out"),
                                                            toolOverride: stubborn,
                                                            isCancelled: { asked += 1; return asked > 1 })) { error in
            guard case MXFEssenceUnwrapper.UnwrapError.cancelled = error else { return XCTFail("\(error)") }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), MXFEssenceUnwrapper.killGraceSeconds + 10)
    }

    /// Four megabytes of stderr: only the tail is kept, and it is what the
    /// error shows.
    func testOnlyTheTailOfTheToolsErrorsIsKept() throws {
        let noisy = try tool("""
            /bin/dd if=/dev/zero bs=1048576 count=4 2>/dev/null | /usr/bin/tr '\\0' 'x' >&2
            echo "the last line" >&2
            exit 3
            """)
        XCTAssertThrowsError(try MXFEssenceUnwrapper.unwrap(mxf: try mxf(), into: scratch.appendingPathComponent("out"),
                                                            toolOverride: noisy)) { error in
            guard case MXFEssenceUnwrapper.UnwrapError.failed(let detail) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(detail.hasSuffix("the last line"), String(detail.suffix(80)))
            XCTAssertLessThan(detail.utf8.count, 128 << 10)
        }
    }

    func testTheTailKeepsTheLastBytes() {
        let pipe = Pipe()
        let tail = MXFEssenceUnwrapper.OutputTail(pipe.fileHandleForReading, keeping: 10)
        pipe.fileHandleForWriting.write(Data("0123456789abcdefghij".utf8))
        try? pipe.fileHandleForWriting.close()
        XCTAssertEqual(String(data: tail.finish(), encoding: .utf8), "abcdefghij")
    }
}
