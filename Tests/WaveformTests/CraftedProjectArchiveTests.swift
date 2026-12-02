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
        var out: [UInt8] = []
        var directory: [UInt8] = []
        for entry in entries {
            let packed = deflate(entry.data)
            let name = Array(entry.name.utf8)
            let size = entry.claimedSize ?? entry.data.count
            let crc = Int(CRC32.checksum(entry.data))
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
    func testAnEntryInflatingPastTheCapIsRefused() throws {
        let bomb = zip([("project.json", try project(), nil),
                        ("waveform.bin", Data(count: 8 << 20), 1_000)])
        XCTAssertThrowsError(try ProjectZip.read(["project.json", "waveform.bin"], from: bomb,
                                                 maxEntryBytes: 1 << 20, maxTotalBytes: 4 << 20)) { error in
            guard case ProjectZip.ZipError.tooLarge = error else { return XCTFail("\(error)") }
        }
        // Within the caps, the same archive reads.
        let read = try ProjectZip.read(["project.json", "waveform.bin"], from: bomb,
                                       maxEntryBytes: 16 << 20, maxTotalBytes: 32 << 20)
        XCTAssertEqual(read["waveform.bin"]?.count, 8 << 20)
    }

    func testTheTotalIsCappedAcrossEntries() throws {
        let archive = zip([("project.json", Data(count: 3 << 20), nil),
                           ("waveform.bin", Data(count: 3 << 20), nil),
                           ("spectrogram.bin", Data(count: 3 << 20), nil)])
        XCTAssertThrowsError(try ProjectZip.read(["project.json", "waveform.bin", "spectrogram.bin"], from: archive,
                                                 maxEntryBytes: 4 << 20, maxTotalBytes: 8 << 20))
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
