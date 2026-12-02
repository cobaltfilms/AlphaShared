import XCTest
import Compression
import AlphaSubCore
@testable import AlphaSubFormats

/// The XLSX importer reads its own export back, and a crafted workbook can
/// neither crash it nor make it allocate without bound (security review
/// 2026-12-02, L-1).
final class XLSXCraftedArchiveTests: XCTestCase {

    private func cue(_ start: Int64, _ end: Int64, _ text: String, italic: Bool = false) -> Subtitle {
        Subtitle(startTime: Timecode(totalFrames: start, frameRate: .fps25),
                 endTime: Timecode(totalFrames: end, frameRate: .fps25),
                 textBlocks: [TextBlock(segments: [TextSegment(text: text, style: italic ? [.italic] : [])])])
    }

    /// The reader took the central directory's SIZE (bytes 12–15 of the end
    /// record) for its OFFSET (16–19), so it found no entry in any real file —
    /// the app's own export included.
    func testOwnExportRoundTrips() throws {
        let track = Track(name: "Demo", language: "en", subtitles: [
            cue(25, 75, "First line"),
            cue(100, 160, "Second line", italic: true),
            cue(90_000, 90_050, "An hour in"),
        ], formatOrigin: "test", frameRate: .fps25)
        let data = try XLSXExporter.export([track])
        XCTAssertEqual(ZIPReader.read(data: data).count, 7, "every part of the workbook is found")

        let imported = try XCTUnwrap(XLSXImporter.import(data, options: ImportOptions(targetFrameRate: .fps25)).first)
        XCTAssertEqual(imported.subtitles.count, 3)
        XCTAssertEqual(imported.subtitles.map(\.startTime.totalFrames), [25, 100, 90_000])
        XCTAssertEqual(imported.subtitles.map(\.endTime.totalFrames), [75, 160, 90_050])
        XCTAssertEqual(imported.subtitles.map(\.plainText), ["First line", "Second line", "An hour in"])
        XCTAssertEqual(imported.subtitles[1].textBlocks.first?.segments.first?.style, [.italic])
    }

    private func sheet(_ cells: String) throws -> Data {
        try ZIPWriter.write([
            ("xl/sharedStrings.xml", Data("<sst><si><t>one</t></si></sst>".utf8)),
            ("xl/worksheets/sheet1.xml", Data("<worksheet><sheetData>\(cells)</sheetData></worksheet>".utf8)),
        ])
    }

    /// Row 0 made `1...0` trap; a row numbered a billion walked a billion
    /// empty rows; fifteen column letters overflowed; a negative shared-string
    /// index read before the array.
    func testCraftedCellReferencesAreSkipped() throws {
        let header = "<c r=\"A1\"><v>n</v></c><c r=\"B1\"><v>in</v></c><c r=\"C1\"><v>out</v></c><c r=\"D1\"><v>text</v></c>"
        let row = "<c r=\"A2\"><v>1</v></c><c r=\"B2\"><v>00:00:01:00</v></c><c r=\"C2\"><v>00:00:02:00</v></c><c r=\"D2\"><v>x</v></c>"
        for crafted in ["<c r=\"A0\"><v>1</v></c>",
                        "<c r=\"A1000000000\"><v>1</v></c>",
                        "<c r=\"ZZZZZZZZZZZZZZZ2\"><v>1</v></c>",
                        "<c r=\"ZZZZZZ2\"><v>1</v></c>",
                        "<c r=\"D2\" t=\"s\"><v>-1</v></c>"] {
            let started = Date()
            let tracks = try XLSXImporter.import(try sheet(header + row + crafted))
            XCTAssertEqual(tracks.first?.subtitles.count, 1, crafted)
            XCTAssertLessThan(Date().timeIntervalSince(started), 5, crafted)
        }
        XCTAssertNil(XLSXImporter.columnLetterToIndex("ZZZZZZZZZZZZZZZ"))
        XCTAssertEqual(XLSXImporter.columnLetterToIndex("XFD"), XLSXImporter.maxColumns - 1)
    }

    /// Raw deflate of `count` zero bytes.
    private func deflatedZeros(_ count: Int) -> Data {
        let input = Data(count: count)
        var output = Data(count: count / 100 + 1024)
        let written = output.withUnsafeMutableBytes { dst in
            input.withUnsafeBytes { src in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, dst.count,
                                          src.bindMemory(to: UInt8.self).baseAddress!, src.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        return output.prefix(written)
    }

    /// One deflated stream, and many central-directory entries pointing at
    /// it, each claiming the per-entry cap. Every entry used to be inflated in
    /// full; the budget now covers the archive.
    func testEntriesSharingOneStreamStayWithinTheTotalBudget() {
        let inflated = 64 << 20
        let stream = deflatedZeros(inflated)
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16 & 0xFFFF) }

        var zip: [UInt8] = []
        let name = Array("xl/worksheets/sheet1.xml".utf8)
        zip += le32(0x0403_4B50) + le16(20) + le16(0) + le16(8) + le16(0) + le16(0) + le32(0)
            + le32(stream.count) + le32(inflated) + le16(name.count) + le16(0) + name
        zip += [UInt8](stream)
        let directory = zip.count
        let copies = 64
        for k in 0..<copies {
            // Distinct names, so nothing is overwritten and every entry counts.
            let n = Array(String(format: "x/%05d.xml", k).utf8)
            zip += le32(0x0201_4B50) + le16(20) + le16(20) + le16(0) + le16(8) + le16(0) + le16(0) + le32(0)
                + le32(stream.count) + le32(inflated) + le16(n.count) + le16(0) + le16(0) + le16(0) + le16(0)
                + le32(0) + le32(0) + n
        }
        let size = zip.count - directory
        zip += le32(0x0605_4B50) + le16(0) + le16(0) + le16(copies) + le16(copies) + le32(size) + le32(directory) + le16(0)

        let entries = ZIPReader.read(data: Data(zip))
        let held = entries.values.reduce(0) { $0 + $1.count }
        XCTAssertLessThanOrEqual(held, ZIPReader.maxTotalSize)
        XCTAssertLessThan(entries.count, copies)
        XCTAssertGreaterThan(entries.count, 0, "the first entries within budget are still read")
    }
}
