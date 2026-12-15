import XCTest
import CryptoKit
import AlphaSubCore
@testable import AlphaSubFormats

/// The conformance check asks the on-screen overlap check once per list, and
/// a caller that needs both lists (the pre-export summary and the per-cue
/// rows) gets them from one ask: `ConformanceValidator.exportFindings`.
///
/// Asking is not free even when the answer is remembered: the question's key
/// reads every cue and digests the font file. `validate` used to ask twice
/// (its summary, then its "same height" findings).
///
/// Nothing about a finding changed with that: `testTheFindingsAreWhatTheyWere`
/// holds every list of a synthetic corpus against digests recorded BEFORE the
/// change. Synthetic text only; no font file (the check's own estimate), so
/// the lists are the same on every machine.
final class ConformanceOverlapOnceTests: XCTestCase {

    typealias Check = SubtitleOverlapCheck

    // MARK: Corpus

    private func tc(_ frames: Int64) -> Timecode { Timecode(totalFrames: frames, frameRate: .fps24) }

    private func cue(_ text: String, _ from: Int64, _ to: Int64) -> Subtitle {
        Subtitle(startTime: tc(from), endTime: tc(to),
                 textBlocks: text.components(separatedBy: "\n").map { TextBlock(plainText: $0) })
    }

    private func placed(_ text: String, _ from: Int64, _ to: Int64,
                        vertical: VerticalPosition,
                        horizontal: HorizontalPosition = .centered,
                        alignment: TextAlignment = .center) -> Subtitle {
        Subtitle(startTime: tc(from), endTime: tc(to),
                 textBlocks: text.components(separatedBy: "\n").map { TextBlock(plainText: $0) },
                 verticalPosition: vertical, horizontalPosition: horizontal,
                 alignment: alignment, useCustomPosition: true)
    }

    private func perLine(_ lines: [(String, Double)], _ from: Int64, _ to: Int64) -> Subtitle {
        let blocks = lines.map { TextBlock(plainText: $0.0, verticalPosition: .percentage($0.1),
                                           horizontalPosition: .centered) }
        return Subtitle(startTime: tc(from), endTime: tc(to), textBlocks: blocks,
                        verticalPosition: .percentage(lines.map(\.1).min() ?? 8),
                        horizontalPosition: .centered, alignment: .center,
                        useCustomPosition: true)
    }

    private func smpte(size: String = "42", _ subs: [(String, String, [String])]) throws -> Track {
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
        <Id>urn:uuid:5d2c7f8e-1a7b-4f0e-9c55-0a1b2c3d4e5f</Id>
        <ContentTitleText>ExampleFilm</ContentTitleText>
        <IssueDate>2026-12-01T00:00:00+00:00</IssueDate>
        <ReelNumber>1</ReelNumber><Language>en</Language>
        <EditRate>24 1</EditRate><TimeCodeRate>24</TimeCodeRate>
        <StartTime>00:00:00:00</StartTime>
        <SubtitleList><Font ID="f" Size="\(size)">
        """
        for (i, s) in subs.enumerated() {
            xml += "<Subtitle SpotNumber=\"\(i + 1)\" TimeIn=\"\(s.0)\" TimeOut=\"\(s.1)\">" + s.2.joined() + "</Subtitle>\n"
        }
        xml += "</Font></SubtitleList></SubtitleReel>"
        return try XCTUnwrap(DCPSMPTEImporter.import(Data(xml.utf8)).first)
    }

    private func interop(size: String = "42", _ subs: [(String, String, [String])]) throws -> Track {
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCSubtitle Version="1.0"><SubtitleID>5d2c7f8e-1a7b-4f0e-9c55-0a1b2c3d4e5f</SubtitleID>
        <MovieTitle>ExampleFilm</MovieTitle><ReelNumber>1</ReelNumber><Language>en</Language>
        <Font Id="f" Size="\(size)">
        """
        for (i, s) in subs.enumerated() {
            xml += "<Subtitle SpotNumber=\"\(i + 1)\" TimeIn=\"\(s.0)\" TimeOut=\"\(s.1)\">" + s.2.joined() + "</Subtitle>\n"
        }
        xml += "</Font></DCSubtitle>"
        return try XCTUnwrap(DCPInterOpImporter.import(Data(xml.utf8)).first)
    }

