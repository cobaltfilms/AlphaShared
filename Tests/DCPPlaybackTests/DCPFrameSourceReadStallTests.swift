import XCTest
@testable import AlphaSubDCPPlayback

/// A read from a file server can take a second. It used to be made on the
/// frame source's own actor, so for that second the source answered nothing:
/// the display loop's request for the frame due on screen — decoded long
/// before, in the cache — waited behind the read of a frame far ahead, and the
/// picture stuttered whenever the server was busy (measured on 2026-12-01:
/// 24 ms a frame and stalls up to 1.3 s, on a link that pinged in 0.4 ms).
final class DCPFrameSourceReadStallTests: XCTestCase {

    /// The first picture reel of the demo package ("A Quiet Sea", made for
    /// screenshots), kept as `demo-dcp/film` in ALPHASHARED_FIXTURES.
    private var sampleMXF: URL? {
        let demo = PrivateFixtures.fixture("demo-dcp/film")
        let found = (try? FileManager.default.subpathsOfDirectory(atPath: demo.path))?
            .filter { $0.hasSuffix(".mxf") && ($0 as NSString).lastPathComponent.hasPrefix("j2c_") }
            .sorted().first
        return found.map { demo.appendingPathComponent($0) }
    }

    private func makeSource() async throws -> DCPFrameSource {
        guard let url = sampleMXF else { throw XCTSkip("No sample DCP MXF.") }
        let source = try DCPFrameSource(pictureURL: url)
        guard await source.isAvailable else { throw XCTSkip("grk_decompress not installed.") }
        return source
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var indices: [Int] = []
        func note(_ index: Int) { lock.withLock { indices.append(index) } }
        var read: [Int] { lock.withLock { indices } }
    }

    func testASlowReadDoesNotHoldUpAFrameAlreadyDecoded() async throws {
        let source = try await makeSource()
        let first = try await source.frame(at: 0)            // decoded, in the cache

        await source.setReadDelayForTesting { _ in 0.6 }     // the server goes slow
        await source.prefetch(around: 40, ahead: 5, behind: 0)
        try await Task.sleep(nanoseconds: 80_000_000)        // a read is now under way

        let asked = Date()
        let again = try await source.frame(at: 0)
        let waited = Date().timeIntervalSince(asked)
        XCTAssertTrue(first.pixelBuffer === again.pixelBuffer)
        XCTAssertLessThan(waited, 0.1, "a cached frame waited \(Int(waited * 1000)) ms behind a read")

        await source.setReadDelayForTesting(nil)
        await source.flush()
    }

    /// After a jump, the frames queued for the old position are not read
    /// first: the one now wanted would arrive after all of them.
    func testReadsQueuedForCancelledFramesAreSkipped() async throws {
        let source = try await makeSource()
        let counter = Counter()
        await source.setReadDelayForTesting { index in counter.note(index); return 0.15 }

        await source.prefetch(around: 20, ahead: 9, behind: 0)   // ten frames queued: 1.5 s of reading
        try await Task.sleep(nanoseconds: 40_000_000)
        await source.flush()                                     // the jump: all of them cancelled

        let asked = Date()
        _ = try await source.frame(at: 60)
        let waited = Date().timeIntervalSince(asked)
        XCTAssertLessThan(waited, 0.9, "the wanted frame waited \(Int(waited * 1000)) ms behind stale reads")
        XCTAssertLessThanOrEqual(counter.read.filter { $0 != 60 }.count, 2,
                                 "stale frames read: \(counter.read)")
        XCTAssertTrue(counter.read.contains(60))

        await source.setReadDelayForTesting(nil)
        await source.flush()
    }

    /// Reads still come one at a time — the file handle is not safe to share —
    /// and in the order the frames were armed, so that a look-ahead reads the
    /// file forwards (the tasks that decode them start in any order).
    func testReadsStaySerialAndInOrder() async throws {
        let source = try await makeSource()
        let counter = Counter()
        let overlap = Overlap()
        await source.setReadDelayForTesting { index in
            counter.note(index)
            overlap.enter(); Thread.sleep(forTimeInterval: 0.004); overlap.leave()
            return 0
        }
        await source.prefetch(around: 30, ahead: 23, behind: 0)
        for index in 30...53 { _ = try await source.frame(at: index) }
        XCTAssertEqual(counter.read, Array(30...53))
        XCTAssertFalse(overlap.seen, "two reads were under way at once")
        await source.setReadDelayForTesting(nil)
        await source.flush()
    }

    private final class Overlap: @unchecked Sendable {
        private let lock = NSLock()
        private var inside = 0
        private var overlapped = false
        func enter() { lock.withLock { inside += 1; if inside > 1 { overlapped = true } } }
        func leave() { lock.withLock { inside -= 1 } }
        var seen: Bool { lock.withLock { overlapped } }
    }
}
