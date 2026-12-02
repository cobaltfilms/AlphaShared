import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead

/// A tool's output has to be read while the tool runs, not after it exits.
///
/// A pipe holds only so much: 16 to 64 KB on a healthy Mac, and 512 bytes on
/// one whose kernel pipe memory has run out. A tool that writes more than that
/// to a pipe nobody is reading stops in the middle of the write and never
/// exits, so `waitUntilExit()` before the read waits for ever — or, for
/// `MXFProbe`, until its watchdog kills the tool. On such a Mac
/// (2026-12-02) asdcp-info's ordinary 16 KB header dump was enough: every MXF
/// import held the main thread for 15 s and was then refused as "took too
/// long".
///
/// The fake tools here write well over 64 KB, so the old ordering fails on any
/// Mac, not only on one in that state.
final class ToolOutputDrainTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("tool-drain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        MXFProbe.asdcpInfoOverride = nil
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    /// 2048 lines of about 80 bytes — 160 KB, more than any pipe buffer.
    private let flood = """
        i=0
        while [ $i -lt 2048 ]; do
          echo "padding line $i ......................................................................."
          i=$((i+1))
        done
        """

    private func script(_ name: String, _ body: String) throws -> String {
        let url = scratch.appendingPathComponent(name)
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    /// Runs `work` off the test's thread and fails, rather than hanging the
    /// suite, if it has not returned in `seconds`.
    private func returns<T>(within seconds: TimeInterval,
                            _ work: @escaping () throws -> T) -> Result<T, Error>? {
        let done = expectation(description: "the tool call returned")
        var outcome: Result<T, Error>?
        DispatchQueue.global().async {
            outcome = Result { try work() }
            done.fulfill()
        }
        wait(for: [done], timeout: seconds)
        return outcome
    }

    // MARK: - MXFProbe (asdcp-info, stdout and stderr on one pipe, 15 s watchdog)

    func testProbeReadsAHeaderDumpLongerThanThePipe() throws {
        MXFProbe.asdcpInfoOverride = try script("asdcp-info", """
            cat <<'OUT'
            SMPTE 429 file essence type is Timed Text, (29773 edit units).
                  EncryptedEssence: Yes
            CryptographicKeyID: 86886e60-7f9c-448f-a1a4-aaa60f69a14d
                     AssetUUID: 74923c8f-e93c-44f7-873d-cc2617bc5b79
                Label Set Type: SMPTE
                        EditRate = 24/1
                       ContainerDuration = 29773
            RFC5646LanguageTagList: fr
            OUT
            { \(flood); } >&2
            """)
        let started = Date()
        let result = try MXFProbe.probe(url: scratch.appendingPathComponent("any.mxf"))
        XCTAssertLessThan(Date().timeIntervalSince(started), 10,
                          "the probe waited on a full pipe until the watchdog fired")
        XCTAssertEqual(result.kind, .subtitle)
        XCTAssertEqual(result.editRateNum, 24)
        XCTAssertEqual(result.durationEditUnits, 29773)
        XCTAssertEqual(result.language, "fr")
    }

    func testProbeStillStopsAToolThatHangs() throws {
        MXFProbe.asdcpInfoOverride = try script("asdcp-info", """
            echo "SMPTE 429 file essence type is Timed Text, (1 edit units)."
            exec sleep 60
            """)
        let started = Date()
        XCTAssertThrowsError(try MXFProbe.probe(url: scratch.appendingPathComponent("any.mxf"))) {
            guard case MXFProbe.ProbeError.timedOut = $0 else {
                return XCTFail("expected timedOut, got \($0)")
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 25)
    }

    // MARK: - MXFEssenceUnwrapper (asdcp-unwrap, no watchdog)

    private func dummyMXF() throws -> URL {
        let mxf = scratch.appendingPathComponent("asset.mxf")
        try Data("not really an MXF".utf8).write(to: mxf)
        return mxf
    }

    func testUnwrapSurvivesAToolThatTalksALot() throws {
        let tool = try script("asdcp-unwrap", """
            for last; do :; done
            printf 'essence' > "$last"
            \(flood)
            { \(flood); } >&2
            """)
        let mxf = try dummyMXF()
        let destination = scratch.appendingPathComponent("out", isDirectory: true)
        let outcome = returns(within: 20) {
            try MXFEssenceUnwrapper.unwrap(mxf: mxf, into: destination, toolOverride: tool)
        }
        let written = try XCTUnwrap(outcome, "unwrap blocked on a full pipe").get()
        XCTAssertEqual(written.map(\.lastPathComponent), ["asset"])
    }

    func testUnwrapStillReportsTheEndOfALongErrorOutput() throws {
        let tool = try script("asdcp-unwrap", """
            { \(flood); echo "the last thing it said"; } >&2
            exit 3
            """)
        let mxf = try dummyMXF()
        let destination = scratch.appendingPathComponent("out", isDirectory: true)
        let outcome = returns(within: 20) {
            try MXFEssenceUnwrapper.unwrap(mxf: mxf, into: destination, toolOverride: tool)
        }
        XCTAssertThrowsError(try XCTUnwrap(outcome, "unwrap blocked on a full pipe").get()) {
            guard case MXFEssenceUnwrapper.UnwrapError.failed(let tail) = $0 else {
                return XCTFail("expected failed(_:), got \($0)")
            }
            XCTAssertTrue(tail.contains("the last thing it said"), tail)
        }
    }
}
