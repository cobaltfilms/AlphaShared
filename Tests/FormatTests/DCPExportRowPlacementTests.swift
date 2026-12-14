import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// Where the two DCP exporters write a cue placed by teletext row — what an
/// EBU STL or a PAC import carries on its cues.
///
/// Up to 1.7.7 the row was not placed at all. The ST 428-7 writer wrote the
/// row NUMBER as a percentage up from the bottom, on every line: row 20, near
/// the foot of a teletext page, landed a fifth of the way up the picture with
/// its lines on top of each other, and row 1, the top of the page, at the
/// bottom edge. The InterOp writer ignored the row and wrote the base
/// position.
///
/// Both now write what the preview shows. The preview hangs a row cue by the
/// TOP of its text from `(row − 1) / 24` of the picture height
/// (`DCPOverlayGeometry.verticalPlacement`), so the first line is written
/// `Valign="top"` at that height in percent, and each further line one line
/// height lower, as from the top position. A block with no room under its
/// row is moved up whole, in the preview and in the file alike, until its
/// last line ends on the picture.
final class DCPExportRowPlacementTests: XCTestCase {

    private enum Dialect: CaseIterable { case smpte, interop }

    private func tc(_ frames: Int64) -> Timecode { Timecode(totalFrames: frames, frameRate: .fps24) }

    private func cue(_ number: Int64 = 0, lines: Int, at vertical: VerticalPosition? = nil) -> Subtitle {
        Subtitle(startTime: tc(number * 100), endTime: tc(number * 100 + 72),
                 textBlocks: (1...lines).map { TextBlock(plainText: "Line \($0)") },
                 verticalPosition: vertical ?? .safeArea(.bottom), horizontalPosition: .centered,
                 alignment: .center, useCustomPosition: vertical != nil)
    }

    private func track(_ subs: [Subtitle], default vertical: VerticalPosition? = nil) -> Track {
        var track = Track(name: "A Quiet Sea", language: "en", subtitles: subs, frameRate: .fps24)
        if let vertical { track.defaultVerticalPosition = vertical }
        return track
    }

    private func export(_ track: Track, _ dialect: Dialect, options: ExportOptions? = nil) throws -> Data {
        dialect == .smpte ? try DCPSMPTEExporter.export([track], options: options)
                          : try DCPInterOpExporter.export([track], options: options)
    }

    /// `Valign Vposition` of every `<Text>`, cue by cue, as the file says it.
    private func written(_ track: Track, _ dialect: Dialect, options: ExportOptions? = nil) throws -> [[String]] {
        let document = try XMLDocument(data: try export(track, dialect, options: options))
        let names = dialect == .smpte ? ["Valign", "Vposition"] : ["VAlign", "VPosition"]
        return try document.nodes(forXPath: "//*[local-name()='Subtitle']").compactMap { $0 as? XMLElement }.map { cue in
            (cue.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName == "Text" }.map { text in
                names.map { text.attribute(forName: $0)?.stringValue ?? "?" }.joined(separator: " ")
            }
        }
    }

    private func written(_ sub: Subtitle, _ dialect: Dialect, options: ExportOptions? = nil,
                         default vertical: VerticalPosition? = nil) throws -> [String] {
        try XCTUnwrap(try written(track([sub], default: vertical), dialect, options: options).first)
    }

    // MARK: - The placement

    /// One line at each row of the teletext page: its top where the preview
    /// hangs it. Before, for row 20:
    ///
    ///     <Text Vposition="20" … Valign="bottom" …>      ST 428-7
    ///     <Text VPosition="8.0" … VAlign="bottom">       InterOp
    ///
    /// After, in both:
    ///
    ///     <Text Vposition="79.2" … Valign="top" …>
    func testARowIsWrittenWhereThePreviewHangsIt() throws {
        for dialect in Dialect.allCases {
            for row in 1...23 {
                let preview = DCPOverlayGeometry.verticalPlacement(.row(row))
                XCTAssertEqual(preview.anchor, .top)
                XCTAssertEqual(try written(cue(lines: 1, at: .row(row)), dialect),
                               ["top " + String(format: "%.1f", 100 * preview.insetFraction)], "row \(row)")
            }
            XCTAssertEqual(try written(cue(lines: 1, at: .row(1)), dialect), ["top 0.0"])
            XCTAssertEqual(try written(cue(lines: 1, at: .row(2)), dialect), ["top 4.2"])
            XCTAssertEqual(try written(cue(lines: 1, at: .row(13)), dialect), ["top 50.0"], "the middle of the picture")
            XCTAssertEqual(try written(cue(lines: 1, at: .row(20)), dialect), ["top 79.2"])
            XCTAssertEqual(try written(cue(lines: 1, at: .row(23)), dialect), ["top 91.7"])
        }
        // The grid is the preview's own: the two cannot drift apart.
        XCTAssertEqual(DCPOverlayGeometry.rowInsetFraction(1), 0)
        XCTAssertEqual(DCPOverlayGeometry.rowInsetFraction(13), 0.5)
        XCTAssertEqual(DCPOverlayGeometry.verticalPlacement(.row(20)).insetFraction, 19.0 / 24.0)
    }