    private func text(_ valign: String, _ v: Double, _ body: String = "An ordinary line of dialogue") -> String {
        "<Text Valign=\"\(valign)\" Vposition=\"\(v)\" Halign=\"center\" Hposition=\"0\">\(body)</Text>"
    }

    private struct Case {
        let name: String
        let track: Track
        var options: ExportOptions? = nil
        var picture: CGSize? = nil
        var expectedFrameRate: FrameRate? = nil
    }

    /// What a subtitler writes and what goes wrong, for an export: every
    /// placement the writers know (default bottom, top, percentages, lines
    /// with their own height, teletext rows, line shifts, three-line
    /// stacks), the options that move them, and tracks that came from a file.
    private func exportCases() throws -> [Case] {
        var cases: [Case] = []
        func add(_ name: String, _ subs: [Subtitle], options: ExportOptions? = nil, picture: CGSize? = nil,
                 expected: FrameRate? = nil, default vertical: VerticalPosition? = nil) {
            var t = Track(name: "Test", subtitles: subs)
            if let vertical { t.defaultVerticalPosition = vertical }
            cases.append(Case(name: name, track: t, options: options, picture: picture, expectedFrameRate: expected))
        }
        var settings = ExportOptions()
        settings.extra[DCPPositionSource.optionKey] = DCPPositionSource.settings.rawValue
        var noLineHeight = ExportOptions(); noLineHeight.lineHeight = 0
        var large = ExportOptions(); large.fontSize = 72
        var at25 = ExportOptions(); at25.sourceFrameRate = .fps25

        add("ordinary", [cue("The first line of an ordinary cue\nand its second line", 0, 48),
                         cue("Another cue, one line", 52, 100)])
        add("same place, same time", [cue("First line", 24, 96), cue("Second line", 72, 144),
                                      cue("Third line", 200, 250)])
        add("top and bottom", [placed("A speaker at the top", 0, 60, vertical: .safeArea(.top)),
                               cue("Another speaker at the bottom\non two lines", 0, 60)])
        add("three lines at the default bottom", [cue("Three lines at the default place\nthe second of them\nand the third", 0, 60),
                                                 cue("A cue that runs into it", 40, 100)])
        add("percentages apart and together", [placed("A caption placed high", 0, 50, vertical: .percentage(70)),
                                               cue("Dialogue at the usual place", 0, 50),
                                               placed("A line a little higher", 60, 110, vertical: .percentage(12)),
                                               cue("A line at the usual place", 60, 110)])
        add("percentages at size 72", [placed("A line a little higher", 60, 110, vertical: .percentage(12)),
                                       cue("A line at the usual place", 60, 110)], options: large)
        add("lines with their own heights", [perLine([("First line", 15), ("Second line", 8)], 24, 96),
                                            perLine([("Third line", 15), ("Fourth line", 8)], 72, 144),
                                            perLine([("Two lines", 8), ("at one height", 8)], 200, 260)])
        add("side by side", [placed("A long line placed on the left side of it", 0, 48, vertical: .percentage(8),
                                    horizontal: .percentage(30)),
                             placed("A long line placed on the right side of it", 0, 48, vertical: .percentage(8),
                                    horizontal: .percentage(70))])
        add("side by side on Scope", [placed("A long line placed on the left side of it", 0, 48, vertical: .percentage(8),
                                             horizontal: .percentage(30)),
                                      placed("A long line placed on the right side of it", 0, 48, vertical: .percentage(8),
                                             horizontal: .percentage(70))],
            picture: CGSize(width: 2048, height: 858))
        add("teletext rows", [placed("One line on a row", 0, 48, vertical: .row(20)),
                              placed("Two lines on a row\nthe second of them", 60, 110, vertical: .row(18)),
                              placed("Three lines on a row\nthe second\nand the third", 120, 170, vertical: .row(21)),
                              placed("A row near the foot", 180, 230, vertical: .row(23)),
                              cue("Dialogue under the last row", 200, 250)])
        add("line shifts", [placed("Two lines shifted\nthe second of them", 0, 48, vertical: .lineShift(2)),
                            placed("Three lines shifted\nthe second\nand the third", 60, 110, vertical: .lineShift(1)),
                            cue("Dialogue under the shifted lines", 80, 130)])
        add("a line height of zero", [perLine([("First line", 8), ("Second line", 8)], 0, 48),
                                     cue("Two lines at the default place\nthe second of them", 60, 110)],
            options: noLineHeight)
        add("layout from the settings", [placed("A speaker at the top", 0, 60, vertical: .safeArea(.top)),
                                         cue("Another speaker at the bottom", 0, 60),
                                         placed("Three lines on a row\nthe second\nand the third", 120, 170, vertical: .row(21))],
            options: settings)
        add("a track default in percent", [cue("First line\nSecond line", 0, 48), cue("A cue that runs into it", 30, 90)],
            default: .percentage(20))
        add("rules of the format too", [cue("Too short", 0, 3), cue("First line", 24, 96), cue("Second line", 72, 144),
                                        placed("Two lines shifted\nthe second of them", 200, 260, vertical: .lineShift(2))],
            expected: .fps25)
        add("another frame rate asked", [cue("First line", 24, 96), cue("Second line", 72, 144)], options: at25)
        add("no cue", [])

        // More cues on screen at once than each is compared with.
        var crowd = [placed("A long cue at the bottom", 0, 2_000, vertical: .percentage(8))]
        for i in 0..<70 {
            crowd.append(placed("x", Int64(10 + i), 2_000, vertical: .percentage(30 + Double(i) * 0.9),
                                horizontal: .percentage(Double(2 + i)), alignment: .left))
        }
        crowd.append(placed("A late cue on top of it", 500, 600, vertical: .percentage(8)))
        add("a crowded passage", crowd)
        // More cues drawn over another than are listed.
        var many: [Subtitle] = []
        for i in 0..<230 {
            many.append(cue("First of a pair", Int64(i) * 200, Int64(i) * 200 + 96))
            many.append(cue("Second of a pair", Int64(i) * 200 + 48, Int64(i) * 200 + 144))
        }
        add("more than are listed", many)

        // Tracks that came from a file, about to be exported.
        cases.append(Case(name: "an SMPTE import",
                          track: try smpte([("00:00:01:00", "00:00:03:00", [text("bottom", 10, "A line in the file")]),
                                            ("00:00:02:00", "00:00:04:00", [text("bottom", 10, "Another line, same place")]),
                                            ("00:00:05:00", "00:00:07:00", [text("bottom", 15, "First line"), text("bottom", 8, "Second line")])])))
        cases.append(Case(name: "an InterOp import",
                          track: try interop([("00:00:01:000", "00:00:03:000", [text("top", 10, "A line at the top")]),
                                              ("00:00:02:000", "00:00:04:000", [text("top", 10, "Another line at the top")])])))
        return cases
    }

