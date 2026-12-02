import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// Issue #75: formatting that covers several lines was written as one tag
/// pair around the whole cue (`<i>line 1\nline 2</i>`). Other tools, and
/// AlphaSUB itself on re-import, read SRT tags one line at a time, so the
/// second line lost its italics and showed a stray `</i>`.
final class SRTMultilineTagTests: XCTestCase {

    private func cue(_ blocks: [TextBlock]) -> Track {
        var t = Track(name: "T", language: LanguageCode("fr"))
        t.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps25),
                                endTime: Timecode.fromSeconds(3, frameRate: .fps25),
                                textBlocks: blocks)]
        return t
    }

    private func body(_ data: Data) -> String {
        let text = String(decoding: data, as: UTF8.self)
        return text.components(separatedBy: "\n").dropFirst(2).prefix { !$0.isEmpty }.joined(separator: "\n")
    }

    func testANewlineInsideAnItalicSegmentClosesTheTagOnEachLine() throws {
        let track = cue([TextBlock(segments: [TextSegment(text: "ligne 1\nligne 2", style: [.italic])])])
        XCTAssertEqual(body(try SRTExporter.export([track], options: ExportOptions(includeBOM: false))), "<i>ligne 1</i>\n<i>ligne 2</i>")
    }

    func testItalicLinesStayTaggedLineByLine() throws {
        let track = cue([TextBlock(segments: [TextSegment(text: "ligne 1", style: [.italic])]),
                         TextBlock(segments: [TextSegment(text: "ligne 2", style: [.italic])])])
        XCTAssertEqual(body(try SRTExporter.export([track], options: ExportOptions(includeBOM: false))), "<i>ligne 1</i>\n<i>ligne 2</i>")
    }

    func testBoldItalicAndColourAreAllClosedPerLine() throws {
        let track = cue([TextBlock(segments: [TextSegment(text: "a\nb", style: [.italic, .bold])])])
        XCTAssertEqual(body(try SRTExporter.export([track], options: ExportOptions(includeBOM: false))), "<i><b>a</b></i>\n<i><b>b</b></i>")
    }

    func testATagOpenedOnOneLineAndClosedOnTheNextCoversBoth() throws {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\n<i>ligne 1\nligne 2</i>\n\n"
        let sub = try XCTUnwrap(SRTImporter.import(Data(srt.utf8)).first?.subtitles.first)
        XCTAssertEqual(sub.textBlocks.count, 2)
        for block in sub.textBlocks {
            XCTAssertEqual(block.segments.count, 1)
            XCTAssertTrue(block.segments[0].style.contains(.italic), "\(block.segments[0].text) lost its italics")
            XCTAssertFalse(block.segments[0].text.contains("<"), "a tag leaked into the text")
        }
        XCTAssertEqual(sub.textBlocks.map { $0.segments[0].text }, ["ligne 1", "ligne 2"])
    }

    func testStyleDoesNotLeakIntoTheNextCue() throws {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\n<i>open\n\n2\n00:00:03,000 --> 00:00:04,000\nplain\n\n"
        let subs = try XCTUnwrap(SRTImporter.import(Data(srt.utf8)).first?.subtitles)
        XCTAssertEqual(subs.count, 2)
        XCTAssertFalse(subs[1].textBlocks[0].segments[0].style.contains(.italic))
    }

    func testRoundTripKeepsEveryLineItalic() throws {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\n<i>ligne 1\nligne 2</i>\n\n"
        let track = try XCTUnwrap(SRTImporter.import(Data(srt.utf8)).first)
        XCTAssertEqual(body(try SRTExporter.export([track], options: ExportOptions(includeBOM: false))), "<i>ligne 1</i>\n<i>ligne 2</i>")
    }
}
