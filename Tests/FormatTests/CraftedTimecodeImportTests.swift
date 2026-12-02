import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// Every text importer survives a timecode whose hours are Int.max (security
/// review 2026-12-02, L-1). `h * 3600` overflowed — a trap — in SRT, WebVTT,
/// TTML, SCC, XLSX, TXT, AVID, ASS and both DCP formats, and WebVTT's
/// unbounded hours group force-unwrapped an Int that twenty digits are not.
/// Each file here either imports with its times clamped or is refused.
final class CraftedTimecodeImportTests: XCTestCase {

    private let hours = "9223372036854775807"

    /// The import ran to the end: a thrown error, or cues within the limit.
    private func assertBounded(_ name: String, _ run: () throws -> [Track],
                               file: StaticString = #filePath, line: UInt = #line) {
        do {
            for sub in try run().flatMap(\.subtitles) {
                for tc in [sub.startTime, sub.endTime] {
                    XCTAssertLessThanOrEqual(abs(Double(tc.totalFrames)), Timecode.frameLimit,
                                             name, file: file, line: line)
                }
            }
        } catch {
            // Refused: as good as clamped.
        }
    }

    func testSRT() {
        let h = hours
        assertBounded("srt ms") { try SRTImporter.import(Data("1\n\(h):00:00,000 --> \(h):00:01,000\nx\n".utf8)) }
        assertBounded("srt dot") { try SRTImporter.import(Data("1\n\(h):00:00.000 --> \(h):00:01.000\nx\n".utf8)) }
    }

    func testWebVTT() {
        let h = hours
        assertBounded("vtt") { try WebVTTImporter.import(Data("WEBVTT\n\n\(h):00:00.000 --> \(h):00:01.000\nx\n".utf8)) }
        // Twenty digits: not an Int at all.
        let twenty = "99999999999999999999"
        assertBounded("vtt digits") {
            try WebVTTImporter.import(Data("WEBVTT\n\n\(twenty):00:00.000 --> \(twenty):00:01.000\nx\n".utf8))
        }
    }

    func testTTML() {
        for (begin, end) in [("\(hours):00:00:00", "\(hours):00:01:00"),
                             ("\(hours):00:00.000", "\(hours):00:01.000"),
                             ("\(hours):00:00.00", "\(hours):00:01.00"),
                             ("\(hours):00:01.5", "\(hours):00:02.5")] {
            let xml = """
                <?xml version="1.0"?><tt xmlns="http://www.w3.org/ns/ttml"><body><div>\
                <p begin="\(begin)" end="\(end)">x</p></div></body></tt>
                """
            assertBounded("ttml \(begin)") { try TTMLImporter.import(Data(xml.utf8)) }
        }
    }

    func testSCC() {
        let scc = "Scenarist_SCC V1.0\n\n\(hours):00:00:00\t9420 9420 c8e9 942f 942f\n"
        assertBounded("scc") { try SCCImporter.import(Data(scc.utf8)) }
    }

    func testDCPSMPTE() {
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>\
            <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2010/DCST">\
            <Id>urn:uuid:11111111-2222-3333-4444-555555555555</Id><ContentTitleText>t</ContentTitleText>\
            <Language>fr</Language><EditRate>24 1</EditRate><TimeCodeRate>24</TimeCodeRate>\
            <SubtitleList><Font><Subtitle SpotNumber="1" TimeIn="\(hours):00:00:00" TimeOut="\(hours):00:01:00">\
            <Text Valign="bottom" Vposition="8">x</Text></Subtitle></Font></SubtitleList></SubtitleReel>
            """
        assertBounded("dcp smpte") { try DCPSMPTEImporter.import(Data(xml.utf8)) }
    }

    func testDCPInterOp() {
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <DCSubtitle Version="1.0">
              <SubtitleID>urn:uuid:11111111-2222-3333-4444-555555555555</SubtitleID>
              <MovieTitle>t</MovieTitle><Language>en</Language>
              <Font Id="F1" Size="42">
                <Subtitle SpotNumber="1" TimeIn="\(hours):00:00:000" TimeOut="\(hours):00:01:000" FadeUpTime="0" FadeDownTime="0">
                  <Text VPosition="8.0" VAlign="bottom">x</Text>
                </Subtitle>
              </Font>
            </DCSubtitle>
            """
        assertBounded("dcp interop") { try DCPInterOpImporter.import(Data(xml.utf8)) }
    }

    func testTXTAVIDAndASS() {
        let h = hours
        assertBounded("txt") { try TXTImporter.import(Data("\(h):00:00,000 --> \(h):00:01,000\nx\n".utf8)) }
        assertBounded("txt frames") { try TXTImporter.import(Data("\(h):00:00:00 --> \(h):00:01:00\nx\n".utf8)) }
        let avid = "\(h):00:00:00\t\(h):00:01:00\tx\n\(h):00:02.000\t\(h):00:03.000\ty\n"
        assertBounded("avid") { try AVIDImporter.import(Data(avid.utf8)) }
        let ass = """
            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
            Dialogue: 0,\(h):00:00.00,\(h):00:01.00,Default,,0,0,0,,x
            Dialogue: 0,\(h):00:00:00,\(h):00:01:00,Default,,0,0,0,,y
            """
        assertBounded("ass") { try ASSImporter.import(Data(ass.utf8)) }
    }

    func testXLSX() throws {
        let cells = "<c r=\"A1\"><v>n</v></c><c r=\"B1\"><v>in</v></c><c r=\"C1\"><v>out</v></c><c r=\"D1\"><v>text</v></c>"
            + "<c r=\"A2\"><v>1</v></c><c r=\"B2\"><v>\(hours):00:00:00</v></c><c r=\"C2\"><v>\(hours):00:01:00</v></c><c r=\"D2\"><v>x</v></c>"
            + "<c r=\"A3\"><v>2</v></c><c r=\"B3\"><v>\(hours):00:00,000</v></c><c r=\"C3\"><v>\(hours):00:01.5</v></c><c r=\"D3\"><v>y</v></c>"
        let zip = try ZIPWriter.write([
            ("xl/worksheets/sheet1.xml", Data("<worksheet><sheetData>\(cells)</sheetData></worksheet>".utf8)),
        ])
        assertBounded("xlsx") { try XLSXImporter.import(zip) }
    }
}
