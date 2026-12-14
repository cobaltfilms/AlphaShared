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
        "default|defaults|smpte": "06fd319723e46f07dfbaafb9703ceae2dcebce4c166cf76656cecee45ce734a1",   // cue 3 stacked, cue 11 at its row: not what v1.7.7 wrote
        "default|defaults|interop": "38dcc8f5abd1de3f2669814f0aefe13d8985a78d3e0a521d9fccd22090118437",   // cue 3 stacked, cue 11 at its row: not what v1.7.7 wrote
        "default|from settings|smpte": "8041a456dba685251fbea3e1861d0fcc10ba7b382104579b4b93667f16855788",
        "default|from settings|interop": "3a0706cbe7cdda844418f0384926bd245f2be33d2fbcd2ac8d9420d1dad65ef6",
        "default|tuned|smpte": "b11b26e085dc829261012e583ab14f0c7ac380f73329906b6c93cd9dcada1f0f",   // cue 3 stacked, cue 11 at its row: not what v1.7.7 wrote
        "default|tuned|interop": "7d4ff7b75648a5f9ff4305f854644f1883fa39c3a6e9ef382db78feb213df564",   // cue 3 stacked, cue 11 at its row: not what v1.7.7 wrote
        "percent|defaults|smpte": "bc54bc1e08a426514aba2d01fd320f2ea3ecd48232c19ed180c88258b382a8f7",   // cue 11 at its row: not what v1.7.7 wrote
        "percent|defaults|interop": "9615e587a2001e13a5dec617be1c8099379e1279380287b30ebb273b3237ea51",   // cue 11 at its row: not what v1.7.7 wrote
        "percent|from settings|smpte": "8041a456dba685251fbea3e1861d0fcc10ba7b382104579b4b93667f16855788",
        "percent|from settings|interop": "3a0706cbe7cdda844418f0384926bd245f2be33d2fbcd2ac8d9420d1dad65ef6",
        "percent|tuned|smpte": "4926e6cca4cf499e2fedffcbc7b4d1bd2d85ebab470cb098fcfd9d57a9e24c69",   // cue 11 at its row: not what v1.7.7 wrote
        "percent|tuned|interop": "3c28e4281962b9898dfdc73511b44c6fa20ca69e4a364e4cac7be5c02da2fe22",   // cue 11 at its row: not what v1.7.7 wrote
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
    /// what the exporters do today, good and bad — the line shift written on
    /// ONE Vposition (cue 12) is a fault that pre-dates the overlap check,
    /// which reports it; it is pinned here so that fixing it is a deliberate
    /// change. Two cues are not written as v1.7.7 wrote them, and they are
    /// the only differences in the digests marked above. Cue 3, three lines
    /// at the default bottom position, was 8.0, 8.0, 8.0 and is stacked
    /// since the exporters stack any number of lines there. Cue 11, two
    /// lines at teletext row 5, was `bottom 5` on both lines under ST 428-7
    /// and `bottom 15.0`, `bottom 8.0` under InterOp; both now write the top
    /// of the first line where row 5 begins on the preview's grid of 24
    /// (100 × 4/24) and the second one line height lower.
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
            ["bottom 22.0 center 0.0", "bottom 15.0 center 0.0", "bottom 8.0 center 0.0"],
            ["top 8.0 center 0.0"],
            ["top 8.0 center 0.0", "top 15.0 center 0.0", "top 22.0 center 0.0"],
            ["center 0.0 center 0.0"],
            ["center -3.5 center 0.0", "center 3.5 center 0.0"],
            ["bottom 20.0 center 0.0"],
            ["bottom 100.0 center 0.0", "bottom 100.0 center 0.0", "bottom 97.5 center 0.0"],
            ["bottom 1.0 center 0.0"],
            ["top 16.7 center 0.0", "top 23.7 center 0.0"],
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
