import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// Screen PAC: the bytes the writer lays down, and what the reader makes of
/// them — including the WinCaps record variant and subtitle zero, which this
/// writer never produces.
final class PACFormatTests: XCTestCase {

    private func tc(_ h: Int, _ m: Int, _ s: Int, _ f: Int, _ rate: FrameRate = .fps25) -> Timecode {
        Timecode(h: h, m: m, s: s, f: f, frameRate: rate)
    }

    private func cue(_ start: Timecode, _ end: Timecode, _ blocks: [TextBlock],
                     position: VerticalPosition = .bottom, alignment: TextAlignment = .center) -> Subtitle {
        Subtitle(startTime: start, endTime: end, textBlocks: blocks,
                 verticalPosition: position, alignment: alignment,
                 useCustomPosition: position != .bottom || alignment != .center)
    }

    private func line(_ text: String) -> TextBlock { TextBlock(plainText: text) }

    private func track(_ subs: [Subtitle], rate: FrameRate = .fps25) -> Track {
        Track(name: "T", language: "fr", subtitles: subs, frameRate: rate)
    }

    // MARK: - Writer, byte for byte

    func testWritesHeaderRecordsAndFooter() throws {
        let data = try PACExporter.export([track([
            cue(tc(10, 0, 1, 12), tc(10, 0, 3, 0), [line("Hi")]),
            cue(tc(10, 0, 4, 0), tc(10, 0, 6, 24), [line("A"), line("B")]),
        ])])
        let b = [UInt8](data)

        // 01, nineteen zeros, then the first record's 00 00 00 60.
        XCTAssertEqual(b[0], 0x01)
        XCTAssertEqual(Array(b[1..<20]), [UInt8](repeating: 0, count: 19))
        XCTAssertEqual(Array(b[20..<24]), [0x00, 0x00, 0x00, 0x60])

        // 10:00:01:12 → 1000 = E8 03, 0112 = 112 = 70 00; 10:00:03:00 → 300 = 2C 01.
        XCTAssertEqual(Array(b[24..<32]), [0xE8, 0x03, 0x70, 0x00, 0xE8, 0x03, 0x2C, 0x01])
        // Length = row + FE 02 03 + "Hi" = 6; one line at the bottom = row 11.
        XCTAssertEqual(Array(b[32..<34]), [0x06, 0x00])
        XCTAssertEqual(Array(b[34..<40]), [0x0B, 0xFE, 0x02, 0x03, 0x48, 0x69])

        // Second record numbered 1; two lines at the bottom start on row 10.
        XCTAssertEqual(Array(b[40..<44]), [0x00, 0x01, 0x00, 0x60])
        XCTAssertEqual(Array(b[44..<52]), [0xE8, 0x03, 0x90, 0x01, 0xE8, 0x03, 0x70, 0x02])
        XCTAssertEqual(Array(b[52..<54]), [0x09, 0x00])
        XCTAssertEqual(Array(b[54..<63]), [0x0A, 0xFE, 0x02, 0x03, 0x41, 0xFE, 0x02, 0x03, 0x42])

        // Footer straight after the last record — no separator.
        let footer: [UInt8] = [0xFF] + [UInt8](repeating: 0, count: 11) + [0x11, 0x00] + Array("dummy end of file".utf8)
        XCTAssertEqual(Array(b[63...]), footer)
    }

