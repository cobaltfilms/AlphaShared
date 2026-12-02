import XCTest
import AlphaSubCore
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

    // MARK: Sample tables that point at the same bytes (re-review)

    /// One track's sample table: stsz, stts, stsc and stco given whole.
    private func table(_ type: String, entry: [UInt8], sizes: [UInt8], stsc: [UInt8], offsets: [UInt8]) -> [UInt8] {
        let sampleEntry = be32(UInt32(8 + 78 + entry.count)) + Array(type.utf8) + [UInt8](repeating: 0, count: 78) + entry
        let count = (sizes.count >= 12 ? sizes[8..<12].reduce(UInt32(0)) { $0 << 8 | UInt32($1) } : 0)
        return box("stbl", box("stsd", be32(0) + be32(1) + sampleEntry) + box("stsz", sizes)
                   + box("stts", be32(0) + be32(1) + be32(count) + be32(1001)) + box("stsc", stsc) + box("stco", offsets))
    }

    private func trak(_ handler: String, _ stbl: [UInt8], timescale: UInt32 = 30000) -> [UInt8] {
        let hdlr = box("hdlr", be32(0) + be32(0) + Array(handler.utf8) + [UInt8](repeating: 0, count: 12))
        let mdhd = box("mdhd", be32(0) + be32(0) + be32(0) + be32(timescale) + be32(2002) + be32(0))
        return box("trak", box("mdia", hdlr + mdhd + box("minf", stbl)))
    }

    private let avcC: [UInt8] = [0, 0, 0, 15] + Array("avcC".utf8) + [1, 0x64, 0, 0x1F, 0xFF, 0xE0, 0]

    /// A file whose `moov` is built twice: once to learn its size, once with
    /// the chunk offsets pointing at `mdat`.
    private func movie(prefix: [UInt8] = [], moov: (UInt32) -> [UInt8], mdat: [UInt8]) -> [UInt8] {
        let head = box("ftyp", Array("isom".utf8) + be32(0)) + prefix
        let offset = UInt32(head.count + moov(0).count + 8)
        return head + moov(offset) + box("mdat", mdat)
    }

    /// One H.264 sample of `size` bytes: a single slice NAL.
    private func sample(_ size: Int) -> [UInt8] { be32(UInt32(size - 4)) + [0x41] + [UInt8](repeating: 0, count: size - 5) }

    /// 2 000 chunks, each one 1 MB sample, all at the same offset of a 1 MB
    /// file: the caption reader walked 2 GB, and quadratic work like it took
    /// six minutes. The samples together must fit in the file.
    func testSamplesLargerThanTheFileAreRefused() throws {
        let n = 2_000, size = 1 << 20
        let bytes = movie(moov: { off in
            box("moov", self.trak("vide", self.table("avc1", entry: self.avcC,
                sizes: self.be32(0) + self.be32(UInt32(size)) + self.be32(UInt32(n)),
                stsc: self.be32(0) + self.be32(1) + self.be32(1) + self.be32(1) + self.be32(1),
                offsets: self.be32(0) + self.be32(UInt32(n)) + Array((0..<n).map { _ in self.be32(off) }.joined()))))
        }, mdat: sample(size))
        let url = try file(bytes)
        let started = Date()
        XCTAssertThrowsError(try H264CaptionCarriage.extract(from: url))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    /// 20 000 chunks and 10 000 stsc entries, none of which applies: the run
    /// for each chunk was searched for over the whole table.
    func testChunkRunsAreFoundWithoutRescanningTheTable() throws {
        let chunks = 20_000, entries = 10_000
        let stsc = be32(0) + be32(UInt32(entries)) + Array((0..<entries).map { _ in self.be32(0xFFFF_FFFF) + self.be32(1) + self.be32(1) }.joined())
        let bytes = movie(moov: { off in
            box("moov", self.trak("vide", self.table("avc1", entry: self.avcC,
                sizes: self.be32(0) + self.be32(16) + self.be32(2), stsc: stsc,
                offsets: self.be32(0) + self.be32(UInt32(chunks)) + Array((0..<chunks).map { _ in self.be32(off) }.joined()))))
        }, mdat: sample(16) + sample(16))
        let url = try file(bytes)
        let started = Date()
        _ = try? H264CaptionCarriage.extract(from: url)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    /// A second track whose chunks all sit at offset 0: every chunk was
    /// copied, so a small file wrote hundreds of megabytes, and the offsets
    /// passed what a 32-bit stco holds (`UInt32(_:)` trapped).
    func testEmbeddingRefusesOverlappingChunks() throws {
        let cue = Subtitle(startTime: Timecode(totalFrames: 0, frameRate: .fps29_97_ndf),
                           endTime: Timecode(totalFrames: 1, frameRate: .fps29_97_ndf),
                           textBlocks: [TextBlock(segments: [TextSegment(text: "x")])])
        let track = Track(name: "t", language: "", subtitles: [cue], formatOrigin: nil, frameRate: .fps29_97_ndf)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("embedded-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: destination) }

        // 300 chunks of 1 MB (more than the file), then 4 of 64 KB (less,
        // but on top of each other).
        for (m, size) in [(300, 1 << 20), (4, 64 << 10)] {
        let bytes = movie(prefix: box("uuid", [UInt8](repeating: 0, count: 1 << 20)), moov: { off in
            let video = self.trak("vide", self.table("avc1", entry: self.avcC,
                sizes: self.be32(0) + self.be32(16) + self.be32(2),
                stsc: self.be32(0) + self.be32(1) + self.be32(1) + self.be32(2) + self.be32(1),
                offsets: self.be32(0) + self.be32(1) + self.be32(off)))
            let audio = self.trak("soun", self.table("sowt", entry: [],
                sizes: self.be32(0) + self.be32(UInt32(size)) + self.be32(UInt32(m)),
                stsc: self.be32(0) + self.be32(1) + self.be32(1) + self.be32(1) + self.be32(1),
                offsets: self.be32(0) + self.be32(UInt32(m)) + Array((0..<m).map { _ in self.be32(0) }.joined())), timescale: 48_000)
            return box("moov", video + audio)
        }, mdat: sample(16) + sample(16))
        let url = try file(bytes)
        XCTAssertThrowsError(try H264CaptionCarriage.embed(track, from: url, to: destination), "\(m) × \(size)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }

        // The same file without the second track's overlap embeds.
        let fine = movie(moov: { off in
            box("moov", self.trak("vide", self.table("avc1", entry: self.avcC,
                sizes: self.be32(0) + self.be32(16) + self.be32(2),
                stsc: self.be32(0) + self.be32(1) + self.be32(1) + self.be32(2) + self.be32(1),
                offsets: self.be32(0) + self.be32(1) + self.be32(off))))
        }, mdat: sample(16) + sample(16))
        XCTAssertNoThrow(try H264CaptionCarriage.embed(track, from: try file(fine), to: destination))
    }
}
