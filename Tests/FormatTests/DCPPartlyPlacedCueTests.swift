import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// AlphaSUB #81, at the last place it can be caught. A cue of which only some
/// lines carry a position was written with the others on the cue's position —
/// where its placed bottom line already was: a delivered DCP with two lines on
/// one `Vposition`. Whatever produced such a cue, the writers and the preview
/// must not put two lines on one baseline.
final class DCPPartlyPlacedCueTests: XCTestCase {

    private func placed(_ text: String, _ v: Double) -> TextBlock {
        TextBlock(segments: [TextSegment(text: text)],
                  verticalPosition: .percentage(v), horizontalPosition: .centered)
    }

    private func cue(_ second: Int, _ blocks: [TextBlock]) -> Subtitle {
        var sub = Subtitle(startTime: Timecode(h: 0, m: 0, s: second, f: 0, frameRate: .fps25),
                           endTime: Timecode(h: 0, m: 0, s: second + 2, f: 0, frameRate: .fps25),
                           textBlocks: blocks)
        sub.verticalPosition = .percentage(8)
        return sub
    }

    /// A track as a DCP gives it: lines 6 % apart, the default at 8 %. The
    /// last cue is the report's — one line from the DCP, one typed after it.
    private func track(withNeighbours: Bool = true) -> Track {
        var cues: [Subtitle] = []
        if withNeighbours {
            cues.append(cue(1, [placed("Une ligne", 8)]))
            cues.append(cue(5, [placed("Deux lignes,", 14), placed("comme écrites.", 8)]))
        }
        cues.append(cue(9, [placed("Une ligne du DCP", 8), TextBlock(plainText: "et une ajoutée")]))
        var t = Track(name: "EN", language: "en", subtitles: cues, frameRate: .fps25)
        t.defaultVerticalPosition = .percentage(8)
        return t
    }

    private func options() -> ExportOptions {
        var o = ExportOptions()
        o.vPosition = 8.0
        o.lineHeight = 7.0
        return o
    }

    /// The Vposition of each <Text> of the last <Subtitle>.
    private func lastCuePositions(_ xml: String, attribute: String) -> [String] {
        guard let start = xml.range(of: "<Subtitle ", options: .backwards) else { return [] }
        var out: [String] = []
        var rest = xml[start.lowerBound...]
        while let r = rest.range(of: attribute + "=\"") {
            rest = rest[r.upperBound...]
            if let end = rest.firstIndex(of: "\"") { out.append(String(rest[..<end])) }
        }
        return out
    }

    func testSMPTEWritesTheAddedLineOnItsOwnBaseline() throws {
        let xml = String(decoding: try DCPSMPTEExporter.export([track()], options: options()), as: UTF8.self)
        XCTAssertEqual(lastCuePositions(xml, attribute: "Vposition"), ["14.0", "8.0"],
                       "stacked by the 6 % the track's own cues use")
    }

    func testInterOpWritesTheAddedLineOnItsOwnBaseline() throws {
        let xml = String(decoding: try DCPInterOpExporter.export([track()], options: options()), as: UTF8.self)
        XCTAssertEqual(lastCuePositions(xml, attribute: "VPosition"), ["14.0", "8.0"])
    }

    /// No other cue to take a spacing from: the export's own line height.
    func testWithNoNeighbourTheExportsLineHeightSeparatesThem() throws {
        let xml = String(decoding: try DCPSMPTEExporter.export([track(withNeighbours: false)], options: options()),
                         as: UTF8.self)
        XCTAssertEqual(lastCuePositions(xml, attribute: "Vposition"), ["15.0", "8.0"])
    }

    /// Cues whose lines are all placed are written exactly as they were.
    func testFullyPlacedCuesAreUntouched() throws {
        let xml = String(decoding: try DCPSMPTEExporter.export([track()], options: options()), as: UTF8.self)
        XCTAssertTrue(xml.contains("Vposition=\"14.0\""))
        let all = xml.components(separatedBy: "Vposition=\"").dropFirst().map { String($0.prefix(4)) }
        XCTAssertEqual(all, ["8.0\"", "14.0", "8.0\"", "14.0", "8.0\""])
    }

    /// A line left to the cue's position where that position is free is
    /// written there, as it always was: [14, —] with the cue at 8 is a stack.
    func testALineLeftToAFreePositionIsWrittenWhereTheCueSays() throws {
        var t = track()
        t.subtitles[t.subtitles.count - 1].textBlocks = [placed("Placée", 14), TextBlock(plainText: "au sous-titre")]
        let xml = String(decoding: try DCPSMPTEExporter.export([t], options: options()), as: UTF8.self)
        XCTAssertEqual(lastCuePositions(xml, attribute: "Vposition"), ["14.0", "8.0"])
    }

    /// The preview (viewer, burn-in, SDI) resolves lines the same way: with no
    /// track to take a spacing from, the lines hang together from the cue's
    /// position — one stack, never two lines at one height.
    func testThePreviewNeverDrawsTwoLinesAtOneHeight() {
        let sub = track().subtitles.last!
        let lines = DCPLineResolver.lines(
            for: sub,
            cuePosition: DCPResolvedPosition(vertical: .percentage(8), horizontal: .centered, alignment: .center))
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].segments.map(\.text).joined(), "Une ligne du DCP\net une ajoutée")
        XCTAssertEqual(lines[0].vertical, .percentage(8))
    }
}