    /// Files as they are: the file judgement, which no export touches.
    private func fileCases() throws -> [Case] {
        var edited = try smpte([("00:00:01:00", "00:00:03:00", [text("bottom", 10, "A line in the file")]),
                                ("00:00:02:00", "00:00:04:00", [text("bottom", 10, "Another line, same place")]),
                                ("00:00:05:00", "00:00:06:00", [text("bottom", 10, "A third line")])])
        edited.subtitles[2].textBlocks = [TextBlock(plainText: "A third line, reworded")]
        return [
            Case(name: "an SMPTE file, lines in one place",
                 track: try smpte([("00:00:01:00", "00:00:03:00", [text("bottom", 10, "A line in the file")]),
                                   ("00:00:02:00", "00:00:04:00", [text("bottom", 10, "Another line, same place")])])),
            Case(name: "an SMPTE file, top and bottom",
                 track: try smpte([("00:00:01:00", "00:00:03:00", [text("top", 10, "A line at the top")]),
                                   ("00:00:02:00", "00:00:04:00", [text("bottom", 10, "A line at the bottom")])])),
            Case(name: "an SMPTE file, two lines of one cue at one height",
                 track: try smpte(size: "60", [("00:00:01:00", "00:00:04:00", [text("bottom", 10), text("bottom", 11)])]),
                 picture: CGSize(width: 2048, height: 858)),
            Case(name: "an InterOp file, lines in one place",
                 track: try interop([("00:00:01:000", "00:00:03:000", [text("top", 10, "A line at the top")]),
                                     ("00:00:02:000", "00:00:04:000", [text("top", 10, "Another line at the top")])])),
            Case(name: "a file with one cue reworded", track: edited),
            Case(name: "not a file", track: Track(name: "Test", subtitles: [cue("First line", 24, 96), cue("Second line", 72, 144)])),
        ]
    }

