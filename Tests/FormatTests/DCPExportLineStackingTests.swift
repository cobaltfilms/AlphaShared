import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// Where the two DCP exporters write each line of a cue that has no line
/// positions of its own, for every number of lines.
///
/// One case was wrong up to 1.7.7: a cue at the default bottom position —
/// typed, or from an SRT — with three lines or more was written with every
/// line at the base height, one over the other, while the preview stacked
/// them. One and two lines were right and are written exactly as before;
/// every other placement here is pinned as 1.7.7 wrote it.
final class DCPExportLineStackingTests: XCTestCase {

    private enum Dialect { case smpte, interop }

    private func cue(lines: Int, at vertical: VerticalPosition? = nil) -> Subtitle {
        var sub = Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
                           endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
                           textBlocks: (1...lines).map { TextBlock(plainText: "Line \($0)") })
        if let vertical {
            sub.verticalPosition = vertical
            sub.useCustomPosition = true
        }
        return sub
    }

    /// Every `<Text>` element of the export, as written.
    private func texts(_ sub: Subtitle, _ dialect: Dialect, options: ExportOptions? = nil,
                       trackDefault: VerticalPosition? = nil) throws -> [String] {
        var track = Track(name: "A Quiet Sea", language: "en", subtitles: [sub], frameRate: .fps24)
        if let trackDefault { track.defaultVerticalPosition = trackDefault }
        let data = dialect == .smpte ? try DCPSMPTEExporter.export([track], options: options)
                                     : try DCPInterOpExporter.export([track], options: options)
        return String(decoding: data, as: UTF8.self)
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("<Text ") }
    }

    /// The elements a cue of `positions.count` lines is expected to be
    /// written as, spelled out attribute for attribute.
    private func expected(_ dialect: Dialect, _ valign: String, _ positions: [String]) -> [String] {
        positions.enumerated().map { (index, position) in
            switch dialect {
            case .smpte:
                return "<Text Vposition=\"\(position)\" Halign=\"center\" Direction=\"ltr\" Valign=\"\(valign)\" Hposition=\"0.0\">Line \(index + 1)</Text>"
            case .interop:
                return "<Text VPosition=\"\(position)\" HAlign=\"center\" Direction=\"horizontal\" HPosition=\"0.0\" VAlign=\"\(valign)\">Line \(index + 1)</Text>"
            }
        }
    }

    // MARK: - The correction

    /// The default bottom position, default export (base 8, line height 7).
    ///
    /// One and two lines, unchanged from 1.7.7:
    ///
    ///     <Text Vposition="8.0" … Valign="bottom" …>Line 1</Text>
    ///
    ///     <Text Vposition="15.0" … Valign="bottom" …>Line 1</Text>
    ///     <Text Vposition="8.0" … Valign="bottom" …>Line 2</Text>
    ///
    /// Three lines, before (1.7.7) → after:
    ///
    ///     <Text Vposition="8.0" …>Line 1</Text>      <Text Vposition="22.0" …>Line 1</Text>
    ///     <Text Vposition="8.0" …>Line 2</Text>  →   <Text Vposition="15.0" …>Line 2</Text>
    ///     <Text Vposition="8.0" …>Line 3</Text>      <Text Vposition="8.0" …>Line 3</Text>
    ///
    /// Four lines, before → after: 8.0, 8.0, 8.0, 8.0 → 29.0, 22.0, 15.0, 8.0.
    /// InterOp wrote the same numbers in `VPosition` and is corrected the
    /// same way.
    func testLinesAtTheDefaultBottomPositionStackUpwardForAnyNumberOfLines() throws {
        // Spelled out once in full, for each dialect.
        XCTAssertEqual(try texts(cue(lines: 3), .smpte), [
            "<Text Vposition=\"22.0\" Halign=\"center\" Direction=\"ltr\" Valign=\"bottom\" Hposition=\"0.0\">Line 1</Text>",
            "<Text Vposition=\"15.0\" Halign=\"center\" Direction=\"ltr\" Valign=\"bottom\" Hposition=\"0.0\">Line 2</Text>",
            "<Text Vposition=\"8.0\" Halign=\"center\" Direction=\"ltr\" Valign=\"bottom\" Hposition=\"0.0\">Line 3</Text>"])
        XCTAssertEqual(try texts(cue(lines: 3), .interop), [
            "<Text VPosition=\"22.0\" HAlign=\"center\" Direction=\"horizontal\" HPosition=\"0.0\" VAlign=\"bottom\">Line 1</Text>",
            "<Text VPosition=\"15.0\" HAlign=\"center\" Direction=\"horizontal\" HPosition=\"0.0\" VAlign=\"bottom\">Line 2</Text>",
            "<Text VPosition=\"8.0\" HAlign=\"center\" Direction=\"horizontal\" HPosition=\"0.0\" VAlign=\"bottom\">Line 3</Text>"])

        for dialect in [Dialect.smpte, .interop] {
            // Unchanged from 1.7.7.
            XCTAssertEqual(try texts(cue(lines: 1), dialect), expected(dialect, "bottom", ["8.0"]))
            XCTAssertEqual(try texts(cue(lines: 2), dialect), expected(dialect, "bottom", ["15.0", "8.0"]))
            // Corrected: 1.7.7 wrote "8.0" on every line.
            XCTAssertEqual(try texts(cue(lines: 3), dialect), expected(dialect, "bottom", ["22.0", "15.0", "8.0"]))
            XCTAssertEqual(try texts(cue(lines: 4), dialect),
                           expected(dialect, "bottom", ["29.0", "22.0", "15.0", "8.0"]))
            // The same for a cue that names the bottom position itself.
            XCTAssertEqual(try texts(cue(lines: 2, at: .bottom), dialect), expected(dialect, "bottom", ["15.0", "8.0"]))
            XCTAssertEqual(try texts(cue(lines: 3, at: .bottom), dialect),
                           expected(dialect, "bottom", ["22.0", "15.0", "8.0"]))
        }
    }

    /// The export's own V position and line height (10 and 6): one and two
    /// lines as 1.7.7 wrote them (10.0; 16.0, 10.0); three lines were
    /// 10.0, 10.0, 10.0 and are 22.0, 16.0, 10.0.
    func testTheStackUsesTheExportsBaseAndLineHeight() throws {
        var options = ExportOptions()
        options.vPosition = 10
        options.lineHeight = 6
        for dialect in [Dialect.smpte, .interop] {
            XCTAssertEqual(try texts(cue(lines: 1), dialect, options: options), expected(dialect, "bottom", ["10.0"]))
            XCTAssertEqual(try texts(cue(lines: 2), dialect, options: options),
                           expected(dialect, "bottom", ["16.0", "10.0"]))
            XCTAssertEqual(try texts(cue(lines: 3), dialect, options: options),
                           expected(dialect, "bottom", ["22.0", "16.0", "10.0"]))
        }
        // A base of 0 and one line is written as it was, not clamped.
        options.vPosition = 0
        XCTAssertEqual(try texts(cue(lines: 1), .smpte, options: options), expected(.smpte, "bottom", ["0.0"]))
        XCTAssertEqual(try texts(cue(lines: 2), .smpte, options: options), expected(.smpte, "bottom", ["6.0", "0.0"]))
    }

    // MARK: - What 1.7.7 already wrote, unchanged

    /// Top and centre positions stacked every number of lines already: down
    /// from the top margin, and about the centre.
    func testTopAndCentreStacksAreAsTheyWere() throws {
        for dialect in [Dialect.smpte, .interop] {
            XCTAssertEqual(try texts(cue(lines: 1, at: .top), dialect), expected(dialect, "top", ["8.0"]))
            XCTAssertEqual(try texts(cue(lines: 2, at: .top), dialect), expected(dialect, "top", ["8.0", "15.0"]))
            XCTAssertEqual(try texts(cue(lines: 3, at: .top), dialect), expected(dialect, "top", ["8.0", "15.0", "22.0"]))
            XCTAssertEqual(try texts(cue(lines: 4, at: .top), dialect),
                           expected(dialect, "top", ["8.0", "15.0", "22.0", "29.0"]))
            XCTAssertEqual(try texts(cue(lines: 1, at: .center), dialect), expected(dialect, "center", ["0.0"]))
            XCTAssertEqual(try texts(cue(lines: 2, at: .center), dialect), expected(dialect, "center", ["-3.5", "3.5"]))
            XCTAssertEqual(try texts(cue(lines: 3, at: .center), dialect),
                           expected(dialect, "center", ["-7.0", "0.0", "7.0"]))
            XCTAssertEqual(try texts(cue(lines: 4, at: .center), dialect),
                           expected(dialect, "center", ["-10.5", "-3.5", "3.5", "10.5"]))
        }
    }

    /// A percentage — on the cue, or as the track's position — stacked every
    /// number of lines already.
    func testPercentageStacksAreAsTheyWere() throws {
        for dialect in [Dialect.smpte, .interop] {
            XCTAssertEqual(try texts(cue(lines: 1, at: .percentage(12)), dialect), expected(dialect, "bottom", ["12.0"]))
            XCTAssertEqual(try texts(cue(lines: 3, at: .percentage(12)), dialect),
                           expected(dialect, "bottom", ["26.0", "19.0", "12.0"]))
            XCTAssertEqual(try texts(cue(lines: 3), dialect, trackDefault: .percentage(11)),
                           expected(dialect, "bottom", ["25.0", "18.0", "11.0"]))
        }
    }

    /// Rows and line shifts are NOT corrected here, and are pinned as 1.7.7
    /// writes them so that nothing about them changes unnoticed. What a
    /// teletext row is on a cinema picture is not settled in this package
    /// (the preview, the WebVTT writer and the STL writer each read it
    /// differently), so no number is put in its place.
    ///
    /// ST 428-7 writes the row number itself as a percentage up from the
    /// bottom, on every line; InterOp ignores the row and writes the base,
    /// stacking two lines and no other number. A line shift is ignored by
    /// both.
    func testRowsAndLineShiftsAreWrittenAsTheyWere() throws {
        XCTAssertEqual(try texts(cue(lines: 1, at: .row(20)), .smpte), expected(.smpte, "bottom", ["20"]))
        XCTAssertEqual(try texts(cue(lines: 2, at: .row(20)), .smpte), expected(.smpte, "bottom", ["20", "20"]))
        XCTAssertEqual(try texts(cue(lines: 3, at: .row(20)), .smpte), expected(.smpte, "bottom", ["20", "20", "20"]))
        XCTAssertEqual(try texts(cue(lines: 1, at: .row(20)), .interop), expected(.interop, "bottom", ["8.0"]))
        XCTAssertEqual(try texts(cue(lines: 2, at: .row(20)), .interop), expected(.interop, "bottom", ["15.0", "8.0"]))
        XCTAssertEqual(try texts(cue(lines: 3, at: .row(20)), .interop),
                       expected(.interop, "bottom", ["8.0", "8.0", "8.0"]))

        XCTAssertEqual(try texts(cue(lines: 1, at: .lineShift(2)), .smpte), expected(.smpte, "bottom", ["8.0"]))
        XCTAssertEqual(try texts(cue(lines: 2, at: .lineShift(2)), .smpte), expected(.smpte, "bottom", ["8.0", "8.0"]))
        XCTAssertEqual(try texts(cue(lines: 3, at: .lineShift(2)), .smpte),
                       expected(.smpte, "bottom", ["8.0", "8.0", "8.0"]))
        XCTAssertEqual(try texts(cue(lines: 1, at: .lineShift(2)), .interop), expected(.interop, "bottom", ["8.0"]))
        XCTAssertEqual(try texts(cue(lines: 2, at: .lineShift(2)), .interop),
                       expected(.interop, "bottom", ["15.0", "8.0"]))
        XCTAssertEqual(try texts(cue(lines: 3, at: .lineShift(2)), .interop),
                       expected(.interop, "bottom", ["8.0", "8.0", "8.0"]))
    }

    /// "From these settings" places every cue from the export's V position
    /// as a percentage, which stacked already.
    func testFromSettingsIsAsItWas() throws {
        var options = ExportOptions()
        options.extra[DCPPositionSource.optionKey] = DCPPositionSource.settings.rawValue
        for dialect in [Dialect.smpte, .interop] {
            XCTAssertEqual(try texts(cue(lines: 3), dialect, options: options),
                           expected(dialect, "bottom", ["22.0", "15.0", "8.0"]))
            XCTAssertEqual(try texts(cue(lines: 3, at: .row(20)), dialect, options: options),
                           expected(dialect, "bottom", ["22.0", "15.0", "8.0"]))
        }
    }
}
