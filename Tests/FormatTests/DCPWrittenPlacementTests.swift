import XCTest
import AlphaSubCore
import AlphaSubFormats   // not @testable: this file may use only what an app can

/// `DCPWrittenPlacement.lines` — what an app asks to know where an export
/// will put a cue — held against what the two exporters really write.
///
/// The exporters write every `<Text>` from that function, so the two cannot
/// disagree by construction; this is the test that fails the day one of them
/// stops calling it, or the public entry point stops being the same thing.
final class DCPWrittenPlacementTests: XCTestCase {

    /// The four position attributes of every `<Text>` of an export, cue by
    /// cue, read from the file itself.
    private func inFile(_ track: Track, _ dialect: DCPWrittenPlacement.Dialect,
                        options: ExportOptions?) throws -> [[[String]]] {
        let data = dialect == .smpte ? try DCPSMPTEExporter.export([track], options: options)
                                     : try DCPInterOpExporter.export([track], options: options)
        let names = dialect == .smpte ? ["Valign", "Vposition", "Halign", "Hposition"]
                                      : ["VAlign", "VPosition", "HAlign", "HPosition"]
        let cues = try XMLDocument(data: data).nodes(forXPath: "//*[local-name()='Subtitle']")
        return cues.compactMap { $0 as? XMLElement }.map { cue in
            (cue.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName == "Text" }.map { text in
                names.map { text.attribute(forName: $0)?.stringValue ?? "?" }
            }
        }
    }

    /// Every branch of the placement (`DCPGoldenTrack`: one to three lines
    /// at the default position, top, centre, percentages, a teletext row, a
    /// line shift, lines placed one by one, a cue partly placed, left and
    /// right), on two tracks, with three sets of export options, in both
    /// dialects: the function says exactly what each file says.
    func testThePublicFunctionSaysWhatBothWritersWrite() throws {
        var compared = 0
        for track in [DCPGoldenTrack.track(), DCPGoldenTrack.percentageDefaultTrack()] {
            for (name, options) in DCPGoldenTrack.optionSets() {
                for dialect in DCPWrittenPlacement.Dialect.allCases {
                    let file = try inFile(track, dialect, options: options)
                    XCTAssertEqual(file.count, track.subtitles.count)
                    let asked = track.subtitles.map { cue in
                        DCPWrittenPlacement.lines(of: cue, in: track, options: options, dialect: dialect)
                            .map { [$0.valign, $0.vposition, $0.halign, $0.hposition] }
                    }
                    XCTAssertEqual(asked, file, "\(name), \(dialect)")
                    compared += file.reduce(0) { $0 + $1.count }

                    // The same through settings made once for the track.
                    let settings = DCPWrittenPlacement.Settings(track: track, options: options)
                    for cue in track.subtitles {
                        XCTAssertEqual(DCPWrittenPlacement.lines(of: cue, in: track, settings: settings, dialect: dialect),
                                       DCPWrittenPlacement.lines(of: cue, in: track, options: options, dialect: dialect))
                    }
                }
            }
        }
        XCTAssertGreaterThan(compared, 400, "lines compared")
    }