    private static let dialects: [FormatID] = [.dcp_smpte, .dcp_interop]

    // MARK: A finding, as text

    /// Everything of a finding but its random id: its place in the list, its
    /// severity and kind, the cues it is anchored to, and every word.
    private func spelled(_ issues: [ConformanceIssue]) -> String {
        issues.enumerated().map { i, issue in
            "\(i)|\(issue.severity)|\(issue.kind.rawValue)|\(issue.cueNumbers)|\(issue.title)|\(issue.detail)|\(issue.fix)"
        }.joined(separator: "\n")
    }

    private func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// Every list the validator gives for the corpus, by name.
    private func lists() throws -> [(name: String, text: String, count: Int, onScreen: Int)] {
        var out: [(String, String, Int, Int)] = []
        func note(_ name: String, _ issues: [ConformanceIssue]) {
            out.append((name, spelled(issues), issues.count, issues.filter { $0.kind == .overlapOnScreen }.count))
        }
        for c in try exportCases() {
            for format in Self.dialects {
                note("\(c.name) / \(format.rawValue) / summary",
                     ConformanceValidator.validate([c.track], formatID: format, options: c.options,
                                                   expectedFrameRate: c.expectedFrameRate, pictureSize: c.picture))
                note("\(c.name) / \(format.rawValue) / per cue",
                     ConformanceValidator.validatePerCue([c.track], formatID: format, options: c.options,
                                                         expectedFrameRate: c.expectedFrameRate, pictureSize: c.picture))
            }
        }
        for c in try fileCases() {
            note("\(c.name) / in the file",
                 ConformanceValidator.onScreenOverlaps(inFile: c.track, pictureSize: c.picture))
        }
        return out
    }

    // MARK: 1. No finding changed

