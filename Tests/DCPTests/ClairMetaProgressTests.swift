import XCTest
@testable import AlphaSubDCPRead

/// ClairMeta's progress lines, as the QC progress display reads them.
final class ClairMetaProgressTests: XCTestCase {

    func testEachEventIsRead() {
        XCTAssertEqual(ClairMetaProgress(line: #"CLAIRMETA_PROGRESS {"event": "parsing"}"#), .parsing)
        XCTAssertEqual(ClairMetaProgress(line: #"CLAIRMETA_PROGRESS {"event": "parsed", "bytes": 123456789012, "files": 9}"#),
                       .parsed(packageBytes: 123_456_789_012, fileCount: 9))
        XCTAssertEqual(ClairMetaProgress(line: #"CLAIRMETA_PROGRESS {"event": "module", "name": "pkl", "index": 3, "count": 11}"#),
                       .module(name: "pkl", index: 3, count: 11))
        XCTAssertEqual(ClairMetaProgress(line: #"CLAIRMETA_PROGRESS {"event": "hash", "file": "r1_pic.mxf", "done": 65536, "size": 1048576}"#),
                       .hashing(file: "r1_pic.mxf", done: 65_536, size: 1_048_576))
    }

    func testAnythingElseOnStderrIsIgnored() {
        XCTAssertNil(ClairMetaProgress(line: "Missing dependency : asdcp-info"))
        XCTAssertNil(ClairMetaProgress(line: "CLAIRMETA_PROGRESS not json"))
        XCTAssertNil(ClairMetaProgress(line: #"CLAIRMETA_PROGRESS {"event": "later"}"#))
    }

    func testLinesSplitAcrossChunksAreJoined() {
        let buffer = ProgressLineBuffer()
        XCTAssertEqual(buffer.append(Data("CLAIRMETA_PROGRESS {\"ev".utf8)), [])
        XCTAssertEqual(buffer.append(Data("ent\": \"parsing\"}\nnext".utf8)), [#"CLAIRMETA_PROGRESS {"event": "parsing"}"#])
        XCTAssertEqual(buffer.append(Data(" line\n".utf8)), ["next line"])
    }

    /// The real thing, on a package named by ALPHASHARED_QC_SAMPLE: ClairMeta
    /// reports the parse, every family of checks and the hashing of every
    /// byte of the package.
    func testARealRunReportsItsProgress() async throws {
        guard let path = ProcessInfo.processInfo.environment["ALPHASHARED_QC_SAMPLE"] else {
            throw XCTSkip("set ALPHASHARED_QC_SAMPLE to a DCP folder")
        }
        guard DCPValidator.resolvePython() != nil else { throw XCTSkip("no ClairMeta") }
        let events = EventLog()
        let report = try await DCPValidator.validate(packageURL: URL(fileURLWithPath: path), deepAnalysis: false) {
            events.add($0)
        }
        XCTAssertFalse(report.packageName.isEmpty)
        let all = events.all
        XCTAssertEqual(all.first, .parsing)
        guard case .parsed(let bytes, _)? = all.first(where: { if case .parsed = $0 { return true }; return false })
        else { return XCTFail("no parsed event") }
        XCTAssertGreaterThan(bytes, 0)
        let modules = all.compactMap { if case .module(let name, _, _) = $0 { return name }; return nil }
        XCTAssertTrue(modules.contains("PackingList checks"), "\(modules)")
        let hashedFiles = Set(all.compactMap { event -> String? in
            if case .hashing(let file, let done, let size) = event, done == size { return file }
            return nil
        })
        XCTAssertFalse(hashedFiles.isEmpty, "every file hashed reports its end")
    }

    /// A cancelled QC stops ClairMeta.
    func testCancellingStopsTheRun() async throws {
        guard let path = ProcessInfo.processInfo.environment["ALPHASHARED_QC_SAMPLE"] else {
            throw XCTSkip("set ALPHASHARED_QC_SAMPLE to a DCP folder")
        }
        guard DCPValidator.resolvePython() != nil else { throw XCTSkip("no ClairMeta") }
        let task = Task {
            try await DCPValidator.validate(packageURL: URL(fileURLWithPath: path), deepAnalysis: false)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected a cancellation")
        } catch is CancellationError {
        }
    }
}

private final class EventLog: @unchecked Sendable {
    private var events: [ClairMetaProgress] = []
    private let lock = NSLock()
    func add(_ e: ClairMetaProgress) { lock.lock(); events.append(e); lock.unlock() }
    var all: [ClairMetaProgress] { lock.lock(); defer { lock.unlock() }; return events }
}
