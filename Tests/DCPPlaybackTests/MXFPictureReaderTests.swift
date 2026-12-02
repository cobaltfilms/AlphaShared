import XCTest
import CoreGraphics
@testable import AlphaSubDCPPlayback

/// End-to-end foundation test for Grok-based DCP playback: index the picture
/// frames of a real DCP MXF and decode one frame through grk_decompress.
///
/// Skips gracefully when the sample DCP or grk_decompress isn't present (CI),
/// so it acts as a local integration check without breaking headless runs.
final class MXFPictureReaderTests: XCTestCase {

    /// A real unencrypted DCP picture MXF on the dev machine. Kept out of the
    /// repo (too large); the test no-ops when absent.
    private var sampleMXF: URL? {
        let candidates = [
            PrivateFixtures.fixture("short-iop-picture.mxf").path,
            PrivateFixtures.fixture("short-smpte-picture.mxf").path,
        ]
        return candidates.map(URL.init(fileURLWithPath:))
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func testIndexesPictureFrames() throws {
        guard let url = sampleMXF else {
            throw XCTSkip("No sample DCP picture MXF on this machine.")
        }
        let reader = try MXFPictureReader(url: url)
        let count = try reader.frameCount()
        XCTAssertGreaterThan(count, 24, "A real reel should have many frames.")

        // Every indexed frame must be a complete J2K codestream: SOC…EOC.
        let first = try reader.codestream(at: 0)
        XCTAssertEqual(Array(first.prefix(2)), [0xFF, 0x4F], "frame 0 must start with SOC")
        XCTAssertEqual(Array(first.suffix(2)), [0xFF, 0xD9], "frame 0 must end with EOC")

        let mid = try reader.codestream(at: count / 2)
        XCTAssertEqual(Array(mid.prefix(2)), [0xFF, 0x4F])
        XCTAssertEqual(Array(mid.suffix(2)), [0xFF, 0xD9])

        XCTAssertThrowsError(try reader.codestream(at: count)) { error in
            guard case MXFPictureReader.ReaderError.frameOutOfRange = error else {
                return XCTFail("expected frameOutOfRange, got \(error)")
            }
        }
    }

    func testGrokDecodesRealFrame() throws {
        guard let url = sampleMXF else {
            throw XCTSkip("No sample DCP picture MXF on this machine.")
        }
        let decoder = GrokDecoder()
        guard decoder.isAvailable else {
            throw XCTSkip("grk_decompress not installed (brew install grokj2k).")
        }
        let reader = try MXFPictureReader(url: url)
        let codestream = try reader.codestream(at: 30)   // a settled frame

        let image = try decoder.decodeToCGImage(codestream)
        // DCI-2K picture; height 858 for 2.39:1 within a 2048×1080 container,
        // but assert loosely — different reels/containers vary.
        XCTAssertEqual(image.width, 2048, "DCI-2K width")
        XCTAssertGreaterThan(image.height, 100)
        XCTAssertGreaterThanOrEqual(image.bitsPerComponent, 8)
    }

    func testSIZParse() throws {
        guard let url = sampleMXF else {
            throw XCTSkip("No sample DCP picture MXF on this machine.")
        }
        let reader = try MXFPictureReader(url: url)
        let info = try J2KCodestreamInfo(codestream: try reader.codestream(at: 0))
        XCTAssertEqual(info.width, 2048)
        XCTAssertGreaterThan(info.height, 100)
        XCTAssertEqual(info.componentCount, 3, "XYZ")
        XCTAssertEqual(info.precision, 12, "DCI 12-bit")
        XCTAssertEqual(info.bytesPerSample, 2)
    }

    func testGrokFastPlanarDecode() throws {
        guard let url = sampleMXF else {
            throw XCTSkip("No sample DCP picture MXF on this machine.")
        }
        let decoder = GrokDecoder()
        guard decoder.isAvailable else {
            throw XCTSkip("grk_decompress not installed.")
        }
        let reader = try MXFPictureReader(url: url)
        let frame = try decoder.decodeToPlanar(try reader.codestream(at: 30))
        XCTAssertEqual(frame.info.componentCount, 3)
        XCTAssertEqual(frame.planarData.count, frame.info.planarByteCount)
        XCTAssertEqual(frame.planarData.count, frame.info.width * frame.info.height * 3 * 2)
    }
}