    /// Recorded before `validate` asked once (at the commit this one follows):
    /// the first six bytes of the SHA-256 of each list, spelled as above. A
    /// deliberate change of wording records them again — the failure message
    /// gives the list as it is now.
    private static let recorded: [String: String] = [
        "ordinary / dcp_smpte / summary": "e3b0c44298fc",
        "ordinary / dcp_smpte / per cue": "e3b0c44298fc",
        "ordinary / dcp_interop / summary": "e3b0c44298fc",
        "ordinary / dcp_interop / per cue": "e3b0c44298fc",
        "same place, same time / dcp_smpte / summary": "7c88c8371edf",
        "same place, same time / dcp_smpte / per cue": "6acc227810ab",
        "same place, same time / dcp_interop / summary": "7c88c8371edf",
        "same place, same time / dcp_interop / per cue": "6acc227810ab",
        "top and bottom / dcp_smpte / summary": "e3b0c44298fc",
        "top and bottom / dcp_smpte / per cue": "e3b0c44298fc",
        "top and bottom / dcp_interop / summary": "e3b0c44298fc",
        "top and bottom / dcp_interop / per cue": "e3b0c44298fc",
        "three lines at the default bottom / dcp_smpte / summary": "6afd73f7cf4d",
        "three lines at the default bottom / dcp_smpte / per cue": "1d7ff0c3c9d2",
        "three lines at the default bottom / dcp_interop / summary": "6afd73f7cf4d",
        "three lines at the default bottom / dcp_interop / per cue": "1d7ff0c3c9d2",
        "percentages apart and together / dcp_smpte / summary": "e3b0c44298fc",
        "percentages apart and together / dcp_smpte / per cue": "e3b0c44298fc",
        "percentages apart and together / dcp_interop / summary": "e3b0c44298fc",
        "percentages apart and together / dcp_interop / per cue": "e3b0c44298fc",
        "percentages at size 72 / dcp_smpte / summary": "2c146d1160f1",
        "percentages at size 72 / dcp_smpte / per cue": "59532d871410",
        "percentages at size 72 / dcp_interop / summary": "2c146d1160f1",
        "percentages at size 72 / dcp_interop / per cue": "59532d871410",
        "lines with their own heights / dcp_smpte / summary": "15a9f58d2432",
        "lines with their own heights / dcp_smpte / per cue": "7654121a6418",
        "lines with their own heights / dcp_interop / summary": "15a9f58d2432",
        "lines with their own heights / dcp_interop / per cue": "7654121a6418",
        "side by side / dcp_smpte / summary": "e3b0c44298fc",
        "side by side / dcp_smpte / per cue": "e3b0c44298fc",
        "side by side / dcp_interop / summary": "e3b0c44298fc",
        "side by side / dcp_interop / per cue": "e3b0c44298fc",
        "side by side on Scope / dcp_smpte / summary": "e3b0c44298fc",
        "side by side on Scope / dcp_smpte / per cue": "e3b0c44298fc",
        "side by side on Scope / dcp_interop / summary": "e3b0c44298fc",
        "side by side on Scope / dcp_interop / per cue": "e3b0c44298fc",
        // Re-recorded with the teletext row fix (fix/stl-row-placement):
        // rows are now written on the preview's grid in both dialects, so
        // the old findings were the old placement's — SMPTE wrote each row
        // number up from the bottom on every line (cues 2 and 3 "at one
        // height"), InterOp wrote the base position (cue 3 at one height,
        // row 23 at bottom 8.0 on the dialogue). Now cues 2 and 3 are
        // stacked and row 23 hangs from top 85.0, above the dialogue's
        // baseline at bottom 8.0: at 42 points their capitals do not meet
        // (from 48 they do, and the check says so). An empty list.
        "teletext rows / dcp_smpte / summary": "e3b0c44298fc",
        "teletext rows / dcp_smpte / per cue": "e3b0c44298fc",
        "teletext rows / dcp_interop / summary": "e3b0c44298fc",
        "teletext rows / dcp_interop / per cue": "e3b0c44298fc",
        "line shifts / dcp_smpte / summary": "808fa308f614",
        "line shifts / dcp_smpte / per cue": "19ce75e917c8",
        "line shifts / dcp_interop / summary": "c1e74a36ef6e",
        "line shifts / dcp_interop / per cue": "bcd6f9fe307e",
        "a line height of zero / dcp_smpte / summary": "29e8b6f5a242",
        "a line height of zero / dcp_smpte / per cue": "bb37fe1179f6",
        "a line height of zero / dcp_interop / summary": "29e8b6f5a242",
        "a line height of zero / dcp_interop / per cue": "bb37fe1179f6",
        "layout from the settings / dcp_smpte / summary": "9d60398d4eff",
        "layout from the settings / dcp_smpte / per cue": "b1c1b2ea48aa",
        "layout from the settings / dcp_interop / summary": "9d60398d4eff",
        "layout from the settings / dcp_interop / per cue": "b1c1b2ea48aa",
        "a track default in percent / dcp_smpte / summary": "9561f2d78d4c",
        "a track default in percent / dcp_smpte / per cue": "8e2e48dc0ba4",
        "a track default in percent / dcp_interop / summary": "9561f2d78d4c",
        "a track default in percent / dcp_interop / per cue": "8e2e48dc0ba4",
        "rules of the format too / dcp_smpte / summary": "7b751cffef48",
        "rules of the format too / dcp_smpte / per cue": "1707b5fb4af0",
        "rules of the format too / dcp_interop / summary": "06f607e70215",
        "rules of the format too / dcp_interop / per cue": "d271d348566f",
        "another frame rate asked / dcp_smpte / summary": "7c88c8371edf",
        "another frame rate asked / dcp_smpte / per cue": "6acc227810ab",
        "another frame rate asked / dcp_interop / summary": "8decc2361371",
        "another frame rate asked / dcp_interop / per cue": "6acc227810ab",
        "no cue / dcp_smpte / summary": "e3b0c44298fc",
        "no cue / dcp_smpte / per cue": "e3b0c44298fc",
        "no cue / dcp_interop / summary": "e3b0c44298fc",
        "no cue / dcp_interop / per cue": "e3b0c44298fc",
        "a crowded passage / dcp_smpte / summary": "c835586058c2",
        "a crowded passage / dcp_smpte / per cue": "c835586058c2",
        "a crowded passage / dcp_interop / summary": "c835586058c2",
        "a crowded passage / dcp_interop / per cue": "c835586058c2",
        "more than are listed / dcp_smpte / summary": "2a8f2d4b4830",
        "more than are listed / dcp_smpte / per cue": "5de01592b0e5",
        "more than are listed / dcp_interop / summary": "2a8f2d4b4830",
        "more than are listed / dcp_interop / per cue": "5de01592b0e5",
        "an SMPTE import / dcp_smpte / summary": "d00ba1006dbd",
        "an SMPTE import / dcp_smpte / per cue": "f5e4f32f1fd0",
        "an SMPTE import / dcp_interop / summary": "d00ba1006dbd",
        "an SMPTE import / dcp_interop / per cue": "f5e4f32f1fd0",
        "an InterOp import / dcp_smpte / summary": "d00ba1006dbd",
        "an InterOp import / dcp_smpte / per cue": "f5e4f32f1fd0",
        "an InterOp import / dcp_interop / summary": "d00ba1006dbd",
        "an InterOp import / dcp_interop / per cue": "f5e4f32f1fd0",
        "an SMPTE file, lines in one place / in the file": "f5e4f32f1fd0",
        "an SMPTE file, top and bottom / in the file": "e3b0c44298fc",
        "an SMPTE file, two lines of one cue at one height / in the file": "73a8f8696550",
        "an InterOp file, lines in one place / in the file": "f5e4f32f1fd0",
        "a file with one cue reworded / in the file": "b9163717ee7f",
        "not a file / in the file": "e3b0c44298fc",
    ]

