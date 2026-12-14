import XCTest
import CryptoKit
import AlphaSubCore
@testable import AlphaSubFormats

/// What the two DCP exporters write, pinned byte for byte.
///
/// The digests below were taken from **v1.7.7** — the same track and options
/// (`DCPGoldenTrack`) exported by that tag's sources. The line placement has
/// since moved out of the exporters into `DCPWrittenPlacement`, so that the
/// on-screen overlap check can call it; this is the proof that the move, and
/// everything else done for that check, changed no file. A change here is a
/// change to delivered packages: it needs its own decision, and new digests.
final class DCPExportGoldenTests: XCTestCase {

    /// SHA-256 of each export, `<Id>`, `<SubtitleID>` and `<IssueDate>`
    /// blanked (`DCPGoldenTrack.normalised`).
    private let golden: [String: String] = [
        "default|defaults|smpte": "56583c17255964686d9d0d3878a222e7757395c15ba74a6c97d0b35fc17496a3",
        "default|defaults|interop": "22a78708169c9cf87fc1b18d60b39faf38ae2895f2f2ab295f59d78ce587e03a",
        "default|from settings|smpte": "8041a456dba685251fbea3e1861d0fcc10ba7b382104579b4b93667f16855788",
        "default|from settings|interop": "3a0706cbe7cdda844418f0384926bd245f2be33d2fbcd2ac8d9420d1dad65ef6",
        "default|tuned|smpte": "feca40d42cd6f51d96cc1417f38221713229abb1e78ab391c859ae5713ec3271",
        "default|tuned|interop": "b552cfdb2a8c0d81d5095f98521cf077c285f20690b0012723b3e9b640f696df",
        "percent|defaults|smpte": "e0990c238c79c02fba0e95d01d37d425e79aee11f36c8e677a8dac1bf716e9ba",
        "percent|defaults|interop": "f92762c2050d309b5d62cd4f540f461e68a845cf5ed7b49e581b1c228c8e5109",
        "percent|from settings|smpte": "8041a456dba685251fbea3e1861d0fcc10ba7b382104579b4b93667f16855788",
        "percent|from settings|interop": "3a0706cbe7cdda844418f0384926bd245f2be33d2fbcd2ac8d9420d1dad65ef6",
        "percent|tuned|smpte": "671405e0f6751a00315f662493f5d9781706eab9fd95d1291ee6267cff4f97e3",
        "percent|tuned|interop": "602fc522b1fbc0d20569358ebc990bdace6d02c4287999a21ea290650c67dddc",
    ]

    private func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func testBothExportersWriteWhatV177Wrote() throws {
        var seen = 0
        for (trackName, track) in [("default", DCPGoldenTrack.track()),
                                   ("percent", DCPGoldenTrack.percentageDefaultTrack())] {
            for (optionsName, options) in DCPGoldenTrack.optionSets() {
                let exports = [("smpte", try DCPSMPTEExporter.export([track], options: options)),
                               ("interop", try DCPInterOpExporter.export([track], options: options))]
                for (format, data) in exports {
                    let key = "\(trackName)|\(optionsName)|\(format)"
                    let text = DCPGoldenTrack.normalised(data)
                    XCTAssertEqual(digest(text), golden[key], "\(key) is not what v1.7.7 wrote:\n\(text)")
                    seen += 1
                }
            }
        }
        XCTAssertEqual(seen, golden.count)
    }

    /// The placements of the default export, legible: `Valign Vposition
    /// Halign Hposition` of every `<Text>`, cue by cue. Also the record of
    /// what the exporters do today, good and bad — the three-line cue, the
    /// teletext row and the line shift written on ONE Vposition (cues 3, 11
    /// and 12) are faults that pre-date the overlap check, which reports
    /// them; they are pinned here so that fixing them is a deliberate change.
    func testThePlacementsOfTheDefaultExport() throws {
        let track = DCPGoldenTrack.track()
        let document = try XMLDocument(data: try DCPSMPTEExporter.export([track], options: nil))
        let cues = try document.nodes(forXPath: "//*[local-name()='Subtitle']").compactMap { $0 as? XMLElement }
        let written = cues.map { cue in
            (cue.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName == "Text" }.map { t in
                ["Valign", "Vposition", "Halign", "Hposition"]
                    .map { t.attribute(forName: $0)?.stringValue ?? "?" }.joined(separator: " ")
            }
        }
        XCTAssertEqual(written, [
            ["bottom 8.0 center 0.0"],
            ["bottom 15.0 center 0.0", "bottom 8.0 center 0.0"],
            ["bottom 8.0 center 0.0", "bottom 8.0 center 0.0", "bottom 8.0 center 0.0"],
            ["top 8.0 center 0.0"],
            ["top 8.0 center 0.0", "top 15.0 center 0.0", "top 22.0 center 0.0"],
            ["center 0.0 center 0.0"],
            ["center -3.5 center 0.0", "center 3.5 center 0.0"],
            ["bottom 20.0 center 0.0"],
            ["bottom 100.0 center 0.0", "bottom 100.0 center 0.0", "bottom 97.5 center 0.0"],
            ["bottom 1.0 center 0.0"],
            ["bottom 5 center 0.0", "bottom 5 center 0.0"],
            ["bottom 8.0 center 0.0", "bottom 8.0 center 0.0"],
            ["bottom 15.0 left 0.0", "bottom 8.0 left 0.0"],
            ["bottom 8.0 right 70.0"],
            ["bottom 14.5 center 0.0", "bottom 8.0 center 0.0"],
            ["bottom 8.0 center 0.0"],
            ["bottom 8.0 center -40.0", "bottom 8.0 center 40.0"],
            ["bottom 14.5 center 0.0", "bottom 8.0 center 0.0"],
            ["bottom 56.0 center 0.0", "bottom 50.0 center 0.0", "bottom 44.0 center 0.0"],
            ["bottom 8.0 center 0.0"],
            ["bottom 8.0 center 0.0"],
        ])
    }