    /// The lines of a cue go down from its row by the export's line height,
    /// the first line first — the same numbers in both dialects, which both
    /// count in percent of the picture height. Before, three lines at row 18:
    /// `bottom 18` three times (ST 428-7), `bottom 8.0` three times (InterOp).
    func testTheLinesOfACueGoDownFromItsRow() throws {
        var tuned = ExportOptions()
        tuned.lineHeight = 5.5
        for dialect in Dialect.allCases {
            XCTAssertEqual(try written(cue(lines: 2, at: .row(20)), dialect), ["top 79.2", "top 86.2"])
            XCTAssertEqual(try written(cue(lines: 3, at: .row(18)), dialect), ["top 70.8", "top 77.8", "top 84.8"])
            XCTAssertEqual(try written(cue(lines: 3, at: .row(2)), dialect), ["top 4.2", "top 11.2", "top 18.2"])
            XCTAssertEqual(try written(cue(lines: 3, at: .row(20)), dialect, options: tuned),
                           ["top 79.2", "top 84.7", "top 90.2"])
        }
    }

    /// A block with no room under its row: the last rows of the grid, and
    /// rows past it. Written as it stood, the second of two lines from row
    /// 23 began at 98.7, below the picture, and three lines from row 25 all
    /// at 100.0, below it and on each other.
    ///
    /// The whole block is moved up until its last line ends on the bottom
    /// edge — a block being as many line heights tall as it has lines (7.0
    /// each here) — and its lines keep their order and their spacing. A
    /// block that fits stays on the grid: one line at row 22 or 23.
    func testABlockThatDoesNotFitUnderItsRowIsMovedUpWhole() throws {
        let expected: [Int: [[String]]] = [
            22: [["top 87.5"],
                 ["top 86.0", "top 93.0"],
                 ["top 79.0", "top 86.0", "top 93.0"],
                 ["top 72.0", "top 79.0", "top 86.0", "top 93.0"]],
            23: [["top 91.7"],
                 ["top 86.0", "top 93.0"],
                 ["top 79.0", "top 86.0", "top 93.0"],
                 ["top 72.0", "top 79.0", "top 86.0", "top 93.0"]],
            24: [["top 93.0"],
                 ["top 86.0", "top 93.0"],
                 ["top 79.0", "top 86.0", "top 93.0"],
                 ["top 72.0", "top 79.0", "top 86.0", "top 93.0"]],
            25: [["top 93.0"],
                 ["top 86.0", "top 93.0"],
                 ["top 79.0", "top 86.0", "top 93.0"],
                 ["top 72.0", "top 79.0", "top 86.0", "top 93.0"]],
        ]
        for dialect in Dialect.allCases {
            for (row, byCount) in expected {
                for (index, lines) in byCount.enumerated() {
                    XCTAssertEqual(try written(cue(lines: index + 1, at: .row(row)), dialect), lines,
                                   "row \(row), \(index + 1) lines")
                }
            }
            // The rows a page really ends on keep their place.
            XCTAssertEqual(try written(cue(lines: 2, at: .row(20)), dialect), ["top 79.2", "top 86.2"])
            XCTAssertEqual(try written(cue(lines: 3, at: .row(18)), dialect), ["top 70.8", "top 77.8", "top 84.8"])
            XCTAssertEqual(try written(cue(lines: 2, at: .row(21)), dialect), ["top 83.3", "top 90.3"])
            // Three lines from row 20 are a fifth of a percent too tall.
            XCTAssertEqual(try written(cue(lines: 3, at: .row(20)), dialect), ["top 79.0", "top 86.0", "top 93.0"])
            // Any row past the grid; and the export's own line height.
            XCTAssertEqual(try written(cue(lines: 2, at: .row(40)), dialect), ["top 86.0", "top 93.0"])
            var tuned = ExportOptions()
            tuned.lineHeight = 5.5
            XCTAssertEqual(try written(cue(lines: 3, at: .row(23)), dialect, options: tuned),
                           ["top 83.5", "top 89.0", "top 94.5"])
            // Lines with rows of their own are each a block of one.
            var own = cue(lines: 2, at: .row(24))
            own.textBlocks[0].verticalPosition = .row(22)
            own.textBlocks[1].verticalPosition = .row(24)
            XCTAssertEqual(try written(own, dialect), ["top 87.5", "top 93.0"])
        }
    }

