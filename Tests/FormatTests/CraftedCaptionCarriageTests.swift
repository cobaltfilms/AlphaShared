import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// Crafted MXF caption files and imported cue times far from zero neither
/// trap nor allocate without bound (security review 2026-12-02, L-1).
final class CraftedCaptionCarriageTests: XCTestCase {

    private func file(_ bytes: [UInt8], _ ext: String = "mxf") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("crafted-\(UUID().uuidString).\(ext)")
        try Data(bytes).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func track(_ rate: FrameRate, _ cues: [(Int64, Int64)]) -> Track {
        Track(name: "t", language: "", subtitles: cues.map { s, e in
            Subtitle(startTime: Timecode(totalFrames: s, frameRate: rate), endTime: Timecode(totalFrames: e, frameRate: rate),
                     textBlocks: [TextBlock(segments: [TextSegment(text: "x")])])
        }, formatOrigin: nil, frameRate: rate)
    }

    /// An eight-byte BER length of Int.max overflowed `p + length`.
    func testBERLengthOfIntMaxIsNotAnOverflow() throws {
        let partitionKey: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x02, 0x05, 0x01, 0x01, 0x0D, 0x01, 0x02, 0x01, 0x01, 0x02, 0x04, 0x00]
        let url = try file(partitionKey + [0x88, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF] + [UInt8](repeating: 0, count: 64))
        XCTAssertThrowsError(try MXFCaptionCarriage.info(of: url))
        XCTAssertThrowsError(try MXFCaptionCarriage.extract(from: url))
    }

    /// KAG fill is allocated up to one KAG long: a KAG of 2^32 − 1 in the
    /// partition pack was a 4 GB fill. The committed synthetic fixture with
    /// its header partition's KAG (offset 24) rewritten.
    func testHugeKAGIsRefused() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/prores_pcm_25fps.mxf")
        var bytes = [UInt8](try Data(contentsOf: fixture))
        XCTAssertEqual(Array(bytes[24..<28]), [0, 0, 2, 0], "the header partition's KAG is where this test expects")
        bytes.replaceSubrange(24..<28, with: [0xFF, 0xFF, 0xFF, 0xFF])
        let source = try file(bytes)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("embedded-\(UUID().uuidString).mxf")
        defer { try? FileManager.default.removeItem(at: destination) }
        XCTAssertThrowsError(try MXFCaptionCarriage.embed(track(.fps25, [(12, 18)]), from: source, to: destination))
    }

    /// A cue an imported file placed at hour 200 overflowed the CDP's BCD
    /// hour digits; negative times trapped the conversion.
    func testFarAndNegativeCueTimesEncode() throws {
        for start: Int64 in [200 * 3600 * 30, 9_999 * 3600 * 30, -300] {
            let cdp = CDP.build(triplets: [], rate: .fps29_97_ndf, sequence: 0,
                                timecode: Timecode(totalFrames: start, frameRate: .fps29_97_ndf))
            XCTAssertFalse(cdp.isEmpty)
        }
        let mcc = try MCCExporter.export([track(.fps29_97_ndf, [(200 * 3600 * 30, 200 * 3600 * 30 + 60)])])
        XCTAssertFalse(mcc.isEmpty)
    }

    /// One frame record is built per frame between the first caption byte and
    /// the last: two cues a hundred billion hours apart asked for 16 PB.
    func testCaptionSpanIsCapped() {
        let rate = FrameRate.fps29_97_ndf
        let far = Int64(CEACaptionEncoder.maxSpanHours + 1) * 3600 * 30
        let spread = track(rate, [(30, 60), (far, far + 60)])
        XCTAssertThrowsError(try CEACaptionEncoder.frames(for: spread, rate: rate)) { error in
            guard case CEACaptionEncoder.EncodeError.spanTooLong = error else {
                return XCTFail("expected spanTooLong, got \(error)")
            }
        }
        XCTAssertThrowsError(try MCCExporter.export([spread]))
        // An hour apart is fine.
        XCTAssertNoThrow(try CEACaptionEncoder.frames(for: track(rate, [(30, 60), (108_000, 108_060)]), rate: rate))
    }
}
