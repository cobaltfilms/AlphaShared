import XCTest
@testable import AlphaSubDCPPlayback

/// Guards the two decode properties playback depends on: that the thread count
/// never changes the PIXELS (Grok's intra-frame multithreaded T1 decode has a
/// history of misbehaving on DCI Part-1 streams), and that we know what
/// full-resolution decode actually costs before choosing a preview reduce.
///
/// Skips when the sample DCP or grk_decompress isn't on the machine.
final class DecodeIntegrityTests: XCTestCase {

    private var sampleMXF: URL? {
        let candidates = [
            // The multi-reel package the glitches were reported on (2026-07-30).
            PrivateFixtures.fixture("reels-picture-a.mxf").path,
            PrivateFixtures.fixture("short-iop-picture.mxf").path,
            PrivateFixtures.fixture("short-smpte-picture.mxf").path,
        ]
        return candidates.map(URL.init(fileURLWithPath:))
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// -H N must produce byte-identical output to -H 1. A mismatch means the
    /// multithreaded T1 path is corrupting tiles — visible as smeared bands
    /// across the picture, with no crash and no error.
    func testThreadCountDoesNotChangePixels() throws {
        guard let url = sampleMXF else { throw XCTSkip("No sample DCP on this machine.") }
        let single = GrokDecoder(threadCount: 1)
        guard single.isAvailable else { throw XCTSkip("grk_decompress not installed.") }
        let reader = try MXFPictureReader(url: url)
        let count = try reader.frameCount()

        for (label, index) in [("first", 0), ("mid", count / 2), ("late", min(count - 1, 200))] {
            let cs = try reader.codestream(at: index)
            for reduce in [0, 1] {
                let ref = try single.decodeToPlanar(cs, reduce: reduce)
                for threads in [2, 4, 8] {
                    let multi = try GrokDecoder(threadCount: threads)
                        .decodeToPlanar(cs, reduce: reduce)
                    XCTAssertEqual(multi.planarData, ref.planarData,
                        "frame \(index) (\(label)), reduce \(reduce): -H \(threads) differs from -H 1")
                    XCTAssertEqual(multi.info.width, ref.info.width)
                    XCTAssertEqual(multi.info.height, ref.info.height)
                }
            }
        }
    }

    /// Prints the per-frame decode cost at full resolution and at preview
    /// reduce, single- and multi-threaded. Not an assertion — the numbers pick
    /// the default reduce level for playback (24 fps needs the full-res cost
    /// divided by the concurrent-decode count to sit under ~42 ms).
    func testFullResolutionDecodeCost() throws {
        guard let url = sampleMXF else { throw XCTSkip("No sample DCP on this machine.") }
        guard GrokDecoder().isAvailable else { throw XCTSkip("grk_decompress not installed.") }
        let reader = try MXFPictureReader(url: url)
        let cs = try reader.codestream(at: 30)

        for threads in [1, 2, 4] {
            let decoder = GrokDecoder(threadCount: threads)
            for reduce in [0, 1] {
                _ = try decoder.decodeToPlanar(cs, reduce: reduce)   // warm
                let t0 = ProcessInfo.processInfo.systemUptime
                let runs = 5
                var geom = ""
                for _ in 0..<runs {
                    let f = try decoder.decodeToPlanar(cs, reduce: reduce)
                    geom = "\(f.info.width)x\(f.info.height)"
                }
                let ms = (ProcessInfo.processInfo.systemUptime - t0) / Double(runs) * 1000
                print(String(format: "DECODE -H %d reduce %d (%@): %.1f ms/frame",
                             threads, reduce, geom, ms))
            }
        }
    }
}