    /// The preview draws from the same function: for every row and number
    /// of lines the top it hangs the block from is the first line's
    /// `Vposition`, and `DCPLineLayout.lineFrame` — what places the text on
    /// the picture — counts the lines of the block it is given.
    func testThePreviewMovesTheBlockAsTheFileDoes() throws {
        for row in 1...26 {
            for count in 1...4 {
                let preview = DCPOverlayGeometry.verticalPlacement(.row(row), lines: count)
                XCTAssertEqual(preview.anchor, .top)
                for dialect in Dialect.allCases {
                    XCTAssertEqual(try written(cue(lines: count, at: .row(row)), dialect).first,
                                   "top " + String(format: "%.1f", 100 * preview.insetFraction),
                                   "row \(row), \(count) lines")
                }
                // On the grid whenever the block fits under its row.
                if DCPOverlayGeometry.rowInsetFraction(row) + 0.07 * Double(count) <= 1 {
                    XCTAssertEqual(preview.insetFraction, Double(row - 1) / 24.0, "row \(row), \(count) lines")
                }
            }
        }
        let picture = CGRect(x: 0, y: 100, width: 1998, height: 1000)
        func top(_ text: String, row: Int) -> CGFloat {
            DCPLineLayout.lineFrame(for: DCPLinePosition(text: text, vertical: .row(row), horizontal: .centered,
                                                         alignment: .center),
                                    textSize: CGSize(width: 400, height: 120), pictureRect: picture).minY
        }
        XCTAssertEqual(DCPLinePosition(text: "One\nTwo\nThree", vertical: .row(23), horizontal: .centered,
                                       alignment: .center).lineCount, 3)
        XCTAssertEqual(top("One", row: 23), 100 + 1000 * 22.0 / 24.0, accuracy: 0.001)
        XCTAssertEqual(top("One\nTwo", row: 23), 100 + 860, accuracy: 0.001)
        XCTAssertEqual(top("One\nTwo\nThree", row: 25), 100 + 790, accuracy: 0.001)
        XCTAssertEqual(top("One\nTwo", row: 20), 100 + 1000 * 19.0 / 24.0, accuracy: 0.001)
    }

    /// Rows a teletext page does not have. Below 1: the top edge, as the
    /// preview draws it — no margin is added that the preview does not
    /// show. A block taller than the picture begins at its top edge and
    /// runs out at the foot, where its lines stop at 100.
    func testRowsOffTheGrid() throws {
        var apart = ExportOptions()
        apart.lineHeight = 30
        for dialect in Dialect.allCases {
            XCTAssertEqual(try written(cue(lines: 2, at: .row(0)), dialect), ["top 0.0", "top 7.0"])
            XCTAssertEqual(try written(cue(lines: 2, at: .row(-3)), dialect), ["top 0.0", "top 7.0"])
            XCTAssertEqual(try written(cue(lines: 5, at: .row(12)), dialect, options: apart),
                           ["top 0.0", "top 30.0", "top 60.0", "top 90.0", "top 100.0"])
        }
        XCTAssertEqual(DCPOverlayGeometry.verticalPlacement(.row(0)), DCPOverlayGeometry.verticalPlacement(.row(1)))
        XCTAssertEqual(DCPOverlayGeometry.verticalPlacement(.row(-3)).insetFraction, 0)
    }

    /// Lines that carry rows of their own are each written at theirs.
    func testLinesWithRowsOfTheirOwn() throws {
        var sub = cue(lines: 2, at: .row(3))
        sub.textBlocks[0].verticalPosition = .row(3)
        sub.textBlocks[1].verticalPosition = .row(9)
        for dialect in Dialect.allCases {
            XCTAssertEqual(try written(sub, dialect), ["top 8.3", "top 33.3"])
        }
    }

    // MARK: - What a row does not change

