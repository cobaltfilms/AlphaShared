import XCTest
import Compression
import AlphaSubCore
@testable import AlphaSubProjectIO
@testable import AlphaSubWaveform

/// A crafted `.alphasub` project neither crashes the spectrogram drawing nor
/// fills the disk or memory when opened (security review 2026-12-02, L-1).
final class CraftedProjectArchiveTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("project-archive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func document() -> SubtitleDocument {
        let cue = Subtitle(startTime: Timecode(totalFrames: 25, frameRate: .fps25),
                           endTime: Timecode(totalFrames: 75, frameRate: .fps25),
                           textBlocks: [TextBlock(segments: [TextSegment(text: "Demo line")])])
        return SubtitleDocument(tracks: [Track(name: "Demo", language: "en", subtitles: [cue],
                                               formatOrigin: nil, frameRate: .fps25)])
    }

    // MARK: Zip writing, by hand

    private func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
    private func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16 & 0xFFFF) }

    private func deflate(_ input: Data) -> Data {
        var output = Data(count: input.count + 1024)
        let written = output.withUnsafeMutableBytes { dst in
            input.withUnsafeBytes { src in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, dst.count,
                                          src.bindMemory(to: UInt8.self).baseAddress!, src.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        return output.prefix(written)
    }

    /// A zip of deflated entries whose stated sizes (and CRCs) are the
    /// caller's — so an entry can claim a few bytes and inflate to megabytes.
    private func zip(_ entries: [(name: String, data: Data, claimedSize: Int?)]) -> Data {
        zip(packed: entries.map { ($0.name, deflate($0.data), $0.claimedSize ?? $0.data.count, Int(CRC32.checksum($0.data))) })
    }

    /// Raw deflate of `count` zero bytes, streamed: nothing that size is held.
    private func deflatedZeros(_ count: Int) -> Data {
        var output = Data()
        let chunk = 1 << 20
        let zeros = [UInt8](repeating: 0, count: chunk)
        var buffer = [UInt8](repeating: 0, count: chunk)
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        _ = compression_stream_init(stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB)
        defer { compression_stream_destroy(stream) }
        var left = count
        zeros.withUnsafeBufferPointer { src in
            buffer.withUnsafeMutableBufferPointer { dst in
                while true {
                    let feed = min(left, chunk)
                    left -= feed
                    let finalize = left == 0
                    stream.pointee.src_ptr = src.baseAddress!
                    stream.pointee.src_size = feed
                    var status = COMPRESSION_STATUS_OK
                    repeat {
                        stream.pointee.dst_ptr = dst.baseAddress!
                        stream.pointee.dst_size = chunk
                        status = compression_stream_process(stream, finalize ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                        output.append(dst.baseAddress!, count: chunk - stream.pointee.dst_size)
                    } while status == COMPRESSION_STATUS_OK && (finalize || stream.pointee.src_size > 0)
                    if finalize || status != COMPRESSION_STATUS_OK { break }
                }
            }
        }
        return output
    }

    /// A zip of already-deflated entries: name, stream, stated size, CRC.
    private func zip(packed entries: [(name: String, packed: Data, size: Int, crc: Int)]) -> Data {
        var out: [UInt8] = []
        var directory: [UInt8] = []
        for entry in entries {
            let packed = entry.packed
            let name = Array(entry.name.utf8)
            let size = entry.size
            let crc = entry.crc
            let offset = out.count
            out += le32(0x0403_4B50) + le16(20) + le16(0) + le16(8) + le16(0) + le16(0) + le32(crc)
                + le32(packed.count) + le32(size) + le16(name.count) + le16(0) + name + [UInt8](packed)
            directory += le32(0x0201_4B50) + le16(20) + le16(20) + le16(0) + le16(8) + le16(0) + le16(0) + le32(crc)
                + le32(packed.count) + le32(size) + le16(name.count) + le16(0) + le16(0) + le16(0) + le16(0)
                + le32(0) + le32(offset) + name
        }
        let start = out.count
        out += directory
        out += le32(0x0605_4B50) + le16(0) + le16(0) + le16(entries.count) + le16(entries.count)
            + le32(directory.count) + le32(start) + le16(0)
        return Data(out)
    }

    private func project() throws -> Data { try JSONEncoder().encode(document()) }

    // MARK: Tests

    /// The archive is now read in memory instead of unpacked by `ditto`:
    /// what `ditto` writes must still open, unchanged.
    func testWhatTheAppWritesReadsBack() throws {
        let url = scratch.appendingPathComponent("demo.alphasub")
        let spectrogram = SpectrogramData(frames: 3, bins: 2, sampleRate: 16_000, hopSeconds: 0.02,
                                          minFrequency: 60, maxFrequency: 8_000,
                                          magnitudes: [1, 2, 3, 4, 5, 6], voiceness: [0, 0.5, 1])
        try ProjectArchive.write(document: document(),
                                 waveform: ProjectArchive.Waveform(samples: [0, 0.25, 1], duration: 3),
                                 spectrogram: spectrogram, to: url)
        let read = try ProjectArchive.read(from: url)
        XCTAssertEqual(read.document.tracks.first?.subtitles.first?.plainText, "Demo line")
        XCTAssertEqual(read.waveform?.samples, [0, 0.25, 1])
        XCTAssertEqual(read.spectrogram, spectrogram)
    }

    /// frames × bins of two values near 2^32 overflowed in the image code.
    func testSpectrogramWhoseGridOverflowsIsNotDrawn() throws {
        let huge = Int(UInt32.max)
        let data = SpectrogramData(frames: huge, bins: huge, sampleRate: 16_000, hopSeconds: 0.02,
                                   minFrequency: 60, maxFrequency: 8_000, magnitudes: [0], voiceness: [])
        XCTAssertNil(SpectrogramImage.make(from: data))
        XCTAssertNil(SpectrogramImage.makePyramid(from: data))

        // And from an archive: the header says so, the decoder declines it.
        func le32u(_ v: UInt32) -> [UInt8] { le32(Int(v)) }
        let header: [UInt8] = Array("ASSG".utf8) + le32u(1) + le32u(.max) + le32u(.max)
            + [UInt8](repeating: 0, count: 32) + le32u(0) + le32u(0)
        let url = scratch.appendingPathComponent("grid.alphasub")
        try zip([("project.json", try project(), nil), ("spectrogram.bin", Data(header), nil)]).write(to: url)
        let read = try ProjectArchive.read(from: url)
        XCTAssertNil(read.spectrogram)
    }

    /// `ditto -x` inflated every entry to whatever its stream produced,
    /// whatever the archive claimed: 50 MB from a 51 KB file claiming 1 000
    /// bytes, and nothing bounded the total.
    func testAnEntryInflatingPastItsCapIsNotReturned() throws {
        let bomb = zip([("project.json", try project(), nil),
                        ("waveform.bin", Data(count: 8 << 20), 1_000)])
        let capped = try ProjectZip.read(["project.json": 1 << 20, "waveform.bin": 1 << 20], from: bomb,
                                         maxTotalBytes: 2 << 20)
        XCTAssertEqual(capped.tooLarge, ["waveform.bin"])
        XCTAssertNil(capped.entries["waveform.bin"])
        XCTAssertNotNil(capped.entries["project.json"])
        // Within the caps, the same archive reads.
        let read = try ProjectZip.read(["project.json": 16 << 20, "waveform.bin": 16 << 20], from: bomb,
                                       maxTotalBytes: 32 << 20)
        XCTAssertEqual(read.entries["waveform.bin"]?.count, 8 << 20)
        XCTAssertTrue(read.tooLarge.isEmpty)
    }

    func testTheTotalIsCappedAcrossEntries() throws {
        let archive = zip([("project.json", Data(count: 3 << 20), nil),
                           ("waveform.bin", Data(count: 3 << 20), nil),
                           ("spectrogram.bin", Data(count: 3 << 20), nil)])
        let read = try ProjectZip.read(["project.json": 4 << 20, "waveform.bin": 4 << 20, "spectrogram.bin": 4 << 20],
                                       from: archive, maxTotalBytes: 8 << 20)
        XCTAssertEqual(read.entries.values.reduce(0) { $0 + $1.count }, 6 << 20)
        XCTAssertEqual(read.tooLarge.count, 1)
    }

    /// The real caps: a project file past 64 MB does not open; a cache past
    /// 256 MB is dropped and the project opens without it. Zeros deflate a
    /// thousandfold, so the archive itself is small.
    func testTheProjectCapIsFatalAndTheCacheCapIsNot() throws {
        let bigCache = scratch.appendingPathComponent("big-cache.alphasub")
        let json = try project()
        let cacheSize = ProjectArchive.maxCacheBytes + 1
        try zip(packed: [("project.json", deflate(json), json.count, Int(CRC32.checksum(json))),
                         ("spectrogram.bin", deflatedZeros(cacheSize), cacheSize, 0)]).write(to: bigCache)
        let read = try ProjectArchive.read(from: bigCache)
        XCTAssertEqual(read.document.tracks.count, 1)
        XCTAssertNil(read.spectrogram)

        let bigProject = scratch.appendingPathComponent("big-project.alphasub")
        let projectSize = ProjectArchive.maxProjectBytes + 1
        try zip(packed: [("project.json", deflatedZeros(projectSize), projectSize, 0)]).write(to: bigProject)
        XCTAssertThrowsError(try ProjectArchive.read(from: bigProject)) { error in
            guard case ProjectZip.ZipError.tooLarge = error else { return XCTFail("\(error)") }
        }
    }

    /// Only the three known entries are read; anything else in the archive
    /// is never inflated, and a damaged entry is an error, not a crash.
    func testOtherEntriesAreIgnoredAndDamageIsAnError() throws {
        let url = scratch.appendingPathComponent("extra.alphasub")
        try zip([("project.json", try project(), nil),
                 ("huge.bin", Data(count: 32 << 20), nil)]).write(to: url)
        XCTAssertEqual(try ProjectArchive.read(from: url).document.tracks.count, 1)

        var damaged = [UInt8](try Data(contentsOf: url))
        damaged[50] ^= 0xFF                                         // inside project.json's stream
        let bad = scratch.appendingPathComponent("damaged.alphasub")
        try Data(damaged).write(to: bad)
        XCTAssertThrowsError(try ProjectArchive.read(from: bad))

        let notZip = scratch.appendingPathComponent("not-a-zip.alphasub")
        try Data("{}".utf8).write(to: notZip)
        XCTAssertThrowsError(try ProjectArchive.read(from: notZip))
    }
}