    /// The golden round trip: an imported file written back. The bytes are
    /// the ones v1.7.7 wrote for it, whatever the import now remembers of
    /// the file (`TextBlock.dcpAnchor`) — and the same with that taken away.
    func testAnImportedFileIsWrittenBackAsV177WroteIt() throws {
        let track = try XCTUnwrap(DCPSMPTEImporter.import(Data(Self.roundTrip.utf8)).first)
        XCTAssertTrue(track.isAsImportedFromDCP)
        let smpte = DCPGoldenTrack.normalised(try DCPSMPTEExporter.export([track], options: nil))
        let interop = DCPGoldenTrack.normalised(try DCPInterOpExporter.export([track], options: nil))
        XCTAssertEqual(digest(smpte), "71aab5c6123d3dee4dbde81c36e105cb9b1b9dc5460302ea70e64524347ec4ec", smpte)
        XCTAssertEqual(digest(interop), "22f52c7028614f13959adcb45bf188aa011dcd37ea7447cf600baab46e1e4da8", interop)

        let bare = Self.withoutAnchors(track)
        XCTAssertEqual(DCPGoldenTrack.normalised(try DCPSMPTEExporter.export([bare], options: nil)), smpte)
        XCTAssertEqual(DCPGoldenTrack.normalised(try DCPInterOpExporter.export([bare], options: nil)), interop)

        // And the lines a player is handed are the same with or without them.
        for (a, b) in zip(track.subtitles, bare.subtitles) {
            let p = track.effectivePosition(for: a)
            let position = DCPResolvedPosition(vertical: p.vertical, horizontal: p.horizontal, alignment: p.alignment)
            XCTAssertEqual(DCPLineResolver.lines(for: a, cuePosition: position).map(describe),
                           DCPLineResolver.lines(for: b, cuePosition: position).map(describe))
        }
    }

    private func describe(_ line: DCPLinePosition) -> String {
        "\(line.vertical) \(line.horizontal) \(line.alignment) \(line.segments)"
    }

    static func withoutAnchors(_ track: Track) -> Track {
        var bare = track
        for s in bare.subtitles.indices {
            for b in bare.subtitles[s].textBlocks.indices { bare.subtitles[s].textBlocks[b].dcpAnchor = nil }
        }
        return bare
    }

    /// Bottom, centre and top stacks, two speakers, a nested font size and a
    /// ruby: everything the import now keeps a record of.
    static let roundTrip = """
    <?xml version="1.0" encoding="UTF-8"?>
    <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
    <Id>urn:uuid:5d2c7f8e-1a7b-4f0e-9c55-0a1b2c3d4e5f</Id>
    <ContentTitleText>A Quiet Sea</ContentTitleText>
    <IssueDate>2026-12-01T00:00:00+00:00</IssueDate>
    <ReelNumber>1</ReelNumber><Language>en</Language>
    <EditRate>24 1</EditRate><TimeCodeRate>24</TimeCodeRate>
    <StartTime>00:00:00:00</StartTime>
    <SubtitleList><Font ID="f" Size="42">
    <Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:03:00"><Text Valign="bottom" Vposition="14">Bottom, first</Text><Text Valign="bottom" Vposition="8">Bottom, second</Text></Subtitle>
    <Subtitle SpotNumber="2" TimeIn="00:00:04:00" TimeOut="00:00:06:00"><Text Valign="center" Vposition="-3">Centre, first</Text><Text Valign="center" Vposition="3">Centre, second</Text></Subtitle>
    <Subtitle SpotNumber="3" TimeIn="00:00:07:00" TimeOut="00:00:09:00"><Text Valign="top" Vposition="10">Top, first</Text><Text Valign="top" Vposition="16">Top, second</Text></Subtitle>
    <Subtitle SpotNumber="4" TimeIn="00:00:10:00" TimeOut="00:00:12:00"><Text Valign="bottom" Vposition="8" Halign="left" Hposition="10">Left speaker</Text><Text Valign="bottom" Vposition="8" Halign="right" Hposition="10">Right speaker</Text></Subtitle>
    <Subtitle SpotNumber="5" TimeIn="00:00:13:00" TimeOut="00:00:15:00"><Font Size="72" Italic="yes"><Text Valign="bottom" Vposition="8">Nested size</Text></Font></Subtitle>
    <Subtitle SpotNumber="6" TimeIn="00:00:16:00" TimeOut="00:00:18:00"><Text Valign="bottom" Vposition="8"><Ruby><Rb>Base</Rb><Rt>annotation</Rt></Ruby> text</Text></Subtitle>
    </Font></SubtitleList></SubtitleReel>
    """
}
