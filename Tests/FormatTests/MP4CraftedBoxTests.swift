import XCTest
@testable import AlphaSubFormats

/// Box sizes an MP4 states are checked against the bytes present (security
/// review 2026-12-01, L6). A 64-bit size past Int.max trapped in Int(_:).
///
/// And the rest of the file's say-so (security review 2026-12-02, L-1):
/// nesting depth, sample-table counts and chunk offsets.
final class MP4CraftedBoxTests: XCTestCase {

    func testLargeSizePastTheDataIsMalformedNotATrap() {
        let box: [UInt8] = [0, 0, 0, 1] + Array("free".utf8) + [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xF0]
        XCTAssertThrowsError(try MP4Box.parse(box))
        let short: [UInt8] = [0xFF, 0xFF, 0xFF, 0xF0] + Array("free".utf8)
        XCTAssertThrowsError(try MP4Box.parse(short))
    }

    // MARK: Whole files

    private func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    private func be64(_ v: UInt64) -> [UInt8] { be32(UInt32(v >> 32)) + be32(UInt32(v & 0xFFFF_FFFF)) }
    private func box(_ type: String, _ body: [UInt8]) -> [UInt8] { be32(UInt32(8 + body.count)) + Array(type.utf8) + body }

    /// A minimal one-track H.264 MP4 whose pieces each test can swap out.
    private func mp4(mdhd: [UInt8]? = nil, chunkOffsetBox: [UInt8]? = nil, extraStbl: [UInt8] = []) -> [UInt8] {
        let hdlr = box("hdlr", be32(0) + be32(0) + Array("vide".utf8) + [UInt8](repeating: 0, count: 12))
        let mdhdBox = box("mdhd", mdhd ?? (be32(0) + be32(0) + be32(0) + be32(25000) + be32(2000) + be32(0)))
        let avcC = box("avcC", [1, 0x64, 0, 0x1F, 0xFF, 0xE0, 0])
        let entry = be32(UInt32(8 + 78 + avcC.count)) + Array("avc1".utf8) + [UInt8](repeating: 0, count: 78) + avcC
        let stsd = box("stsd", be32(0) + be32(1) + entry)
        let stsz = box("stsz", be32(0) + be32(16) + be32(2))
        let stts = box("stts", be32(0) + be32(1) + be32(2) + be32(1000))
        let stsc = box("stsc", be32(0) + be32(1) + be32(1) + be32(2) + be32(1))
        let co = chunkOffsetBox ?? box("stco", be32(0) + be32(1) + be32(0))
        let stbl = box("stbl", stsd + stsz + stts + stsc + co + extraStbl)
        let trak = box("trak", box("mdia", hdlr + mdhdBox + box("minf", stbl)))
        return box("ftyp", Array("isom".utf8) + be32(0)) + box("moov", trak) + box("mdat", [UInt8](repeating: 0, count: 64))
    }

    private func file(_ bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("crafted-\(UUID().uuidString).mp4")
        try Data(bytes).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testTheBuilderIsAValidFile() throws {
        XCTAssertEqual(try H264CaptionCarriage.info(of: file(mp4())).frames, 2)
    }

    /// `trak` inside `trak`, thousands deep: one stack frame and one copy of
    /// the rest of the file per level.
    func testDeepNestingIsRefused() throws {
        var inner: [UInt8] = []
        for _ in 0..<5_000 { inner = box("trak", inner) }
        let url = try file(box("ftyp", [0, 0, 0, 0]) + box("moov", inner))
        XCTAssertThrowsError(try H264CaptionCarriage.info(of: url))
    }

    func testTopLevelSizesPastTheFileAreRefused() throws {
        // A 64-bit size of Int.max overflowed `i + size`; 2^64 − 1 trapped Int(_:).
        for size in [UInt64(Int.max), .max] {
            let url = try file(box("ftyp", [0, 0, 0, 0]) + be32(1) + Array("free".utf8) + be64(size))
            XCTAssertThrowsError(try H264CaptionCarriage.info(of: url))
        }
        // A moov with a 64-bit size of 8: shorter than its own header.
        let url = try file(box("ftyp", [0, 0, 0, 0]) + be32(1) + Array("moov".utf8) + be64(8))
        XCTAssertThrowsError(try H264CaptionCarriage.info(of: url))
    }

    func testShortMediaHeaderIsRefused() throws {
        XCTAssertThrowsError(try H264CaptionCarriage.info(of: file(mp4(mdhd: []))))
        XCTAssertThrowsError(try H264CaptionCarriage.info(of: file(mp4(mdhd: [1] + [UInt8](repeating: 0, count: 19)))))
    }

    /// Each 8-byte ctts entry may claim 2^32 − 1 samples, and the loop spun
    /// that many times whatever the track held: 1 MB of them was about 37
    /// hours. And a stated entry count past the box spun just the same.
    func testCompositionOffsetCountsAreBoundedByTheSamples() throws {
        var ctts = be32(0) + be32(4_096)
        for _ in 0..<4_096 { ctts += be32(0xFFFF_FFFF) + be32(0) }
        let lying = be32(0) + be32(0xFFFF_FFFF) + be32(0xFFFF_FFFF) + be32(0)
        for body in [ctts, lying] {
            let url = try file(mp4(extraStbl: box("ctts", body)))
            let started = Date()
            XCTAssertEqual(try H264CaptionCarriage.info(of: url).frames, 2)
            XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        }
    }

    /// A co64 chunk offset past Int.max trapped; one near it overflowed the sum.
    func testChunkOffsetsPastTheFileAreRefused() throws {
        for offset in [UInt64.max, UInt64(Int.max)] {
            let url = try file(mp4(chunkOffsetBox: box("co64", be32(0) + be32(1) + be64(offset))))
            XCTAssertThrowsError(try H264CaptionCarriage.extract(from: url))
        }
    }
}