    /// A position the operator set keeps its place: a percentage on the cue
    /// in a track whose own position is a row, and percentages on the lines
    /// of a cue at a row. A row on the cue wins over the track's percentage;
    /// a row on the track places the cues that follow it. "From these
    /// settings" replaces rows as it replaces everything.
    func testWhatWinsOverARowAndWhatARowWinsOver() throws {
        var byLine = cue(lines: 2, at: .row(20))
        byLine.textBlocks[0].verticalPosition = .percentage(40)
        byLine.textBlocks[1].verticalPosition = .percentage(33)
        var fromSettings = ExportOptions()
        fromSettings.extra[DCPPositionSource.optionKey] = DCPPositionSource.settings.rawValue
        for dialect in Dialect.allCases {
            XCTAssertEqual(try written(cue(lines: 2, at: .percentage(30)), dialect, default: .row(20)),
                           ["bottom 37.0", "bottom 30.0"])
            XCTAssertEqual(try written(byLine, dialect), ["bottom 40.0", "bottom 33.0"])
            XCTAssertEqual(try written(cue(lines: 2, at: .row(20)), dialect, default: .percentage(30)),
                           ["top 79.2", "top 86.2"])
            XCTAssertEqual(try written(cue(lines: 2), dialect, default: .row(20)), ["top 79.2", "top 86.2"])
            XCTAssertEqual(try written(cue(lines: 3, at: .row(20)), dialect, options: fromSettings),
                           ["bottom 22.0", "bottom 15.0", "bottom 8.0"])
            XCTAssertEqual(try written(cue(lines: 3), dialect, options: fromSettings, default: .row(20)),
                           ["bottom 22.0", "bottom 15.0", "bottom 8.0"])
        }
    }

    /// Cues with no row, beside cues with one: written as the exporters
    /// write them without this correction (the same numbers as in
    /// `DCPExportLineStackingTests` and the golden export).
    func testCuesWithoutRowsAreWrittenAsTheyWere() throws {
        let subs = [cue(0, lines: 1), cue(1, lines: 3), cue(2, lines: 2, at: .row(20)),
                    cue(3, lines: 2, at: .safeArea(.top)), cue(4, lines: 2, at: .safeArea(.center)),
                    cue(5, lines: 2, at: .percentage(30)), cue(6, lines: 2, at: .lineShift(2))]
        XCTAssertEqual(try written(track(subs), .smpte), [
            ["bottom 8.0"], ["bottom 22.0", "bottom 15.0", "bottom 8.0"], ["top 79.2", "top 86.2"],
            ["top 8.0", "top 15.0"], ["center -3.5", "center 3.5"], ["bottom 37.0", "bottom 30.0"],
            ["bottom 8.0", "bottom 8.0"]])
        XCTAssertEqual(try written(track(subs), .interop), [
            ["bottom 8.0"], ["bottom 22.0", "bottom 15.0", "bottom 8.0"], ["top 79.2", "top 86.2"],
            ["top 8.0", "top 15.0"], ["center -3.5", "center 3.5"], ["bottom 37.0", "bottom 30.0"],
            ["bottom 15.0", "bottom 8.0"]])
    }

    // MARK: - From an STL file, and back from the package

    /// The whole way: subtitles saved as an EBU STL file, read back — every
    /// cue then carries a row — and exported.
    func testAnSTLFileIsExportedAtItsRows() throws {
        let tc25 = { (frames: Int64) in Timecode(totalFrames: frames, frameRate: .fps25) }
        func stlCue(_ number: Int64, _ lines: [String], row: Int) -> Subtitle {
            Subtitle(startTime: tc25(number * 100), endTime: tc25(number * 100 + 72),
                     textBlocks: lines.map { TextBlock(plainText: $0) },
                     verticalPosition: .row(row), horizontalPosition: .centered,
                     alignment: .center, useCustomPosition: true)
        }
        let source = Track(name: "A Quiet Sea", language: "en",
                           subtitles: [stlCue(0, ["The tide is out."], row: 22),
                                       stlCue(1, ["We walk as far", "as the lighthouse."], row: 20),
                                       stlCue(2, ["A sign, high up."], row: 2)],
                           frameRate: .fps25)
        let fromSTL = try XCTUnwrap(EBUSTLImporter.import(try EBUSTLExporter.export([source])).first)
        XCTAssertEqual(fromSTL.subtitles.map(\.verticalPosition), [.row(22), .row(20), .row(2)])
        XCTAssertEqual(fromSTL.subtitles.map { fromSTL.effectivePosition(for: $0).vertical },
                       [.row(22), .row(20), .row(2)])
        XCTAssertEqual(fromSTL.subtitles.map(\.textBlocks.count), [1, 2, 1])
        for dialect in Dialect.allCases {
            XCTAssertEqual(try written(fromSTL, dialect), [["top 87.5"], ["top 79.2", "top 86.2"], ["top 4.2"]])
        }
    }