    func testFrenchLettersUseThePACPage() {
        // é = E2 e, à = E3 a, ç = E6 c, ê = E4 e, ï = E5 i, œ = BA, « = 8A,
        // » = BB, € = 9E, # = 80, and the no-break space French puts inside
        // the guillemets becomes a plain one.
        XCTAssertEqual(PAC.encodeLatin("é"), [0xE2, 0x65])
        XCTAssertEqual(PAC.encodeLatin("À"), [0xE3, 0x41])
        XCTAssertEqual(PAC.encodeLatin("ç"), [0xE6, 0x63])
        XCTAssertEqual(PAC.encodeLatin("Ç"), [0xE6, 0x43])
        XCTAssertEqual(PAC.encodeLatin("ê"), [0xE4, 0x65])
        XCTAssertEqual(PAC.encodeLatin("ï"), [0xE5, 0x69])
        XCTAssertEqual(PAC.encodeLatin("œŒ"), [0xBA, 0x9A])
        XCTAssertEqual(PAC.encodeLatin("«\u{00A0}Oui\u{202F}»"), [0x8A, 0x20, 0x4F, 0x75, 0x69, 0x20, 0xBB])
        XCTAssertEqual(PAC.encodeLatin("5 €"), [0x35, 0x20, 0x9E])
        XCTAssertEqual(PAC.encodeLatin("#1"), [0x80, 0x31])
        XCTAssertEqual(PAC.encodeLatin("ß ñ ü"), [0x81, 0x20, 0xE0, 0x6E, 0x20, 0xE5, 0x75])
        // Typography the page lacks: straight apostrophe and quotes, three dots, en dash.
        XCTAssertEqual(PAC.encodeLatin("l’été…"), [0x6C, 0x27, 0xE2, 0x65, 0x74, 0xE2, 0x65, 0x2E, 0x2E, 0x2E])
        XCTAssertEqual(PAC.encodeLatin("“a” — b"), [0x22, 0x61, 0x22, 0x20, 0x5F, 0x20, 0x62])
        // `<` and `>` are the italic switches: never written as text.
        XCTAssertEqual(PAC.encodeLatin("a<b>c"), [0x61, 0x62, 0x63])
    }

    func testEveryLatinCharacterSurvivesTheRoundTrip() throws {
        let text = "àâäçéèêëîïôöùûüÿñãõåæøœßÀÂÄÇÉÈÊËÎÏÔÖÙÛÜŸÑÆØŒ«»€£#[]¿¡°ąęłńśźżčšžřěőű"
        XCTAssertEqual(PAC.unrepresentable(in: text), [])
        let data = try PACExporter.export([track([cue(tc(1, 0, 0, 0), tc(1, 0, 2, 0), [line(text)])])])
        let back = try PACImporter.import(data, options: ImportOptions(targetFrameRate: .fps25))
        XCTAssertEqual(back.first?.subtitles.first?.plainText, text)
    }

    // MARK: - Italics

    func testWhollyItalicLineIsOpenedOnly() {
        let bytes = PACExporter.encodeLine([("Bonjour", true)])
        XCTAssertEqual(bytes, [0x3C] + Array("Bonjour".utf8))
    }

    func testItalicRunTakesThePlaceOfTheSpacesBesideIt() {
        let bytes = PACExporter.encodeLine([("Il dit ", false), ("bonjour", true), (" à tous", false)])
        XCTAssertEqual(bytes, Array("Il dit".utf8) + [0x3C] + Array("bonjour".utf8) + [0x3E] + [0xE3, 0x61] + Array(" tous".utf8))
    }

    func testItalicsRoundTripWithTheirSpaces() throws {
        let partial = TextBlock(segments: [
            TextSegment(text: "Il dit "), TextSegment(text: "bonjour", style: .italic), TextSegment(text: " à tous."),
        ])
        let closingBeforePunctuation = TextBlock(segments: [
            TextSegment(text: "C'est "), TextSegment(text: "fini", style: .italic), TextSegment(text: "."),
        ])
        let whole = TextBlock(segments: [TextSegment(text: "Tout en italique", style: .italic)])
        let data = try PACExporter.export([track([
            cue(tc(1, 0, 0, 0), tc(1, 0, 2, 0), [partial]),
            cue(tc(1, 0, 3, 0), tc(1, 0, 5, 0), [closingBeforePunctuation, whole]),
        ])])
        let subs = try XCTUnwrap(PACImporter.import(data, options: ImportOptions(targetFrameRate: .fps25)).first?.subtitles)
        XCTAssertEqual(subs.count, 2)

        XCTAssertEqual(subs[0].plainText, "Il dit bonjour à tous.")
        XCTAssertEqual(subs[0].textBlocks[0].segments.map(\.text), ["Il dit ", "bonjour", " à tous."])
        XCTAssertEqual(subs[0].textBlocks[0].segments.map { $0.style.contains(.italic) }, [false, true, false])

        XCTAssertEqual(subs[1].textBlocks.map(\.plainText), ["C'est fini.", "Tout en italique"])
        XCTAssertEqual(subs[1].textBlocks[0].segments.map { $0.style.contains(.italic) }, [false, true, false])
        XCTAssertEqual(subs[1].textBlocks[1].segments.map { $0.style.contains(.italic) }, [true])
    }