    func testTheFindingsAreWhatTheyWere() throws {
        let all = try lists()
        XCTAssertEqual(all.count, Self.recorded.count, "every list of the corpus is recorded")
        var total = 0, onScreen = 0
        for list in all {
            total += list.count
            onScreen += list.onScreen
            XCTAssertEqual(digest(list.text), Self.recorded[list.name],
                           "\(list.name) is now:\n\(list.text)")
        }
        // The corpus says something: these are findings, not empty lists.
        // 488 and 478 before the teletext row fix: its six findings are
        // gone (see the "teletext rows" digests).
        XCTAssertEqual(total, 482)
        XCTAssertEqual(onScreen, 472)
    }

    // MARK: 2. Both lists from one ask

    /// `exportFindings` is `validate` and `validatePerCue`, word for word,
    /// for the DCP dialects and for formats that place no line.
    func testBothListsAreTheTwoListsApart() throws {
        for c in try exportCases() {
            for format in Self.dialects + [.srt, .stl, .ttml_davinci] {
                let both = ConformanceValidator.exportFindings([c.track], formatID: format, options: c.options,
                                                               expectedFrameRate: c.expectedFrameRate,
                                                               pictureSize: c.picture)
                XCTAssertEqual(spelled(both.summary),
                               spelled(ConformanceValidator.validate([c.track], formatID: format, options: c.options,
                                                                     expectedFrameRate: c.expectedFrameRate,
                                                                     pictureSize: c.picture)),
                               "\(c.name) / \(format.rawValue)")
                XCTAssertEqual(spelled(both.perCue),
                               spelled(ConformanceValidator.validatePerCue([c.track], formatID: format, options: c.options,
                                                                           expectedFrameRate: c.expectedFrameRate,
                                                                           pictureSize: c.picture)),
                               "\(c.name) / \(format.rawValue)")
            }
        }
        // No track, or a format without a delivery spec: two empty lists.
        let none = ConformanceValidator.exportFindings([], formatID: .dcp_smpte)
        XCTAssertTrue(none.summary.isEmpty && none.perCue.isEmpty)
    }