    /// A package written from rows, read again: the file's own positions
    /// are the ones written, every cue can be compared with them, and
    /// neither judgement of the on-screen overlap check finds lines on each
    /// other — in the file as it is, or in what an export of the track read
    /// from it would write.
    func testAPackageWrittenFromRowsReadsBackWhereItWasWritten() throws {
        let rows = [2, 5, 12, 13, 20, 22]
        var subs: [Subtitle] = []
        for (index, row) in rows.enumerated() {
            subs.append(cue(Int64(index * 3), lines: 1, at: .row(row)))
            subs.append(cue(Int64(index * 3 + 1), lines: 2, at: .row(row)))
            subs.append(cue(Int64(index * 3 + 2), lines: 3, at: .row(min(row, 20))))
        }
        var source = track(subs)
        source.metadata["dcp_font_size"] = "42"
        for (dialect, format) in [(Dialect.smpte, FormatID.dcp_smpte), (.interop, .dcp_interop)] {
            // What is about to be written is itself clear.
            let before = SubtitleOverlapCheck.checkExport(of: source, formatID: format)
            XCTAssertEqual(before.collisions, [])
            XCTAssertEqual(before.unstacked, [])

            let data = try export(source, dialect)
            let read = try XCTUnwrap(dialect == .smpte ? DCPSMPTEImporter.import(data).first
                                                       : DCPInterOpImporter.import(data).first)
            XCTAssertEqual(read.subtitles.count, subs.count)
            let expected = try written(source, dialect)
            for (index, sub) in read.subtitles.enumerated() {
                let anchors = try XCTUnwrap(read.dcpFileAnchors(for: sub), "cue \(index + 1) has the file's positions")
                XCTAssertEqual(anchors.map { "\($0.valign) " + String(format: "%.1f", $0.vposition) },
                               expected[index], "cue \(index + 1)")
            }
            let file = SubtitleOverlapCheck.checkFile(read)
            XCTAssertEqual(file.collisions, [], "\(dialect)")
            XCTAssertEqual(file.cuesNotJudged, [], "\(dialect)")
            XCTAssertTrue(ConformanceValidator.onScreenOverlaps(inFile: read).isEmpty, "\(dialect)")
            let again = SubtitleOverlapCheck.checkExport(of: read, formatID: format)
            XCTAssertEqual(again.collisions, [], "\(dialect)")
            XCTAssertEqual(again.unstacked, [], "\(dialect)")
        }
    }

    /// What the track read from such a package is in the model, and where
    /// the preview then draws it.
    ///
    /// The model keeps a line's height as a percentage up from the bottom,
    /// and the preview hangs a percentage above 50 by its top and one at or
    /// below 50 by its baseline. So a row in the upper half of the picture
    /// comes back to the place it was written from. A row in the lower half
    /// comes back as a BASELINE at the height its top was written at: one
    /// line of text higher in the preview. That is how the importers read
    /// every top-anchored line below the middle, whatever wrote it; it is
    /// recorded here, not decided here.
    func testWhereThePreviewDrawsWhatWasReadBack() throws {
        for dialect in Dialect.allCases {
            for row in [1, 2, 5, 12, 13, 14, 20, 22] {
                let data = try export(track([cue(lines: 1, at: .row(row))]), dialect)
                let read = try XCTUnwrap(dialect == .smpte ? DCPSMPTEImporter.import(data).first
                                                           : DCPInterOpImporter.import(data).first)
                let line = try XCTUnwrap(read.subtitles.first?.textBlocks.first)
                let top = (100 * DCPOverlayGeometry.rowInsetFraction(row) * 10).rounded() / 10   // as written
                guard case .percentage(let percent)? = line.verticalPosition else {
                    return XCTFail("row \(row): read as \(String(describing: line.verticalPosition))")
                }
                XCTAssertEqual(percent, 100 - top, accuracy: 0.001, "row \(row)")
                let source = DCPOverlayGeometry.verticalPlacement(.row(row))
                let back = DCPOverlayGeometry.verticalPlacement(.percentage(percent))
                if row <= 12 {
                    XCTAssertEqual(back.anchor, .top, "row \(row)")
                    XCTAssertEqual(back.insetFraction, source.insetFraction, accuracy: 0.0005,
                                   "row \(row): to the tenth of a percent it is written with")
                } else {
                    XCTAssertEqual(back.anchor, .bottom, "row \(row): the known reading")
                    XCTAssertEqual(back.insetFraction, 1 - source.insetFraction, accuracy: 0.0005, "row \(row)")
                }
            }
        }
    }
}
