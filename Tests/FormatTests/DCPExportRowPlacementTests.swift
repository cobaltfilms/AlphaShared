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
/// last line ends on the track's bottom margin — where a line at the default
/// bottom position is written, 8 % unless the track or the export says
/// otherwise.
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
            XCTAssertEqual(try written(cue(lines: 1, at: .row(21)), dialect), ["top 83.3"])
            // Rows 22 and 23 begin under the margin's room for a line.
            XCTAssertEqual(try written(cue(lines: 1, at: .row(22)), dialect), ["top 85.0"])
            XCTAssertEqual(try written(cue(lines: 1, at: .row(23)), dialect), ["top 85.0"])
        }
        // The grid is the preview's own: the two cannot drift apart.
        XCTAssertEqual(DCPOverlayGeometry.rowInsetFraction(1), 0)
        XCTAssertEqual(DCPOverlayGeometry.rowInsetFraction(13), 0.5)
        XCTAssertEqual(DCPOverlayGeometry.verticalPlacement(.row(20)).insetFraction, 19.0 / 24.0)
        XCTAssertEqual(DCPOverlayGeometry.verticalPlacement(.row(23)).insetFraction, 0.85, accuracy: 1e-9)
    }

    /// The lines of a cue go down from its row by the export's line height,
    /// the first line first — the same numbers in both dialects, which both
    /// count in percent of the picture height. Before, three lines at row 18:
    /// `bottom 18` three times (ST 428-7), `bottom 8.0` three times (InterOp).
    func testTheLinesOfACueGoDownFromItsRow() throws {
        var tuned = ExportOptions()
        tuned.lineHeight = 5.5
        for dialect in Dialect.allCases {
            XCTAssertEqual(try written(cue(lines: 2, at: .row(18)), dialect), ["top 70.8", "top 77.8"])
            XCTAssertEqual(try written(cue(lines: 3, at: .row(18)), dialect), ["top 70.8", "top 77.8", "top 84.8"])
            XCTAssertEqual(try written(cue(lines: 3, at: .row(2)), dialect), ["top 4.2", "top 11.2", "top 18.2"])
            XCTAssertEqual(try written(cue(lines: 3, at: .row(18)), dialect, options: tuned),
                           ["top 70.8", "top 76.3", "top 81.8"])
        }
    }

    /// A block with no room under its row. Written as it stood, the second
    /// of two lines from row 23 began at 98.7, below the picture, and three
    /// lines from row 25 all at 100.0, below it and on each other.
    ///
    /// The whole block is moved up until its last line ends on the track's
    /// bottom margin — a block being as many line heights tall as it has
    /// lines (7.0 each here), the margin being where a line at the default
    /// bottom position is written (8.0 here) — and its lines keep their
    /// order and their spacing. So the last line of every such block begins
    /// at 100 − 8 − 7 = 85.0.
    ///
    /// "Fits" is "ends above the margin": one line fits down to row 21, two
    /// down to row 19, three down to row 18, four down to row 16. Below
    /// that the block is off the grid — the usual foot of a teletext page
    /// among them: one line at row 22, two at row 20.
    func testABlockThatDoesNotFitUnderItsRowEndsOnTheBottomMargin() throws {
        let moved = [["top 85.0"],
                     ["top 78.0", "top 85.0"],
                     ["top 71.0", "top 78.0", "top 85.0"],
                     ["top 64.0", "top 71.0", "top 78.0", "top 85.0"]]
        // A bottom position of 12.5 set for the export.
        var higher = ExportOptions()
        higher.vPosition = 12.5
        let movedHigher = [["top 80.5"],
                           ["top 73.5", "top 80.5"],
                           ["top 66.5", "top 73.5", "top 80.5"],
                           ["top 59.5", "top 66.5", "top 73.5", "top 80.5"]]
        // A bottom position of 0: the edge of the picture, and one line at
        // rows 22 and 23 back on the grid.
        var edge = ExportOptions()
        edge.vPosition = 0
        let atTheEdge: [Int: [[String]]] = [
            22: [["top 87.5"], ["top 86.0", "top 93.0"], ["top 79.0", "top 86.0", "top 93.0"],
                 ["top 72.0", "top 79.0", "top 86.0", "top 93.0"]],
            23: [["top 91.7"], ["top 86.0", "top 93.0"], ["top 79.0", "top 86.0", "top 93.0"],
                 ["top 72.0", "top 79.0", "top 86.0", "top 93.0"]],
            24: [["top 93.0"], ["top 86.0", "top 93.0"], ["top 79.0", "top 86.0", "top 93.0"],
                 ["top 72.0", "top 79.0", "top 86.0", "top 93.0"]],
            25: [["top 93.0"], ["top 86.0", "top 93.0"], ["top 79.0", "top 86.0", "top 93.0"],
                 ["top 72.0", "top 79.0", "top 86.0", "top 93.0"]],
        ]
        for dialect in Dialect.allCases {
            for row in 22...25 {
                for count in 1...4 {
                    let sub = cue(lines: count, at: .row(row))
                    XCTAssertEqual(try written(sub, dialect), moved[count - 1], "row \(row), \(count) lines")
                    XCTAssertEqual(try written(sub, dialect, options: higher), movedHigher[count - 1],
                                   "row \(row), \(count) lines, bottom position 12.5")
                    XCTAssertEqual(try written(sub, dialect, options: edge), atTheEdge[row]?[count - 1],
                                   "row \(row), \(count) lines, bottom position 0")
                }
            }
            // The track's own percentage is that margin, for the cues at
            // rows as for its cues at the default position: 4 % here.
            XCTAssertEqual(try written(cue(lines: 1, at: .row(22)), dialect, default: .percentage(4)), ["top 87.5"])
            XCTAssertEqual(try written(cue(lines: 1, at: .row(23)), dialect, default: .percentage(4)), ["top 89.0"])
            XCTAssertEqual(try written(cue(lines: 2, at: .row(23)), dialect, default: .percentage(4)),
                           ["top 82.0", "top 89.0"])

            // On the grid: the last row each number of lines fits under.
            XCTAssertEqual(try written(cue(lines: 1, at: .row(21)), dialect), ["top 83.3"])
            XCTAssertEqual(try written(cue(lines: 2, at: .row(19)), dialect), ["top 75.0", "top 82.0"])
            XCTAssertEqual(try written(cue(lines: 3, at: .row(18)), dialect), ["top 70.8", "top 77.8", "top 84.8"])
            XCTAssertEqual(try written(cue(lines: 4, at: .row(16)), dialect),
                           ["top 62.5", "top 69.5", "top 76.5", "top 83.5"])
            // Off it, by the margin alone: these ended on the picture.
            XCTAssertEqual(try written(cue(lines: 2, at: .row(20)), dialect), ["top 78.0", "top 85.0"])
            XCTAssertEqual(try written(cue(lines: 2, at: .row(21)), dialect), ["top 78.0", "top 85.0"])
            XCTAssertEqual(try written(cue(lines: 3, at: .row(19)), dialect), ["top 71.0", "top 78.0", "top 85.0"])
            XCTAssertEqual(try written(cue(lines: 3, at: .row(20)), dialect), ["top 71.0", "top 78.0", "top 85.0"])
            XCTAssertEqual(try written(cue(lines: 4, at: .row(17)), dialect),
                           ["top 64.0", "top 71.0", "top 78.0", "top 85.0"])
            // Any row past the grid; and the export's own line height.
            XCTAssertEqual(try written(cue(lines: 2, at: .row(40)), dialect), ["top 78.0", "top 85.0"])
            var tuned = ExportOptions()
            tuned.lineHeight = 5.5
            XCTAssertEqual(try written(cue(lines: 3, at: .row(23)), dialect, options: tuned),
                           ["top 75.5", "top 81.0", "top 86.5"])
            // Lines with rows of their own are each a block of one: two
            // such lines under the margin's room are both brought to it.
            var own = cue(lines: 2, at: .row(24))
            own.textBlocks[0].verticalPosition = .row(21)
            own.textBlocks[1].verticalPosition = .row(24)
            XCTAssertEqual(try written(own, dialect), ["top 83.3", "top 85.0"])
        }
    }

    /// The preview draws from the same function: for every row and number
    /// of lines the top it hangs the block from is the first line's
    /// `Vposition`, and `DCPLineLayout.lineFrame` — what places the text on
    /// the picture — counts the lines of the block it is given and takes
    /// the margin it is given.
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
                // On the grid whenever the block ends above the margin.
                if DCPOverlayGeometry.rowInsetFraction(row) + 0.07 * Double(count) <= 0.92 {
                    XCTAssertEqual(preview.insetFraction, Double(row - 1) / 24.0, "row \(row), \(count) lines")
                }
                // And with the track's bottom position at 12.5 %.
                var higher = ExportOptions()
                higher.vPosition = 12.5
                let previewHigher = DCPOverlayGeometry.verticalPlacement(.row(row), safeAreaBottomFraction: 0.125,
                                                                         lines: count)
                XCTAssertEqual(try written(cue(lines: count, at: .row(row)), .smpte, options: higher).first,
                               "top " + String(format: "%.1f", 100 * previewHigher.insetFraction),
                               "row \(row), \(count) lines, bottom position 12.5")
            }
        }
        let picture = CGRect(x: 0, y: 100, width: 1998, height: 1000)
        func top(_ text: String, row: Int, margin: Double = 0.08) -> CGFloat {
            DCPLineLayout.lineFrame(for: DCPLinePosition(text: text, vertical: .row(row), horizontal: .centered,
                                                         alignment: .center),
                                    textSize: CGSize(width: 400, height: 120), pictureRect: picture,
                                    safeAreaBottomFraction: margin).minY
        }
        XCTAssertEqual(DCPLinePosition(text: "One\nTwo\nThree", vertical: .row(23), horizontal: .centered,
                                       alignment: .center).lineCount, 3)
        XCTAssertEqual(top("One", row: 21), 100 + 1000 * 20.0 / 24.0, accuracy: 0.001)
        XCTAssertEqual(top("One", row: 23), 100 + 850, accuracy: 0.001)
        XCTAssertEqual(top("One\nTwo", row: 23), 100 + 780, accuracy: 0.001)
        XCTAssertEqual(top("One\nTwo\nThree", row: 25), 100 + 710, accuracy: 0.001)
        XCTAssertEqual(top("One\nTwo", row: 19), 100 + 750, accuracy: 0.001)
        XCTAssertEqual(top("One", row: 23, margin: 0.04), 100 + 890, accuracy: 0.001)
        XCTAssertEqual(top("One", row: 23, margin: 0), 100 + 1000 * 22.0 / 24.0, accuracy: 0.001)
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
    /// of a cue at a row. A row on the cue wins over the track's percentage,
    /// which is then only the margin no block ends below; a row on the
    /// track places the cues that follow it. "From these settings" replaces
    /// rows as it replaces everything.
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
            XCTAssertEqual(try written(cue(lines: 2, at: .row(12)), dialect, default: .percentage(30)),
                           ["top 45.8", "top 52.8"])
            XCTAssertEqual(try written(cue(lines: 2, at: .row(20)), dialect, default: .percentage(30)),
                           ["top 56.0", "top 63.0"], "ends on the track's 30 %")
            XCTAssertEqual(try written(cue(lines: 2), dialect, default: .row(18)), ["top 70.8", "top 77.8"])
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
        let subs = [cue(0, lines: 1), cue(1, lines: 3), cue(2, lines: 2, at: .row(18)),
                    cue(3, lines: 2, at: .safeArea(.top)), cue(4, lines: 2, at: .safeArea(.center)),
                    cue(5, lines: 2, at: .percentage(30)), cue(6, lines: 2, at: .lineShift(2))]
        XCTAssertEqual(try written(track(subs), .smpte), [
            ["bottom 8.0"], ["bottom 22.0", "bottom 15.0", "bottom 8.0"], ["top 70.8", "top 77.8"],
            ["top 8.0", "top 15.0"], ["center -3.5", "center 3.5"], ["bottom 37.0", "bottom 30.0"],
            ["bottom 8.0", "bottom 8.0"]])
        XCTAssertEqual(try written(track(subs), .interop), [
            ["bottom 8.0"], ["bottom 22.0", "bottom 15.0", "bottom 8.0"], ["top 70.8", "top 77.8"],
            ["top 8.0", "top 15.0"], ["center -3.5", "center 3.5"], ["bottom 37.0", "bottom 30.0"],
            ["bottom 15.0", "bottom 8.0"]])
    }

    // MARK: - From an STL file, and back from the package

    /// The whole way: subtitles saved as an EBU STL file, read back — every
    /// cue then carries a row — and exported. The foot of the page — one
    /// line at row 22, two at row 20 — ends on the track's bottom margin.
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
            XCTAssertEqual(try written(fromSTL, dialect), [["top 85.0"], ["top 78.0", "top 85.0"], ["top 4.2"]])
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
                let top = (100 * DCPOverlayGeometry.rowBlockTopFraction(row) * 10).rounded() / 10   // as written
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