    /// The on-screen findings keep their place in the summary: after the
    /// format's own rules, the count first, then the lines written at one
    /// height, and before the frame-rate warning.
    func testTheSummaryKeepsItsOrder() throws {
        let c = try XCTUnwrap(try exportCases().first { $0.name == "rules of the format too" })
        let summary = ConformanceValidator.validate([c.track], formatID: .dcp_smpte,
                                                    expectedFrameRate: c.expectedFrameRate)
        XCTAssertEqual(summary.map(\.kind), [.cueTooShort, .overlapOnScreen, .overlapOnScreen, .frameRateMismatch])
        XCTAssertEqual(summary.map(\.title)[1...2], ["Subtitles overlap on screen", "Lines written at the same height"])
        XCTAssertEqual(summary.map(\.cueNumbers)[1...2], [[3], [4]])
    }

    // MARK: 3. How often the check is asked

    /// A track nobody asked about yet (a new track has a new id), so nothing
    /// is remembered for it.
    private func fresh() -> Track {
        Track(name: "Test", subtitles: [cue("First line", 24, 96), cue("Second line", 72, 144),
                                        placed("Three lines shifted\nthe second\nand the third", 200, 260,
                                               vertical: .lineShift(2))])
    }

    private func counting(_ body: () -> Void) -> Check.Counts {
        let before = Check.counts
        body()
        let after = Check.counts
        return Check.Counts(asked: after.asked - before.asked, measured: after.measured - before.measured)
    }

    func testEachListAsksOnce() {
        for format in Self.dialects {
            var t = fresh()
            // The summary: its count and its "same height" finding, one ask.
            XCTAssertEqual(counting { _ = ConformanceValidator.validate([t], formatID: format) },
                           Check.Counts(asked: 1, measured: 1), "\(format)")
            // The rows of the same track: asked again, answered from memory.
            XCTAssertEqual(counting { _ = ConformanceValidator.validatePerCue([t], formatID: format) },
                           Check.Counts(asked: 1, measured: 0), "\(format)")
            // Both lists together: one ask for the two.
            t = fresh()
            var both: ConformanceValidator.ExportFindings?
            XCTAssertEqual(counting { both = ConformanceValidator.exportFindings([t], formatID: format) },
                           Check.Counts(asked: 1, measured: 1), "\(format)")
            XCTAssertEqual(both?.summary.filter { $0.kind == .overlapOnScreen }.count, 2)
            XCTAssertEqual(both?.perCue.filter { $0.kind == .overlapOnScreen }.count, 2)
        }
        // A format that places no line never asks.
        XCTAssertEqual(counting { _ = ConformanceValidator.exportFindings([fresh()], formatID: .srt) },
                       Check.Counts(asked: 0, measured: 0))
        XCTAssertEqual(counting { _ = ConformanceValidator.validate([fresh()], formatID: .stl) },
                       Check.Counts(asked: 0, measured: 0))
    }
}