    // MARK: - Position

    func testPositionsRoundTrip() throws {
        let data = try PACExporter.export([track([
            cue(tc(1, 0, 0, 0), tc(1, 0, 1, 0), [line("bas")]),
            cue(tc(1, 0, 2, 0), tc(1, 0, 3, 0), [line("haut"), line("deux")], position: .top),
            cue(tc(1, 0, 4, 0), tc(1, 0, 5, 0), [line("gauche")], alignment: .left),
            cue(tc(1, 0, 6, 0), tc(1, 0, 7, 0), [line("droite")], position: .top, alignment: .right),
            cue(tc(1, 0, 8, 0), tc(1, 0, 9, 0), [line("milieu")], position: .center),
        ])])
        let subs = try XCTUnwrap(PACImporter.import(data, options: ImportOptions(targetFrameRate: .fps25)).first?.subtitles)
        XCTAssertEqual(subs.map(\.verticalPosition), [.bottom, .top, .bottom, .top, .row(11)])
        XCTAssertEqual(subs.map(\.alignment), [.center, .center, .left, .right, .center])
        XCTAssertEqual(subs.map(\.useCustomPosition), [false, true, true, true, true])

        // Written again, a kept row lands where it was read.
        let again = [UInt8](try PACExporter.export([track(subs)]))
        let first = try XCTUnwrap(PAC.nextRecord(in: again, from: 0))
        var r = first
        var rows = [r.row]
        while let next = PAC.nextRecord(in: again, from: r.next) { rows.append(next.row); r = next }
        XCTAssertEqual(rows, [11, 1, 11, 1, 5])
    }

    // MARK: - Reading what other tools write

    /// WinCaps writes three attribute bytes after the row and a subtitle
    /// zero first; this writer does neither.
    func testReadsWinCapsRecordsAndSkipsSubtitleZero() throws {
        func record(_ number: Int, _ start: [UInt8], _ end: [UInt8], row: UInt8, align: UInt8, _ text: [UInt8]) -> [UInt8] {
            let body: [UInt8] = [row, 0x80, 0x80, 0x80, 0xFE, align, 0x03] + text
            return [0x00, UInt8(number), 0x00, 0x60] + start + end + [UInt8(body.count), 0x00] + body
        }
        let zero = record(0, [0, 0, 0, 0], [0, 0, 0, 0], row: 0, align: 0x02,
                          Array("STORY:Episode 4".utf8) + [0xFE, 0x02, 0x03] + Array("LANG:FRA".utf8))
        // Centre-left (0x11) padded with FF fill, which the reader ignores.
        let one = record(1, [0xE8, 0x03, 0x0A, 0x00], [0xE8, 0x03, 0x2C, 0x01], row: 0x0A, align: 0x11,
                         [0xFF, 0xFF] + Array("Premi".utf8) + [0xE3, 0x65] + Array("re".utf8)
                            + [0xFE, 0x11, 0x03, 0xFF, 0xFF] + Array("ligne".utf8) + [0x00])
        let data = Data([0x01] + [UInt8](repeating: 0, count: 19) + zero + one
                        + [0xFF] + [UInt8](repeating: 0, count: 11) + [0x11, 0x00] + Array("dummy end of file".utf8))

        XCTAssertTrue(PACImporter.canImport(data))
        let t = try XCTUnwrap(PACImporter.import(data, options: ImportOptions(targetFrameRate: .fps25)).first)
        XCTAssertEqual(t.subtitles.count, 1, "subtitle zero and the footer are not subtitles")
        XCTAssertEqual(t.metadata["pac_story"], "Episode 4")
        XCTAssertEqual(t.metadata["pac_lang"], "FRA")
        XCTAssertEqual(t.name, "Episode 4")
        let s = try XCTUnwrap(t.subtitles.first)
        XCTAssertEqual(s.plainText, "Première\nligne")
        XCTAssertEqual(s.startTime, tc(10, 0, 0, 10))
        XCTAssertEqual(s.endTime, tc(10, 0, 3, 0))
        XCTAssertEqual(s.alignment, .left)
        XCTAssertEqual(s.verticalPosition, .bottom)
    }

