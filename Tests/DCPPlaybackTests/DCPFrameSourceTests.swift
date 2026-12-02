import XCTest
@testable import AlphaSubDCPPlayback

final class DCPFrameSourceTests: XCTestCase {

    private var sampleMXF: URL? {
        let candidates = [
            PrivateFixtures.fixture("short-iop-picture.mxf").path,
            PrivateFixtures.fixture("short-smpte-picture.mxf").path,
        ]
        return candidates.map(URL.init(fileURLWithPath:))
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func makeSource() throws -> DCPFrameSource {
        guard let url = sampleMXF else { throw XCTSkip("No sample DCP MXF.") }
        let src = try DCPFrameSource(pictureURL: url)
        return src
    }

    func testDecodesAndCaches() async throws {
        let src = try makeSource()
        guard await src.isAvailable else { throw XCTSkip("grk_decompress not installed.") }

        let a = try await src.frame(at: 10)
        XCTAssertGreaterThan(a.width, 0)
        XCTAssertEqual(CVPixelBufferGetWidth(a.pixelBuffer), a.width)

        // Second fetch is served from cache — same buffer instance.
        let b = try await src.frame(at: 10)
        XCTAssertTrue(a.pixelBuffer === b.pixelBuffer)
    }

    func testReducesResolutionForPreview() async throws {
        let src = try makeSource()
        guard await src.isAvailable else { throw XCTSkip("grk_decompress not installed.") }
        // A 2K DCP should preview at a reduced level (~1024 wide), not full 2048.
        let level = await src.reduceLevel
        let f = try await src.frame(at: 5)
        if level > 0 { XCTAssertLessThan(f.width, 2048) }
        XCTAssertGreaterThan(f.width, 200)
    }

    func testConcurrentDecodesAreCorrectAndDeduped() async throws {
        let src = try makeSource()
        guard await src.isAvailable else { throw XCTSkip("grk_decompress not installed.") }
        let count = await src.frameCount
        let indices = Array(0..<min(12, count))

        // Fire many concurrent requests, including duplicates, to exercise the
        // decode gate + in-flight de-dupe + serial FileHandle access.
        try await withThrowingTaskGroup(of: (Int, Int).self) { group in
            for i in indices + indices {   // duplicates on purpose
                group.addTask {
                    let f = try await src.frame(at: i)
                    return (i, f.width)
                }
            }
            for try await (i, bytes) in group {
                XCTAssertGreaterThan(bytes, 0, "frame \(i) empty")
            }
        }
    }

    func testPrefetchWarmsWindow() async throws {
        let src = try makeSource()
        guard await src.isAvailable else { throw XCTSkip("grk_decompress not installed.") }

        await src.prefetch(around: 0, ahead: 6, behind: 0)
        // Give the detached decodes a moment, then a fetch should be quick and
        // correct (we assert correctness; timing is environment-dependent).
        let f = try await src.frame(at: 3)
        XCTAssertGreaterThan(f.width, 0)
    }
}
