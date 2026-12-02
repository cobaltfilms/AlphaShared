import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// One long line of unclosed openers is read in linear time (security
/// review 2026-12-02, L-1, second re-review). Each scan looked for the
/// closer afresh from every opener, so 80 000 of them took one to three
/// minutes in the XLSX, WebVTT and ASS importers. 20 000 here: seconds for
/// the old code, a fraction of one now.
final class CraftedLongLineTests: XCTestCase {

    private let openers = 20_000

    private func quickly(_ name: String, _ work: () throws -> [Track],
                         file: StaticString = #filePath, line: UInt = #line) -> [Track] {
        let started = Date()
        let tracks = (try? work()) ?? []
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5, name, file: file, line: line)
        return tracks
    }

    func testXLSXItalicOpenersWithoutACloser() throws {
        let text = String(repeating: "&lt;i&gt;", count: openers) + "x"
        let cells = "<row><c r=\"A1\" t=\"inlineStr\"><is><t>n</t></is></c><c r=\"B1\" t=\"inlineStr\"><is><t>in</t></is></c>"
            + "<c r=\"C1\" t=\"inlineStr\"><is><t>out</t></is></c><c r=\"D1\" t=\"inlineStr\"><is><t>text</t></is></c></row>"
            + "<row><c r=\"B2\" t=\"inlineStr\"><is><t>00:00:01:00</t></is></c><c r=\"C2\" t=\"inlineStr\"><is><t>00:00:02:00</t></is></c>"
            + "<c r=\"D2\" t=\"inlineStr\"><is><t>\(text)</t></is></c></row>"
        let zip = try ZIPWriter.write([("xl/worksheets/sheet1.xml", Data("<worksheet><sheetData>\(cells)</sheetData></worksheet>".utf8))])
        let tracks = quickly("xlsx") { try XLSXImporter.import(zip) }
        // No closer: the cell is plain text, as the pattern left it.
        XCTAssertEqual(tracks.first?.subtitles.first?.plainText.count, 3 * openers + 1)
    }

    func testXLSXItalicRunsStillRead() throws {
        let cells = "<row><c r=\"A1\" t=\"inlineStr\"><is><t>in</t></is></c><c r=\"B1\" t=\"inlineStr\"><is><t>out</t></is></c>"
            + "<c r=\"C1\" t=\"inlineStr\"><is><t>text</t></is></c></row>"
            + "<row><c r=\"A2\" t=\"inlineStr\"><is><t>00:00:01:00</t></is></c><c r=\"B2\" t=\"inlineStr\"><is><t>00:00:02:00</t></is></c>"
            + "<c r=\"C2\" t=\"inlineStr\"><is><t>a &lt;i&gt;b&lt;/i&gt; c &lt;i&gt;d</t></is></c></row>"
        let zip = try ZIPWriter.write([("xl/worksheets/sheet1.xml", Data("<worksheet><sheetData>\(cells)</sheetData></worksheet>".utf8))])
        let segments = try XCTUnwrap(XLSXImporter.import(zip).first?.subtitles.first?.textBlocks.first?.segments)
        XCTAssertEqual(segments.map(\.text), ["a", "b", "c <i>d"])
        XCTAssertEqual(segments.map { $0.style.contains(.italic) }, [false, true, false])
    }

    func testWebVTTLangAndAngleOpeners() {
        let lang = "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n" + String(repeating: "<lang ", count: openers) + "x\n"
        _ = quickly("vtt lang") { try WebVTTImporter.import(Data(lang.utf8)) }
        let angles = "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n" + String(repeating: "<", count: openers) + "x\n"
        _ = quickly("vtt angles") { try WebVTTImporter.import(Data(angles.utf8)) }
        // Tags and languages are still read.
        let fine = "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n<lang fr>a <i>b</i></lang>\n"
        let segments = (try? WebVTTImporter.import(Data(fine.utf8)))?.first?.subtitles.first?.textBlocks.first?.segments
        XCTAssertEqual(segments?.map(\.text), ["a ", "b"])
        XCTAssertEqual(segments?.map { $0.style.contains(.italic) }, [false, true])
    }

    func testASSBraceOpeners() {
        let ass = """
            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
            Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,\(String(repeating: "{", count: openers))x
            """
        _ = quickly("ass") { try ASSImporter.import(Data(ass.utf8)) }
        XCTAssertEqual(ASSImporter.strippingOverrideBlocks("a{\\i1}b{c"), "ab{c")
        XCTAssertEqual(ASSImporter.strippingOverrideBlocks(String(repeating: "{", count: 3)), "{{{")
    }

    func testSRTBraceAndAngleOpeners() {
        for opener in ["{", "<", "{x}"] {
            let srt = "1\n00:00:01,000 --> 00:00:02,000\n" + String(repeating: opener, count: openers) + "x\n"
            _ = quickly("srt \(opener)") { try SRTImporter.import(Data(srt.utf8)) }
        }
        // Literal "{" all the way to one "}" at the end: each used to copy the
        // rest of the line before looking for its backslash.
        let closed = "1\n00:00:01,000 --> 00:00:02,000\n" + String(repeating: "{", count: 400_000) + "x}\n"
        let read = quickly("srt { … x}") { try SRTImporter.import(Data(closed.utf8)) }
        XCTAssertEqual(read.first?.subtitles.first?.plainText.count, 400_002)
        let fine = "1\n00:00:01,000 --> 00:00:02,000\n{\\i1}a{b}<i>c</i>\n"
        let segments = (try? SRTImporter.import(Data(fine.utf8)))?.first?.subtitles.first?.textBlocks.first?.segments
        XCTAssertEqual(segments?.map(\.text).joined(), "a{b}c")
    }

    func testTXTArrowAfterALongRunOfDashes() {
        let txt = String(repeating: "-", count: openers) + "x->\n" + "00:00:01,000 --> 00:00:02,000\nx\n"
        _ = quickly("txt") { try TXTImporter.import(Data(txt.utf8)) }
        let arrow = TXTImporter.arrow(in: "00:00:01,000  -->  00:00:02,000").map { "00:00:01,000  -->  00:00:02,000"[$0] }
        XCTAssertEqual(arrow, "  -->  ")
    }
}