    func testColourCodesBecomeSegmentColours() throws {
        let segs = PAC.segments(of: Array("a".utf8) + [0x03] + Array("b".utf8) + [0x07] + Array("c".utf8))
        XCTAssertEqual(segs.map(\.text), ["a", "b", "c"])
        XCTAssertEqual(segs.map(\.color), [nil, .yellow, nil])
    }

    // MARK: - Frame labels

    /// PAC states no rate: the labels are frames at the rate the file was
    /// made for, and read at that rate they must come back unchanged —
    /// frame 29 included, which a 25 fps reading cannot hold.
    func testThirtyFrameLabelsRoundTripAtTheirRate() throws {
        let data = try PACExporter.export([track([cue(tc(1, 2, 3, 29, .fps30), tc(1, 2, 5, 0, .fps30), [line("x")])], rate: .fps30)])
        let b = [UInt8](data)
        XCTAssertEqual(Array(b[24..<28]), [0x66, 0x00, 0x49, 0x01])   // 0102 = 102, 0329 = 329 = 0x149
        let t = try XCTUnwrap(PACImporter.import(data, options: ImportOptions(targetFrameRate: .fps30)).first)
        XCTAssertEqual(t.frameRate, .fps30)
        XCTAssertEqual(t.subtitles.first?.startTime.components.f, 29)
        XCTAssertEqual(t.subtitles.first?.startTime, tc(1, 2, 3, 29, .fps30))
        // Without a rate the track says so, for the app to ask.
        XCTAssertNil(try PACImporter.import(data).first?.frameRate)
    }

    // MARK: - Detection

    func testDetection() throws {
        let data = try PACExporter.export([track([cue(tc(1, 0, 0, 0), tc(1, 0, 2, 0), [line("x")])])])
        XCTAssertTrue(PACImporter.canImport(data))
        XCTAssertFalse(PACImporter.canImport(Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8)))
        XCTAssertFalse(PACImporter.canImport(Data([0x01] + [UInt8](repeating: 0, count: 200))))

        registerAllFormats()
        XCTAssertTrue(FormatRegistry.shared.detectFormat(from: data) == PACImporter.self,
                      "PAC must be sniffed before TXT, which takes anything Latin-1 decodes")
        XCTAssertTrue(FormatRegistry.shared.importer(forFileExtension: "PAC") == PACImporter.self)
        XCTAssertTrue(FormatRegistry.shared.exporter(for: .pac) == PACExporter.self)
    }

    func testEmptyCuesAreLeftOutAndNumberingStaysDense() throws {
        let data = try PACExporter.export([track([
            cue(tc(1, 0, 0, 0), tc(1, 0, 1, 0), [line("a")]),
            cue(tc(1, 0, 2, 0), tc(1, 0, 3, 0), [line("")]),
            cue(tc(1, 0, 4, 0), tc(1, 0, 5, 0), [line("b")]),
        ])])
        let b = [UInt8](data)
        let first = try XCTUnwrap(PAC.nextRecord(in: b, from: 0))
        XCTAssertEqual(Array(b[first.next..<first.next + 4]), [0x00, 0x01, 0x00, 0x60])
        let subs = try XCTUnwrap(PACImporter.import(data, options: ImportOptions(targetFrameRate: .fps25)).first?.subtitles)
        XCTAssertEqual(subs.map(\.plainText), ["a", "b"])
    }
}