    /// Teletext rows, with blocks that fit under their row and blocks that
    /// do not and are moved up (the golden track has one row cue, which
    /// fits): rows 18 to 26 and one past any grid, one to four lines, and
    /// lines with rows of their own — again exactly what each file says.
    func testThePublicFunctionSaysWhatBothWritersWriteForRows() throws {
        var cues: [Subtitle] = []
        func add(_ lines: Int, row: Int, own: [Int]? = nil) {
            let start = Int64(cues.count) * 100
            var cue = Subtitle(startTime: Timecode(totalFrames: start, frameRate: .fps24),
                               endTime: Timecode(totalFrames: start + 72, frameRate: .fps24),
                               textBlocks: (1...lines).map { TextBlock(plainText: "Row \(row), line \($0)") },
                               verticalPosition: .row(row), horizontalPosition: .centered,
                               alignment: .center, useCustomPosition: true)
            if let own {
                for (index, row) in own.enumerated() { cue.textBlocks[index].verticalPosition = .row(row) }
            }
            cues.append(cue)
        }
        for row in [18, 19, 20, 21, 22, 23, 24, 25, 26, 40] {
            for lines in 1...4 { add(lines, row: row) }
        }
        add(2, row: 24, own: [22, 24])
        add(3, row: 23, own: [21, 23, 25])
        let track = Track(name: "A Quiet Sea", language: "en", subtitles: cues, frameRate: .fps24)

        var tuned = ExportOptions()
        tuned.lineHeight = 5.5
        tuned.vPosition = 12.5
        var moved = 0
        for options in [nil, tuned] as [ExportOptions?] {
            for dialect in DCPWrittenPlacement.Dialect.allCases {
                let file = try inFile(track, dialect, options: options)
                let asked = track.subtitles.map { cue in
                    DCPWrittenPlacement.lines(of: cue, in: track, options: options, dialect: dialect)
                        .map { [$0.valign, $0.vposition, $0.halign, $0.hposition] }
                }
                XCTAssertEqual(asked, file, "\(dialect)")
                // The set does hold blocks that were moved: their first line
                // is not where the grid has the row.
                for (cue, lines) in zip(track.subtitles, asked) {
                    guard case .row(let row) = cue.verticalPosition, cue.textBlocks[0].verticalPosition == nil,
                          let first = lines.first else { continue }
                    XCTAssertEqual(first[0], "top")
                    if first[1] != String(format: "%.1f", 100 * Double(row - 1) / 24.0) { moved += 1 }
                }
            }
        }
        XCTAssertGreaterThan(moved, 40, "blocks moved up, among those compared")
    }

    /// What an app reads from it, spelled out on two cues: the default
    /// export of a three-line cue at the default position, and the numbers
    /// the track and the options give.
    func testWhatAnAppReads() throws {
        let cue = Subtitle(startTime: Timecode(totalFrames: 0, frameRate: .fps24),
                           endTime: Timecode(totalFrames: 48, frameRate: .fps24),
                           textBlocks: ["One", "Two", "Three"].map { TextBlock(plainText: $0) })
        var track = Track(name: "A Quiet Sea", language: "en", subtitles: [cue], frameRate: .fps24)
        for dialect in DCPWrittenPlacement.Dialect.allCases {
            let lines = DCPWrittenPlacement.lines(of: cue, in: track, dialect: dialect)
            XCTAssertEqual(lines.map(\.valign), ["bottom", "bottom", "bottom"])
            XCTAssertEqual(lines.map(\.vposition), ["22.0", "15.0", "8.0"])
            XCTAssertEqual(lines.map(\.vpositionValue), [22, 15, 8])
            XCTAssertEqual(lines.map(\.halign), ["center", "center", "center"])
            XCTAssertEqual(lines.map(\.hpositionValue), [0, 0, 0])
            XCTAssertEqual(lines.map(\.block.plainText), ["One", "Two", "Three"])
            XCTAssertEqual(lines.map(\.ownsPosition), [false, false, false])
        }
        XCTAssertEqual(DCPWrittenPlacement.Settings(track: track).baseVPosition, 8)
        XCTAssertEqual(DCPWrittenPlacement.Settings(track: track).lineHeight, 7)
        XCTAssertFalse(DCPWrittenPlacement.Settings(track: track).placeFromSettings)

        // The track's own percentage is the base; an export option is over it.
        track.defaultVerticalPosition = .percentage(12)
        XCTAssertEqual(DCPWrittenPlacement.Settings(track: track).baseVPosition, 12)
        XCTAssertEqual(DCPWrittenPlacement.lines(of: cue, in: track, dialect: .smpte).map(\.vposition),
                       ["26.0", "19.0", "12.0"])
        var options = ExportOptions()
        options.vPosition = 10
        options.lineHeight = 6
        options.extra[DCPPositionSource.optionKey] = DCPPositionSource.settings.rawValue
        let settings = DCPWrittenPlacement.Settings(track: track, options: options)
        XCTAssertEqual([settings.baseVPosition, settings.lineHeight], [10, 6])
        XCTAssertTrue(settings.placeFromSettings)
        XCTAssertEqual(DCPWrittenPlacement.lines(of: cue, in: track, options: options, dialect: .interop)
            .map(\.vposition), ["22.0", "16.0", "10.0"])
    }
}
