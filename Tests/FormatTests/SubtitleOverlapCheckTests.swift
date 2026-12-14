import XCTest
import CoreText
import AlphaSubCore
@testable import AlphaSubFormats

/// Subtitles drawn over each other: on screen at the same time, their text in
/// the same place. GitHub issue cobaltfilms/AlphaSub#13 — a DCP in which two
/// lines covered each other on the picture.
///
/// Two questions are asked, and kept apart: what an export WILL WRITE
/// (`checkExport`) and what a file SAYS (`checkFile`).
final class SubtitleOverlapCheckTests: XCTestCase {

    typealias Check = SubtitleOverlapCheck
    typealias Measurer = SubtitleOverlapCheck.Measurer

    // MARK: Helpers

    private func tc(_ frames: Int64) -> Timecode { Timecode(totalFrames: frames, frameRate: .fps24) }

    /// A cue hung from the track's default position (safe-area bottom,
    /// centred), one block per line.
    private func cue(_ text: String, _ from: Int64, _ to: Int64) -> Subtitle {
        Subtitle(startTime: tc(from), endTime: tc(to),
                 textBlocks: text.components(separatedBy: "\n").map { TextBlock(plainText: $0) })
    }

    /// A cue at its own position, as a hand-placed cue is.
    private func placed(_ text: String, _ from: Int64, _ to: Int64,
                        vertical: VerticalPosition,
                        horizontal: HorizontalPosition = .centered,
                        alignment: TextAlignment = .center) -> Subtitle {
        Subtitle(startTime: tc(from), endTime: tc(to),
                 textBlocks: text.components(separatedBy: "\n").map { TextBlock(plainText: $0) },
                 verticalPosition: vertical, horizontalPosition: horizontal,
                 alignment: alignment, useCustomPosition: true)
    }

    /// A cue whose lines carry their own positions (model percent), as one
    /// placed line by line in the editor.
    private func perLine(_ lines: [(String, Double)], _ from: Int64, _ to: Int64) -> Subtitle {
        let blocks = lines.map { TextBlock(plainText: $0.0, verticalPosition: .percentage($0.1),
                                           horizontalPosition: .centered) }
        return Subtitle(startTime: tc(from), endTime: tc(to), textBlocks: blocks,
                        verticalPosition: .percentage(lines.map(\.1).min() ?? 8),
                        horizontalPosition: .centered, alignment: .center,
                        useCustomPosition: true)
    }

    private func track(_ subs: [Subtitle]) -> Track { Track(name: "Test", subtitles: subs) }

    /// An installed font standing for the package's.
    private let helvetica = Check.FontSource.named("Helvetica")
    private let scope = CGSize(width: 2048, height: 858)

    /// What the export of `t` will put over what: Size 42 unless the track
    /// or the options say otherwise.
    private func written(_ t: Track, as format: FormatID = .dcp_smpte, options: ExportOptions? = nil,
                         font: Check.FontSource? = nil, picture: CGSize? = nil) -> [Check.Collision] {
        var options = options
        if options?.fontSize == nil, t.metadata["dcp_font_size"] == nil {
            options = options ?? ExportOptions()
            options?.fontSize = 42
        }
        var layout = Check.Layout.export(track: t, options: options, pictureSize: picture)
        layout.font = font ?? helvetica
        return Check.checkExport(of: t, formatID: format, options: options, layout: layout).collisions
    }

    private func written(_ subs: [Subtitle], font: Check.FontSource? = nil) -> [Check.Collision] {
        written(track(subs), font: font)
    }

    /// What the file `t` was imported from puts over what.
    private func inFile(_ t: Track, font: Check.FontSource? = nil, picture: CGSize? = nil) -> [Check.Collision] {
        Check.checkFile(t, layout: .file(track: t, pictureSize: picture, font: font ?? helvetica)).collisions
    }

    /// An ST 428-7 reel with one `<Subtitle>` per entry.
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
            xml += "<Subtitle SpotNumber=\"\(i + 1)\" TimeIn=\"\(s.0)\" TimeOut=\"\(s.1)\">"
            xml += s.2.joined()
            xml += "</Subtitle>\n"
        }
        xml += "</Font></SubtitleList></SubtitleReel>"
        return try XCTUnwrap(DCPSMPTEImporter.import(Data(xml.utf8)).first)
    }

    /// A CineCanvas document with one `<Subtitle>` per entry.
    private func interop(size: String = "42", _ subs: [(String, String, [String])]) throws -> Track {
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCSubtitle Version="1.0"><SubtitleID>5d2c7f8e-1a7b-4f0e-9c55-0a1b2c3d4e5f</SubtitleID>
        <MovieTitle>ExampleFilm</MovieTitle><ReelNumber>1</ReelNumber><Language>en</Language>
        <Font Id="f" Size="\(size)">
        """
        for (i, s) in subs.enumerated() {
            xml += "<Subtitle SpotNumber=\"\(i + 1)\" TimeIn=\"\(s.0)\" TimeOut=\"\(s.1)\">"
            xml += s.2.joined()
            xml += "</Subtitle>\n"
        }
        xml += "</Font></DCSubtitle>"
        return try XCTUnwrap(DCPInterOpImporter.import(Data(xml.utf8)).first)
    }

    private func text(_ valign: String, _ v: Double, _ body: String = "An ordinary line of dialogue",
                      halign: String = "center", h: Double = 0) -> String {
        "<Text Valign=\"\(valign)\" Vposition=\"\(v)\" Halign=\"\(halign)\" Hposition=\"\(h)\">\(body)</Text>"
    }

    private let once = ("00:00:01:00", "00:00:04:00")

    /// One cue of two lines, as a file.
    private func pair(_ a: String, _ b: String, size: String = "42") throws -> Track {
        try smpte(size: size, [(once.0, once.1, [a, b])])
    }

    // MARK: - 1. A crafted file cannot make a project unsaveable

    /// `Vposition="nan"` was kept as it came and `JSONEncoder` refused the
    /// project. Only finite numbers on the picture are kept, in both formats.
    func testACraftedPositionCannotMakeAProjectUnsaveable() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]   // as ProjectArchive writes
        let crafted = ["nan", "inf", "-inf", "1e999", "1e300", "-1e300", "250", "-250", "NaN", "infinity"]
        for value in crafted {
            let vertical = try smpte([(once.0, once.1,
                                       ["<Text Valign=\"bottom\" Vposition=\"\(value)\">One line</Text>",
                                        text("bottom", 8, "A sound line")])])
            let horizontal = try smpte([(once.0, once.1,
                                         ["<Text Valign=\"bottom\" Vposition=\"8\" Halign=\"left\" Hposition=\"\(value)\">One line</Text>"])])
            let cinecanvas = try interop([(once.0 + "0", once.1 + "0",
                                           ["<Text VAlign=\"bottom\" VPosition=\"\(value)\" HAlign=\"left\" HPosition=\"\(value)\">One line</Text>"])])
            let nested = try smpte([(once.0, once.1,
                                     ["<Font Size=\"\(value)\">" + text("bottom", 8) + "</Font>"])])
            for (name, t) in [("Vposition", vertical), ("Hposition", horizontal),
                              ("InterOp", cinecanvas), ("Font Size", nested)] {
                let document = SubtitleDocument(tracks: [t])
                XCTAssertNoThrow(try encoder.encode(document), "\(name)=\(value)")
                for block in t.subtitles.flatMap(\.textBlocks) {
                    guard let anchor = block.dcpAnchor else { continue }
                    XCTAssertTrue(DCPLineAnchor.positionRange.contains(anchor.vposition), "\(name)=\(value)")
                    XCTAssertTrue(DCPLineAnchor.positionRange.contains(anchor.hposition), "\(name)=\(value)")
                    if let size = anchor.fontSize {
                        XCTAssertTrue(DCPLineAnchor.sizeRange.contains(size), "\(name)=\(value)")
                    }
                }
                // And the check neither traps nor reports from it.
                XCTAssertEqual(inFile(t), [], "\(name)=\(value)")
                _ = written(t)
            }
            // The line the file cannot place has no anchor; its cue is then
            // not read from the file at all.
            XCTAssertNil(vertical.subtitles[0].textBlocks[0].dcpAnchor, value)
            XCTAssertNotNil(vertical.subtitles[0].textBlocks[1].dcpAnchor, value)
            XCTAssertNil(vertical.dcpFileAnchors(for: vertical.subtitles[0]), value)
            XCTAssertNil(horizontal.subtitles[0].textBlocks[0].dcpAnchor, value)
        }
    }

    /// Nothing else this branch keeps can change a file that is saved again
    /// untouched: a document with no DCP import in it has no new key, and a
    /// block written by an earlier version reads and writes back the same.
    func testADocumentWithoutAnchorsIsSavedAsBefore() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var document = SubtitleDocument(tracks: [DCPGoldenTrack.track()])
        document.version = document.requiredVersion   // as ProjectArchive writes
        let saved = try encoder.encode(document)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("dcpAnchor"))
        let again = try encoder.encode(JSONDecoder().decode(SubtitleDocument.self, from: saved))
        XCTAssertEqual(again, saved)

        // A line as 1.7.7 wrote it, positions included.
        let old = TextBlock(plainText: "A line", verticalPosition: .percentage(14.5),
                            horizontalPosition: .centered)
        let oldBytes = try encoder.encode(old)
        let read = try JSONDecoder().decode(TextBlock.self, from: oldBytes)
        XCTAssertNil(read.dcpAnchor)
        XCTAssertEqual(try encoder.encode(read), oldBytes)
    }

    /// An imported track keeps its anchors through a save, and is still the
    /// file afterwards.
    func testAnchorsSurviveASave() throws {
        let t = try pair(text("center", -3), text("center", 3))
        let back = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back.subtitles[0].textBlocks.map(\.dcpAnchor), t.subtitles[0].textBlocks.map(\.dcpAnchor))
        XCTAssertTrue(back.isAsImportedFromDCP)
        XCTAssertEqual(back.subtitles[0].textBlocks[0].dcpAnchor?.valign, .center)
        XCTAssertEqual(back.subtitles[0].textBlocks[0].dcpAnchor?.vposition, -3)
    }

    /// The anchor is a record of the import that nothing changes, so
    /// equality — and with it undo and change detection — leaves it out, and
    /// loses nothing: two cues that are equal and carry the record are judged
    /// alike by the file check.
    func testTheAnchorDoesNotChangeEquality() throws {
        let t = try smpte([(once.0, once.1, [text("center", -3)])])
        let block = t.subtitles[0].textBlocks[0]
        XCTAssertNotNil(block.dcpAnchor)
        var bare = block
        bare.dcpAnchor = nil
        XCTAssertEqual(block, bare)

        // An edit and its opposite through the editor's own functions: equal
        // to the original, the record still on it, judged as the original.
        let onIt = try pair(text("top", 86, "Same row by top"), text("bottom", 8, "Same row by bottom"))
        var edited = onIt
        let on = InlineStyling.toggleStyle(.italic, in: 0..<4, of: onIt.subtitles[0].textBlocks)
        edited.subtitles[0].textBlocks = on
        XCTAssertNotEqual(edited.subtitles[0], onIt.subtitles[0])
        XCTAssertEqual(inFile(edited), [], "an edited cue is not judged from its file")
        edited.subtitles[0].textBlocks = InlineStyling.toggleStyle(.italic, in: 0..<4, of: on)
        XCTAssertEqual(edited.subtitles[0], onIt.subtitles[0])
        XCTAssertEqual(edited.subtitles[0].textBlocks.map(\.dcpAnchor), onIt.subtitles[0].textBlocks.map(\.dcpAnchor))
        XCTAssertEqual(inFile(edited), inFile(onIt))
        XCTAssertEqual(inFile(edited).count, 1)
    }

    /// The seal is spelled the same by every run and every version: a
    /// project saved by one is still the file when another opens it. These
    /// two were computed once and are kept as literals.
    func testASealIsSpelledTheSameEveryTime() throws {
        let anchor = DCPLineAnchor(valign: .bottom, vposition: 14, halign: .center, hposition: 0)
        var first = TextBlock(segments: [TextSegment(text: "A line, ", style: []),
                                         TextSegment(text: "partly italic", style: [.italic],
                                                     color: TextColor(r: 255, g: 255, b: 0))],
                              verticalPosition: .percentage(14), horizontalPosition: .centered)
        first.dcpAnchor = anchor
        var second = TextBlock(plainText: "Une ligne accentuée — ça")
        second.dcpAnchor = anchor
        let sub = Subtitle(id: try XCTUnwrap(UUID(uuidString: "5D2C7F8E-1A7B-4F0E-9C55-0A1B2C3D4E5F")),
                           startTime: tc(24), endTime: tc(96), textBlocks: [first, second])
        var t = Track(id: try XCTUnwrap(UUID(uuidString: "0A1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D")),
                      name: "Test", subtitles: [sub], formatOrigin: "dcp_smpte")
        XCTAssertFalse(t.isAsImportedFromDCP, "an anchor without a seal describes nothing")
        t.sealDCPAnchors()
        // Composed or decomposed, one run or the same stretch cut in two:
        // the same line, the same seal.
        var respelled = t
        respelled.subtitles[0].textBlocks[1].segments = [
            TextSegment(text: "Une ligne accentue\u{301}e"), TextSegment(text: ""), TextSegment(text: " — c\u{327}a")]
        XCTAssertTrue(respelled.isAsImportedFromDCP)
        respelled.subtitles[0].textBlocks[1].segments[2].style = [.italic]
        XCTAssertFalse(respelled.isAsImportedFromDCP)
        XCTAssertTrue(t.isAsImportedFromDCP)
        XCTAssertEqual(t.subtitles[0].textBlocks.map { $0.dcpAnchor?.seal }, ["22103e14ddd0528e", "df5e1d42588ca2af"])
        let back = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(t))
        XCTAssertTrue(back.isAsImportedFromDCP)
    }

    // MARK: - 2. Lines are placed by the exporter's own rule

    /// The check does not work out where a line will be written: it asks the
    /// function both exporters write with. For every cue of the golden track,
    /// under every option set, the placement it reads is the placement in the
    /// exported file.
    func testTheCheckReadsThePlacementTheExportersWrite() throws {
        for t in [DCPGoldenTrack.track(), DCPGoldenTrack.percentageDefaultTrack()] {
            for (name, options) in DCPGoldenTrack.optionSets() {
                for format in [FormatID.dcp_smpte, .dcp_interop] {
                    let data = format == .dcp_smpte
                        ? try DCPSMPTEExporter.export([t], options: options)
                        : try DCPInterOpExporter.export([t], options: options)
                    let document = try XMLDocument(data: data)
                    let inTheFile = try document.nodes(forXPath: "//*[local-name()='Text']")
                        .compactMap { $0 as? XMLElement }
                        .map { e -> [String] in
                            ["Valign", "Vposition", "Halign", "Hposition"].map { key in
                                e.attributes?.first { $0.name?.lowercased() == key.lowercased() }?.stringValue ?? "?"
                            }
                        }
                    let settings = DCPWrittenPlacement.Settings(track: t, options: options ?? ExportOptions())
                    let asked = t.subtitles.flatMap {
                        DCPWrittenPlacement.lines(of: $0, in: t, settings: settings,
                                                  dialect: format == .dcp_smpte ? .smpte : .interop)
                    }.map { [$0.valign, $0.vposition, $0.halign, $0.hposition] }
                    XCTAssertEqual(asked, inTheFile, "\(name), \(format)")
                }
            }
        }
    }

    /// A two-line cue and a one-line cue hung from the same default are
    /// written 15/8 and 8: they were never compared, having different
    /// numbers of lines.
    func testCuesWithDifferentLineCountsAreCompared() {
        let twoThenOne = [cue("First line\nSecond line", 0, 60), cue("A single line", 48, 96)]
        XCTAssertEqual(written(twoThenOne).map { [$0.firstLine, $0.secondLine] }, [[1, 0]])
        let oneThenTwo = [cue("A single line", 0, 60), cue("First line\nSecond line", 48, 96)]
        XCTAssertEqual(written(oneThenTwo).map { [$0.firstLine, $0.secondLine] }, [[0, 1]])
        // The same for cues at a percentage: 8 with two lines is written
        // 15 and 8; one line at 15 is on its first.
        let percentages = [placed("First line\nSecond line", 0, 60, vertical: .percentage(8)),
                           placed("A single line", 48, 96, vertical: .percentage(15))]
        XCTAssertEqual(written(percentages).map { [$0.firstLine, $0.secondLine] }, [[0, 0]])
        // Apart in time: nothing.
        XCTAssertEqual(written([cue("First line\nSecond line", 0, 48), cue("A single line", 48, 96)]), [])
    }

    private func export(_ subs: [Subtitle], as format: FormatID = .dcp_smpte,
                        options: ExportOptions? = nil, default vertical: VerticalPosition? = nil) -> Check.Report {
        var t = track(subs)
        if let vertical { t.defaultVerticalPosition = vertical }
        var options = options ?? ExportOptions()
        options.fontSize = 42
        var layout = Check.Layout.export(track: t, options: options)
        layout.font = helvetica
        return Check.checkExport(of: t, formatID: format, options: options, layout: layout)
    }

    private func fromSettings() -> ExportOptions {
        var settings = ExportOptions()
        settings.extra[DCPPositionSource.optionKey] = DCPPositionSource.settings.rawValue
        return settings
    }

    /// Lines of one cue that the exporter placed itself and wrote at one
    /// height are not collisions to move or retime: they are counted under
    /// the reason the placement gives, and said once for the track. Where
    /// the placement stacks the lines, nothing is said.
    ///
    /// Line shifts are what is left of it: a teletext row used to be
    /// written at one height too, and is stacked downward from the row
    /// since the writers place it as the preview does.
    func testLinesTheExporterWritesAtOneHeightAreCountedByCause() throws {
        for good in [cue("First line\nSecond line", 0, 48),
                     placed("One\nTwo\nThree", 0, 48, vertical: .percentage(8)),
                     placed("One\nTwo\nThree", 0, 48, vertical: .top),
                     placed("One\nTwo\nThree", 0, 48, vertical: .center),
                     placed("First line\nSecond line", 0, 48, vertical: .row(5)),
                     placed("One\nTwo\nThree", 0, 48, vertical: .row(5)),
                     placed("One\nTwo\nThree", 0, 48, vertical: .row(20))] {
            for format in [FormatID.dcp_smpte, .dcp_interop] {
                let report = export([good], as: format)
                XCTAssertEqual(report.collisions, [], "\(good.verticalPosition), \(good.textBlocks.count) lines")
                XCTAssertEqual(report.unstacked, [])
            }
        }
        // (cue, the cause under ST 428-7, under InterOp — nil where the
        // placement stacks it)
        let cases: [(Subtitle, Check.UnstackedCause?, Check.UnstackedCause?)] = [
            (placed("First line\nSecond line", 0, 48, vertical: .lineShift(2)), .lineShift, nil),
            (placed("One\nTwo\nThree", 0, 48, vertical: .lineShift(2)), .lineShift, .lineShift),
            // A row past the bottom of the picture: every line is written
            // at 100, the edge. The row is the reason, and is said.
            (placed("First line\nSecond line", 0, 48, vertical: .row(26)), .row, .row)]
        for (sub, smpte, interop) in cases {
            for (format, cause) in [(FormatID.dcp_smpte, smpte), (.dcp_interop, interop)] {
                let report = export([sub], as: format)
                XCTAssertEqual(report.collisions, [], "\(sub.verticalPosition) \(format)")
                XCTAssertEqual(report.unstacked.map(\.cause), cause.map { [$0] } ?? [], "\(sub.verticalPosition) \(format)")
                XCTAssertEqual(report.unstackedCues, cause == nil ? [] : [0])
            }
        }

        // An STL import: every cue has its own row, and is stacked from
        // it. Nothing to say, in either dialect.
        let stl = (0..<300).map { placed("One\nTwo", Int64($0) * 50, Int64($0) * 50 + 48, vertical: .row(20)) }
        for format in [FormatID.dcp_smpte, .dcp_interop] {
            XCTAssertEqual(export(stl, as: format).unstacked, [])
            XCTAssertEqual(export(stl, as: format).collisions, [])
            XCTAssertTrue(ConformanceValidator.validatePerCue([track(stl)], formatID: format)
                .allSatisfy { $0.kind != .overlapOnScreen })
        }

        // Every cue with its own line shift. A percentage for the track
        // does not reach them and is not advised; the export's own layout
        // does, and clears it.
        let rows = (0..<300).map { placed("One\nTwo", Int64($0) * 50, Int64($0) * 50 + 48, vertical: .lineShift(2)) }
        let own = export(rows)
        XCTAssertEqual(own.unstacked, [Check.Unstacked(cause: .lineShift, cues: Array(0..<300), fewestLines: 2,
                                                       allFollowTheTrack: false)])
        XCTAssertFalse(own.isCut, "300 cues, past the 200 the per-cue list stops at")
        XCTAssertEqual(export(rows, default: .percentage(8)).unstackedCues.count, 300)
        XCTAssertEqual(export(rows, options: fromSettings()).unstacked, [])
        XCTAssertEqual(export(rows, options: fromSettings()).collisions, [])
        for issues in [ConformanceValidator.validatePerCue([track(rows)], formatID: .dcp_smpte),
                       ConformanceValidator.validate([track(rows)], formatID: .dcp_smpte)] {
            let found = issues.filter { $0.kind == .overlapOnScreen }
            XCTAssertEqual(found.count, 1, "one finding for the track, not one per cue")
            let issue = try XCTUnwrap(found.first)
            XCTAssertEqual(issue.title, "Lines written at the same height")
            XCTAssertEqual(issue.cueNumbers, Array(1...300))
            XCTAssertTrue(issue.detail.contains(": 300. First: subtitle 1 (00:00:00:00). They are placed by line shift"),
                          issue.detail)
            XCTAssertTrue(issue.fix.hasPrefix("Export with the layout taken from the export settings"), issue.fix)
            XCTAssertFalse(issue.fix.contains("percent"), issue.fix)
            XCTAssertFalse(issue.detail.contains("bottom position"), issue.detail)
        }
        // InterOp stacks two lines at a line shift: nothing to say, nothing said.
        XCTAssertTrue(ConformanceValidator.validatePerCue([track(rows)], formatID: .dcp_interop)
            .allSatisfy { $0.kind != .overlapOnScreen })

        // A row past the picture as the track's position, the cues
        // following it (a track cannot keep a line shift as its position):
        // there a percentage for the track does clear it, and is advised.
        let following = [cue("One\nTwo", 0, 48), cue("One\nTwo\nThree", 50, 98)]
        let byTrack = export(following, default: .row(26))
        XCTAssertEqual(byTrack.unstacked, [Check.Unstacked(cause: .row, cues: [0, 1], fewestLines: 2,
                                                           allFollowTheTrack: true)])
        var rowTrack = track(following)
        rowTrack.defaultVerticalPosition = .row(26)
        let advice = try XCTUnwrap(Check.unstackedIssues(byTrack, in: rowTrack).first)
        XCTAssertTrue(advice.fix.hasPrefix("Give the track a vertical position in percent"), advice.fix)
        XCTAssertEqual(export(following, default: .percentage(8)).unstacked, [])
        XCTAssertEqual(export(following, default: .percentage(8)).collisions, [])
        // One cue with that row as its own among them: the track's
        // position no longer clears them all.
        let oneOwn = export(following + [placed("One\nTwo", 100, 148, vertical: .row(26))], default: .row(26))
        XCTAssertEqual(oneOwn.unstacked.map(\.allFollowTheTrack), [false])
        // A row as the track's position: the cues following it are stacked.
        XCTAssertEqual(export(following, default: .row(20)).unstacked, [])
        XCTAssertEqual(export(following, default: .row(20)).collisions, [])

        // A row past the picture, said as a row.
        var offTrack = track([placed("One\nTwo", 0, 48, vertical: .row(26))])
        offTrack.metadata["dcp_font_size"] = "42"
        let off = ConformanceValidator.validatePerCue([offTrack], formatID: .dcp_smpte)
            .filter { $0.kind == .overlapOnScreen }
        XCTAssertEqual(off.count, 1)
        XCTAssertTrue(off.first?.detail.contains("They are placed by teletext row") ?? false)

        // Lines someone put at one height are a collision as before; so are
        // lines stacked from a percentage too close to each other, and a
        // stack pushed against the top of the picture.
        let byHand = export([perLine([("First line", 8), ("Second line", 8)], 0, 48)])
        XCTAssertEqual(byHand.unstacked, [])
        XCTAssertEqual(byHand.collisions.count, 1)
        var tight = ExportOptions()
        tight.lineHeight = 3
        let stacked = export([placed("First line\nSecond line", 0, 48, vertical: .percentage(8))], options: tight)
        XCTAssertEqual(stacked.unstacked, [])
        XCTAssertEqual(stacked.collisions.count, 1)
        let atTheTop = export([placed("One\nTwo\nThree", 0, 48, vertical: .percentage(97.5))])
        XCTAssertEqual(atTheTop.unstacked, [])
        XCTAssertEqual(atTheTop.collisions.count, 1)

        // Between two cues the wording and the list are unchanged: a cue
        // shifted two lines and one at the default are both written at the
        // base position; and an unstacked cue still collides with another.
        let shifted = [placed("Shifted", 0, 60, vertical: .lineShift(2)), cue("Default", 48, 96)]
        XCTAssertEqual(export(shifted).collisions.count, 1)
        let both = export([placed("One\nTwo", 0, 60, vertical: .lineShift(2)), cue("Default", 48, 96)])
        XCTAssertEqual(both.unstackedCues, [0])
        XCTAssertEqual(both.collisions.map { [$0.firstIndex, $0.secondIndex] }, [[0, 1]])
        let mixed = ConformanceValidator.validatePerCue(
            [track([placed("One\nTwo", 0, 60, vertical: .lineShift(2)), cue("Default", 48, 96)])],
            formatID: .dcp_smpte).filter { $0.kind == .overlapOnScreen }
        XCTAssertEqual(mixed.map(\.title).sorted(), ["Lines written at the same height", "Subtitles overlap on screen"])
    }

    /// A line height of 0 is its own cause, read from the placement: with
    /// a line height the same cue is stacked. It is not "three lines or
    /// more", and the advice is the line height.
    func testALineHeightOfZeroIsSaidAsThat() throws {
        var flat = ExportOptions()
        flat.lineHeight = 0
        let two = [cue("First line\nSecond line", 0, 48),
                   placed("First line\nSecond line", 50, 98, vertical: .percentage(20)),
                   placed("First line\nSecond line", 100, 148, vertical: .top),
                   placed("One\nTwo\nThree", 150, 198, vertical: .center)]
        for format in [FormatID.dcp_smpte, .dcp_interop] {
            let report = export(two, as: format, options: flat)
            XCTAssertEqual(report.unstacked, [Check.Unstacked(cause: .zeroLineHeight, cues: [0, 1, 2, 3],
                                                              fewestLines: 2, allFollowTheTrack: false)])
            XCTAssertEqual(report.collisions, [])
            XCTAssertEqual(export(two, as: format).unstacked, [], "with a line height, stacked")
        }
        var t = track(two)
        t.metadata["dcp_font_size"] = "42"
        let found = ConformanceValidator.validatePerCue([t], formatID: .dcp_smpte, options: flat)
            .filter { $0.kind == .overlapOnScreen }
        XCTAssertEqual(found.count, 1)
        let issue = try XCTUnwrap(found.first)
        XCTAssertTrue(issue.detail.contains("The line height of this export is 0"), issue.detail)
        XCTAssertFalse(issue.detail.contains("lines or more"), issue.detail)
        XCTAssertEqual(issue.fix, "Set a line height above 0 in the export settings.")
        // "From these settings" with no line height: still that cause.
        var flatSettings = fromSettings()
        flatSettings.lineHeight = 0
        XCTAssertEqual(export(two, options: flatSettings).unstacked.map(\.cause), [.zeroLineHeight])
        // A row is stacked by the line height like the others, so with
        // none it is the line height that is the cause; a line shift is
        // not stacked whatever the line height (ST 428-7), and stays the
        // cause.
        XCTAssertEqual(export([placed("One\nTwo", 0, 48, vertical: .row(5))], options: flat).unstacked.map(\.cause),
                       [.zeroLineHeight])
        XCTAssertEqual(export([placed("One\nTwo", 0, 48, vertical: .lineShift(2))], options: flat)
            .unstacked.map(\.cause), [.lineShift])
    }

    /// The default bottom position. BEFORE `fix/dcp-export-line-stacking`:
    /// the placement stacks two lines and no other number, so a cue of
    /// three lines or more is counted under `.bottom`, with advice that
    /// holds. AFTER it, the placement stacks them and there is nothing to
    /// say. The numbers that change at that merge are marked `[merge]`;
    /// nothing else in this file does.
    func testLinesAtTheDefaultBottomFollowWhatThePlacementDoes() throws {
        let three = [cue("One\nTwo\nThree", 0, 48), cue("One\nTwo\nThree\nFour", 50, 98)]
        // The cause is read from the placement: is line 1 of a three-line
        // cue written where line 2 is?
        let t = track(three)
        let lines = DCPWrittenPlacement.lines(of: three[0], in: t, settings: .init(track: t, options: ExportOptions()),
                                              dialect: .smpte)
        let stacksThem = lines[0].vposition != lines[1].vposition
        XCTAssertTrue(stacksThem, "22.0, 15.0, 8.0 since the exporters stack any number of lines")
        for format in [FormatID.dcp_smpte, .dcp_interop] {
            let report = export(three, as: format)
            XCTAssertEqual(report.collisions, [])
            if stacksThem {
                XCTAssertEqual(report.unstacked, [])
                XCTAssertTrue(ConformanceValidator.validatePerCue([t], formatID: format)
                    .allSatisfy { $0.kind != .overlapOnScreen })
            } else {
                XCTAssertEqual(report.unstacked, [Check.Unstacked(cause: .bottom, cues: [0, 1], fewestLines: 3,
                                                                  allFollowTheTrack: true)])
                let issue = try XCTUnwrap(Check.unstackedIssues(report, in: t).first)
                XCTAssertTrue(issue.detail.contains(": 2. First: subtitle 1 (00:00:00:00). They are at the default bottom position and have 3 lines or more"),
                              issue.detail)
                XCTAssertTrue(issue.fix.hasPrefix("Give the track a vertical position in percent"), issue.fix)
                XCTAssertEqual(ConformanceValidator.validatePerCue([t], formatID: format)
                    .filter { $0.kind == .overlapOnScreen }.count, 1)
            }
            // What the advice says does clear it, either way.
            XCTAssertEqual(export(three, as: format, default: .percentage(8)).unstacked, [])
            XCTAssertEqual(export(three, as: format, default: .percentage(8)).collisions, [])
            XCTAssertEqual(export(three, as: format, options: fromSettings()).unstacked, [])
            // A cue that names the bottom position itself is not reached by
            // the track's position, and is not told it would be.
            let own = export([placed("One\nTwo\nThree", 0, 48, vertical: .bottom)], as: format)
            XCTAssertEqual(own.unstacked.map(\.allFollowTheTrack), stacksThem ? [] : [false])
        }
    }

    /// "From these settings" writes every cue at the dialog's position: two
    /// cues authored well apart then share it.
    func testFromSettingsIsJudgedFromSettings() {
        let subs = [placed("A sign at the top", 0, 60, vertical: .percentage(85)),
                    placed("Dialogue at the bottom", 24, 96, vertical: .percentage(8))]
        XCTAssertEqual(written(subs), [])
        var settings = ExportOptions()
        settings.extra[DCPPositionSource.optionKey] = DCPPositionSource.settings.rawValue
        XCTAssertEqual(written(track(subs), options: settings).count, 1)
        // The line height of the dialog is the stack's: 3 % at Size 42 puts
        // the capitals of one line in the other.
        let stack = [cue("First line\nSecond line", 0, 48)]
        var tight = ExportOptions()
        tight.lineHeight = 3
        XCTAssertEqual(written(track(stack), options: tight).count, 1)
        tight.lineHeight = 5
        XCTAssertEqual(written(track(stack), options: tight), [])
    }

    // MARK: - 3. Two judgements, kept apart

    /// The same imported track has two answers. A top-anchored line at 86
    /// sits on a bottom line at 8 in the file; the exporters write it as
    /// bottom 14, clear of it. At 92 the file is clear, and the exporters
    /// write both lines at 8.
    func testTheFileAndTheExportAreJudgedSeparately() throws {
        let onIt = try pair(text("top", 86, "Same row by top"), text("bottom", 8, "Same row by bottom"))
        XCTAssertEqual(inFile(onIt).count, 1)
        XCTAssertEqual(written(onIt), [])

        let clear = try pair(text("top", 92, "Same row by top"), text("bottom", 8, "Same row by bottom"))
        XCTAssertEqual(inFile(clear), [])
        XCTAssertEqual(written(clear).count, 1)

        XCTAssertEqual(Check.checkFile(onIt).judgement, .file)
        XCTAssertEqual(Check.checkExport(of: onIt, formatID: .dcp_smpte).judgement, .export)
    }

    /// The validator's entry points say which is which: `validate` and
    /// `validatePerCue` check an export; `onScreenOverlaps(inFile:)` the file.
    func testTheValidatorHasOneEntryPointForEach() throws {
        let onIt = try pair(text("top", 86, "Same row by top"), text("bottom", 8, "Same row by bottom"))
        func kinds(_ issues: [ConformanceIssue]) -> Int { issues.filter { $0.kind == .overlapOnScreen }.count }
        XCTAssertEqual(kinds(ConformanceValidator.onScreenOverlaps(inFile: onIt)), 1)
        XCTAssertEqual(kinds(ConformanceValidator.validatePerCue([onIt], formatID: .dcp_smpte)), 0)
        XCTAssertEqual(kinds(ConformanceValidator.validate([onIt], formatID: .dcp_smpte)), 0)

        let clear = try pair(text("top", 92, "Same row by top"), text("bottom", 8, "Same row by bottom"))
        XCTAssertEqual(kinds(ConformanceValidator.onScreenOverlaps(inFile: clear)), 0)
        XCTAssertEqual(kinds(ConformanceValidator.validatePerCue([clear], formatID: .dcp_smpte)), 1)
        XCTAssertEqual(kinds(ConformanceValidator.validatePerCue([clear], formatID: .dcp_interop)), 1)
        XCTAssertEqual(kinds(ConformanceValidator.validate([clear], formatID: .dcp_smpte)), 1)
    }

    /// `Valign="center"` with Vposition −3 and +3 is a two-line stack 6 %
    /// apart; so is any pair of centred lines a line apart, a bottom pair
    /// that straddles the middle of the picture, and a top pair — in the
    /// file, and as the exporters write them.
    func testOrdinaryStacksAreSilentUnderBothQuestions() throws {
        for (a, b) in [(-3.0, 3.0), (-3.5, 3.5), (-6.0, 0.0), (-1.0, 5.0)] {
            let t = try pair(text("center", a), text("center", b))
            XCTAssertEqual(inFile(t), [], "centre \(a)/\(b)")
            XCTAssertEqual(written(t), [], "centre \(a)/\(b)")
        }
        for t in [try pair(text("bottom", 54), text("bottom", 48)),
                  try pair(text("top", 10), text("top", 16)),
                  try pair(text("bottom", 14), text("bottom", 8))] {
            XCTAssertEqual(inFile(t), [])
            XCTAssertEqual(written(t), [])
            XCTAssertEqual(written(t, as: .dcp_interop), [])
        }
        let cinecanvas = try interop([("00:00:01:000", "00:00:04:000",
                                       ["<Text VPosition=\"0\" VAlign=\"center\">Centred line one</Text>",
                                        "<Text VPosition=\"6\" VAlign=\"center\">Centred line two</Text>"])])
        XCTAssertEqual(inFile(cinecanvas), [])
        XCTAssertEqual(written(cinecanvas, as: .dcp_interop), [])
        XCTAssertTrue(cinecanvas.isAsImportedFromDCP)
    }

    /// A top-anchored line and a bottom-anchored one are compared on the
    /// picture: 92 from the top is below a baseline at 8 %, 86 sits on it.
    func testTopAndBottomAnchorsAreComparedOnThePicture() throws {
        XCTAssertEqual(inFile(try pair(text("top", 92), text("bottom", 8))), [])
        XCTAssertEqual(inFile(try pair(text("top", 86), text("bottom", 8))).count, 1)
        XCTAssertEqual(inFile(try pair(text("top", 84), text("bottom", 8))), [])
        XCTAssertEqual(inFile(try pair(text("center", 42), text("bottom", 8))).count, 1)
    }

    /// An untouched import is the file; one change of any kind and the cue
    /// is not, as a whole — never half from its file and half from the edit.
    /// Nothing has to drop the anchors for that: they are sealed to the cue
    /// as imported, and taking the change back makes them good again.
    func testAnyChangeVoidsTheAnchorsOfTheWholeCue() throws {
        let t = try smpte([(once.0, once.1, [text("center", -3, "First line"), text("center", 3, "Second line")]),
                           ("00:00:05:00", "00:00:08:00", [text("bottom", 8, "Another cue")])])
        XCTAssertTrue(t.isAsImportedFromDCP)
        XCTAssertTrue(t.isOfDCPOrigin)
        XCTAssertEqual(Check.checkFile(t).cuesWithoutFileAnchors, 0)
        let original = t.subtitles[0]
        let exportBefore = written(t)

        func changed(_ what: String, _ change: (inout Track) -> Void,
                     file: StaticString = #filePath, line: UInt = #line) {
            var edited = t
            change(&edited)
            XCTAssertNil(edited.dcpFileAnchors(for: edited.subtitles[0]), what, file: file, line: line)
            XCTAssertNotNil(edited.dcpFileAnchors(for: edited.subtitles[1]), "the other cue is untouched",
                            file: file, line: line)
            XCTAssertFalse(edited.isAsImportedFromDCP, what, file: file, line: line)
            XCTAssertEqual(Check.checkFile(edited).cuesWithoutFileAnchors, 1, what, file: file, line: line)
        }
        // Through the editor's functions.
        changed("italic") { $0.subtitles[0].textBlocks = InlineStyling.toggleStyle(.italic, in: 0..<5, of: original.textBlocks) }
        changed("typing") { $0.subtitles[0].textBlocks = InlineStyling.applyPlainText("First line\nSecond line!", to: original.textBlocks) }
        changed("rewrapped") { $0.subtitles[0].textBlocks = InlineStyling.applyRewrittenText("First line\nSecond\nline", to: original.textBlocks, lineSpacing: 6) }
        // In place, by any code at all: the anchor is still on the line and
        // says nothing.
        changed("text in place") { $0.subtitles[0].textBlocks[1].segments[0].text = "Second line?" }
        changed("style in place") { $0.subtitles[0].textBlocks[0].segments[0].style = [.bold] }
        changed("colour in place") { $0.subtitles[0].textBlocks[0].segments[0].color = TextColor(r: 255, g: 255, b: 0) }
        changed("a line moved") { $0.subtitles[0].textBlocks[1].verticalPosition = .percentage(30) }
        changed("a line moved sideways") { $0.subtitles[0].textBlocks[1].horizontalPosition = .percentage(30) }
        changed("re-aligned") { $0.subtitles[0].alignment = .right; $0.subtitles[0].useCustomPosition = true }
        changed("a line added") { $0.subtitles[0].textBlocks.append(TextBlock(plainText: "Third line")) }
        changed("a line removed") { $0.subtitles[0].textBlocks.removeLast() }
        changed("lines swapped") { $0.subtitles[0].textBlocks.swapAt(0, 1) }

        // What a player draws nothing from does not void them.
        var tagged = t
        tagged.subtitles[0].textBlocks[0].language = "fr"
        tagged.subtitles[0].isForced = true
        XCTAssertTrue(tagged.isAsImportedFromDCP)

        // Taken back, the cue is the file again; the export never depended
        // on any of it.
        var back = t
        back.subtitles[0].textBlocks[1].segments[0].text = "Second line?"
        XCTAssertEqual(written(back), exportBefore)
        back.subtitles[0].textBlocks[1].segments[0].text = "Second line"
        XCTAssertTrue(back.isAsImportedFromDCP)
    }

    /// What does not move a line on the screen does not void its record: a
    /// track copied, shifted from reel time to composition time, conformed
    /// to another frame rate, or given new cue identifiers is still judged
    /// from its file, at the times the cues have now.
    func testOrdinaryFlowsKeepTheFileJudgement() throws {
        let t = try smpte([("00:00:01:00", "00:00:04:00", [text("bottom", 8, "First")]),
                           ("00:00:03:00", "00:00:06:00", [text("bottom", 8, "Second")]),
                           ("00:00:10:00", "00:00:12:00", [text("center", -3, "Third"), text("center", 3, "Fourth")])])
        XCTAssertEqual(inFile(t).map { [$0.firstIndex, $0.secondIndex] }, [[0, 1]])

        func stillJudged(_ what: String, _ flow: (Track) -> Track,
                         file: StaticString = #filePath, line: UInt = #line) {
            let after = flow(t)
            XCTAssertTrue(after.isAsImportedFromDCP, what, file: file, line: line)
            let report = Check.checkFile(after, layout: .file(track: after, font: helvetica))
            XCTAssertEqual(report.cuesNotJudged, [], what, file: file, line: line)
            XCTAssertEqual(report.collisions.map { [$0.firstIndex, $0.secondIndex] }, [[0, 1]], what,
                           file: file, line: line)
            XCTAssertTrue(ConformanceValidator.onScreenOverlaps(inFile: after)
                .allSatisfy { $0.kind == .overlapOnScreen }, what, file: file, line: line)
        }
        stillJudged("a copy of the track, under a new identity") {
            Track(name: $0.name + " copy", language: $0.language, subtitles: $0.subtitles,
                  formatOrigin: $0.formatOrigin, metadata: $0.metadata, frameRate: $0.frameRate)
        }
        stillJudged("every cue shifted by an hour, reel time to composition time") {
            var shifted = $0
            for i in shifted.subtitles.indices {
                shifted.subtitles[i].startTime = self.tc(shifted.subtitles[i].startTime.totalFrames + 86_400)
                shifted.subtitles[i].endTime = self.tc(shifted.subtitles[i].endTime.totalFrames + 86_400)
            }
            return shifted
        }
        stillJudged("conformed from 24 to 25") {
            var conformed = $0
            for i in conformed.subtitles.indices {
                conformed.subtitles[i].startTime = Timecode(totalFrames: conformed.subtitles[i].startTime.totalFrames,
                                                            frameRate: .fps25)
                conformed.subtitles[i].endTime = Timecode(totalFrames: conformed.subtitles[i].endTime.totalFrames,
                                                          frameRate: .fps25)
            }
            return conformed
        }
        stillJudged("every cue given a new identifier") {
            var renamed = $0
            for i in renamed.subtitles.indices { renamed.subtitles[i].id = UUID() }
            return renamed
        }
        stillJudged("saved and opened again") {
            (try? JSONDecoder().decode(Track.self, from: JSONEncoder().encode($0))) ?? $0
        }

        // The times are the ones the cues have now: retimed apart, the two
        // no longer meet; retimed together, the third meets nothing new.
        var apart = t
        apart.subtitles[1].startTime = tc(4 * 24)
        apart.subtitles[1].endTime = tc(6 * 24)
        XCTAssertTrue(apart.isAsImportedFromDCP)
        XCTAssertEqual(inFile(apart), [])
    }

    /// A track that did not come from a DCP is never "as imported", whatever
    /// its cues carry; in another DCP import a copied cue is placed where
    /// its own file put it.
    func testARecordMeansNothingOutsideADCPTrack() throws {
        let source = try smpte([(once.0, once.1, [text("bottom", 8, "First"), text("bottom", 8, "Second")])])
        XCTAssertEqual(inFile(source).count, 1)

        for origin in [nil, "srt"] as [String?] {
            let pasted = Track(id: source.id, name: "Other", subtitles: source.subtitles, formatOrigin: origin)
            XCTAssertNotNil(pasted.subtitles[0].textBlocks[0].dcpAnchor)
            XCTAssertFalse(pasted.isOfDCPOrigin)
            XCTAssertFalse(pasted.isAsImportedFromDCP)
            XCTAssertNil(pasted.dcpFileAnchors(for: pasted.subtitles[0]))
            XCTAssertEqual(inFile(pasted), [])
            XCTAssertTrue(ConformanceValidator.onScreenOverlaps(inFile: pasted).isEmpty,
                          "no file to be compared with: nothing, and no note either")
        }
        var other = try smpte([("00:00:10:00", "00:00:12:00", [text("bottom", 8, "Its own cue")])])
        other.subtitles.append(source.subtitles[0])
        XCTAssertNotNil(other.dcpFileAnchors(for: other.subtitles[1]))
        XCTAssertEqual(inFile(other).map { [$0.firstIndex, $0.secondIndex] }, [[1, 1]])
    }

    /// A result that left cues out says so. "No overlap" and "nothing could
    /// be judged" used to read the same: an empty list.
    func testTheFileFindingsSayWhatCouldNotBeCompared() throws {
        let t = try smpte([("00:00:01:00", "00:00:04:00", [text("bottom", 8, "First")]),
                           ("00:00:02:00", "00:00:05:00", [text("bottom", 8, "Second")]),
                           ("00:00:03:00", "00:00:06:00", [text("bottom", 8, "Third")])])
        // Untouched: findings, no note.
        let whole = ConformanceValidator.onScreenOverlaps(inFile: t)
        XCTAssertEqual(whole.map(\.kind), [.overlapOnScreen, .overlapOnScreen])

        // One cue edited: the file's own cues are still judged, and one
        // closing finding names the cue that was not.
        var one = t
        one.subtitles[1].textBlocks[0].segments[0].text = "Second, edited"
        let mixed = ConformanceValidator.onScreenOverlaps(inFile: one)
        XCTAssertEqual(mixed.map(\.kind), [.overlapOnScreen, .notComparedWithFile])
        let note = try XCTUnwrap(mixed.last)
        XCTAssertEqual(note.cueNumbers, [2])
        XCTAssertTrue(note.detail.hasPrefix("1 of 3 subtitles could not be compared with the file's own positions"),
                      note.detail)
        XCTAssertEqual(note.title, "Not compared with the file")
        XCTAssertTrue(note.kind.isInformation)
        XCTAssertFalse(ConformanceKind.overlapOnScreen.isInformation)
        XCTAssertFalse(note.kind.isAutoFixable)
        XCTAssertEqual(Check.checkFile(one).cuesNotJudged, [1])
        XCTAssertEqual(Check.checkFile(one).cuesWithoutFileAnchors, 1)

        // Every cue edited: that finding is the whole list.
        var all = t
        for i in all.subtitles.indices { all.subtitles[i].textBlocks[0].segments[0].style = [.italic] }
        let none = ConformanceValidator.onScreenOverlaps(inFile: all)
        XCTAssertEqual(none.map(\.kind), [.notComparedWithFile])
        XCTAssertEqual(none.first?.cueNumbers, [1, 2, 3])
        XCTAssertTrue(none.first?.detail.hasPrefix("3 of 3 subtitles") ?? false)

        // The export judgement never carries it.
        XCTAssertTrue(ConformanceValidator.validatePerCue([all], formatID: .dcp_smpte)
            .allSatisfy { $0.kind != .notComparedWithFile })
        XCTAssertTrue(ConformanceValidator.validate([all], formatID: .dcp_smpte)
            .allSatisfy { $0.kind != .notComparedWithFile })
    }

    /// A ruby line edited in place: the base text remembered from the file
    /// is not measured for the new words — the cue is no longer judged from
    /// the file at all.
    func testAStaleBaseTextIsNeverMeasured() throws {
        let ruby = "<Text Valign=\"bottom\" Vposition=\"8\" Halign=\"left\" Hposition=\"10\">"
            + "<Ruby><Rb>Base text</Rb><Rt>annotation over it</Rt></Ruby></Text>"
        var t = try smpte([(once.0, once.1, [ruby, text("bottom", 8, "Right", halign: "right", h: 10)])])
        XCTAssertEqual(t.subtitles[0].textBlocks[0].dcpAnchor?.baseText, "Base text")
        XCTAssertEqual(inFile(t), [])
        // Typed over with a line that reaches the other speaker.
        t.subtitles[0].textBlocks[0].segments = [TextSegment(text: String(repeating: "A much longer line ", count: 4))]
        XCTAssertEqual(t.subtitles[0].textBlocks[0].dcpAnchor?.baseText, "Base text", "the record is not rewritten")
        let report = Check.checkFile(t, layout: .file(track: t, font: helvetica))
        XCTAssertEqual(report.collisions, [])
        XCTAssertEqual(report.cuesWithoutFileAnchors, 1)
    }

    /// The file judgement is about the file: a cue that is not what a file
    /// said is left out — silence, never a guess at where an export would
    /// put it. A track that was never a DCP gives nothing at all.
    func testTheFileJudgementSaysNothingWithoutAnchors() throws {
        // Three cues on one spot at one time, typed or from an SRT: the
        // export judgement reports them, the file judgement has no file.
        let subs = [cue("First line", 0, 96), cue("Second line", 24, 96), cue("One\nTwo\nThree", 48, 96)]
        for origin in [nil, "srt", "stl"] as [String?] {
            let typed = Track(name: "Typed", subtitles: subs, formatOrigin: origin)
            XCTAssertFalse(written(typed).isEmpty)
            let report = Check.checkFile(typed, layout: .file(track: typed, font: helvetica))
            XCTAssertEqual(report.collisions, [])
            XCTAssertEqual(report.unstackedCues, [])
            XCTAssertEqual(report.cuesWithoutFileAnchors, 3)
            XCTAssertEqual(ConformanceValidator.onScreenOverlaps(inFile: typed), [])
        }

        // Top 92 / bottom 8: clear in the file, written 8 / 8 by an export.
        // Italic toggled on: the cue is not the file's any more and nothing
        // is said — it is not re-judged as an export with default options.
        var t = try pair(text("top", 92, "Same row by top"), text("bottom", 8, "Same row by bottom"))
        XCTAssertEqual(inFile(t), [])
        XCTAssertEqual(written(t).count, 1)
        t.subtitles[0].textBlocks = InlineStyling.toggleStyle(.italic, in: 0..<4, of: t.subtitles[0].textBlocks)
        let report = Check.checkFile(t, layout: .file(track: t, font: helvetica))
        XCTAssertEqual(report.collisions, [])
        XCTAssertEqual(report.cuesWithoutFileAnchors, 1)
        XCTAssertEqual(ConformanceValidator.onScreenOverlaps(inFile: t).map(\.kind), [.notComparedWithFile])

        // An edited cue is not compared with the file's cues either, and
        // does not hide what the file's own cues do to each other.
        var mixed = try smpte([("00:00:01:00", "00:00:04:00", [text("bottom", 8, "First")]),
                               ("00:00:02:00", "00:00:05:00", [text("bottom", 8, "Second")]),
                               ("00:00:03:00", "00:00:06:00", [text("bottom", 8, "Third")])])
        XCTAssertEqual(inFile(mixed).count, 3)
        mixed.subtitles[1].textBlocks[0].segments[0].text = "Second, edited"
        XCTAssertEqual(inFile(mixed).map { [$0.firstIndex, $0.secondIndex] }, [[0, 2]])
    }

    // MARK: - 4. The rule, in numbers

    /// Down: baselines closer than the cap height collide (less the 0.02 em
    /// the check does not tell apart). Helvetica's capitals are 0.72 em.
    func testTheVerticalThresholdIsTheCapHeight() {
        let t = track([])
        let question = Check.Question(judgement: .export,
                                      written: .init(dialect: .smpte,
                                                     settings: .init(track: t, options: ExportOptions())),
                                      layout: Check.Layout(fontPoints: 42, font: helvetica))
        let face = Measurer(question: question).face(points: 42)
        XCTAssertEqual(face.capHeight / face.em, 0.72, accuracy: 0.01)
        XCTAssertEqual(face.em, 1080 * 42 / 792, accuracy: 0.01)
        func apart(_ ems: CGFloat) -> [Subtitle] {
            let pct = Double(ems * face.em / 1080 * 100)
            return [placed("First line", 0, 48, vertical: .percentage(20)),
                    placed("Second line", 0, 48, vertical: .percentage(20 + pct))]
        }
        let cap = face.capHeight / face.em
        XCTAssertEqual(written(apart(cap - 0.05)).count, 1, "capitals 0.05 em into the line above")
        XCTAssertEqual(written(apart(cap + 0.02)), [], "capitals clear of the line above")
        // The band the reviewer asked about, 0.61–0.8 em: flagged below the
        // cap height, where the lower line's capitals are in the upper
        // line's letters whatever they are…
        XCTAssertEqual(written(apart(0.61)).count, 1)
        XCTAssertEqual(written(apart(0.68)).count, 1)
        // …and silent from the cap height up, where only a descender can
        // reach a capital.
        XCTAssertEqual(written(apart(0.75)), [])
        XCTAssertEqual(written(apart(0.80)), [])
        XCTAssertEqual(written(apart(1.00)), [])
        // Without the font the capitals are taken at 0.66 em: the low end
        // of text faces, so nothing is reported that a face could clear.
        XCTAssertEqual(written(apart(0.61), font: .unknown).count, 1)
        XCTAssertEqual(written(apart(0.68), font: .unknown), [])
    }

    /// Normal stacks at every size stay silent; a stack half a line apart
    /// does not.
    func testNormalStacksAtAnySizeAreSilent() throws {
        for (size, step) in [("72", 7.0), ("60", 6.0), ("52", 5.0), ("48", 4.5), ("42", 4.0), ("36", 4.0), ("30", 3.0)] {
            let t = try pair(text("bottom", 8 + step), text("bottom", 8), size: size)
            XCTAssertEqual(inFile(t), [], "Size \(size), step \(step) %")
            XCTAssertEqual(written(t), [], "Size \(size), step \(step) %")
            XCTAssertEqual(inFile(t, font: .unknown), [], "Size \(size), step \(step) %")
        }
        let crushed = try pair(text("bottom", 10.5), text("bottom", 8))
        XCTAssertEqual(inFile(crushed).count, 1, "half a line apart")
        XCTAssertEqual(inFile(crushed, font: .unknown).count, 1, "half a line apart, estimated")
    }

    /// Across: text overlapping by more than 0.15 em meets; by less, it only
    /// touches.
    func testTheHorizontalThresholdIsFifteenHundredthsOfAnEm() throws {
        let first = placed("First line", 0, 48, vertical: .percentage(8),
                           horizontal: .percentage(10), alignment: .left)
        let t = track([first])
        let question = Check.Question(judgement: .export,
                                      written: .init(dialect: .smpte,
                                                     settings: .init(track: t, options: ExportOptions())),
                                      layout: Check.Layout(fontPoints: 42, font: helvetica))
        let m = Measurer(question: question)
        let row = try XCTUnwrap(m.rows(for: first, in: t).first)
        func second(overlap: CGFloat) -> Subtitle {
            // The exporters write Hposition to a tenth of a percent.
            let left = Double((row.maxX - overlap) / m.width * 100)
            return placed("Second line", 0, 48, vertical: .percentage(8),
                          horizontal: .percentage(left), alignment: .left)
        }
        let tolerance = Measurer.touchingWidth * row.em
        XCTAssertEqual(Measurer.touchingWidth, 0.15)
        XCTAssertEqual(written([first, second(overlap: tolerance + 0.05 * row.em)]).count, 1, "just over")
        XCTAssertEqual(written([first, second(overlap: tolerance - 0.05 * row.em)]), [], "just under")
    }

    /// Without the package's font the estimate stays on the safe side, and
    /// still catches what was reported: two cues on screen together at close
    /// positions, and two full-length lines on one row.
    func testTheEstimateCatchesTheReportedCases() throws {
        // Two spots overlapping in time, both centred, at the same height
        // and 2 % apart (0.38 em at Size 42).
        for (a, b) in [(8.0, 8.0), (8.0, 10.0), (10.0, 8.0), (8.0, 11.0)] {
            let t = try smpte([("00:00:01:00", "00:00:04:00", [text("bottom", a, "First line")]),
                               ("00:00:03:12", "00:00:06:00", [text("bottom", b, "Second line")])])
            XCTAssertEqual(inFile(t, font: .unknown).count, 1, "\(a)/\(b), in the file")
            XCTAssertEqual(written(t, font: .unknown).count, 1, "\(a)/\(b), as written")
            XCTAssertEqual(inFile(t, font: .unknown).first?.isEstimate, true)
        }
        // A line apart: not a collision, with or without the font.
        let apart = try smpte([("00:00:01:00", "00:00:04:00", [text("bottom", 8, "First line")]),
                               ("00:00:03:12", "00:00:06:00", [text("bottom", 14, "Second line")])])
        XCTAssertEqual(inFile(apart, font: .unknown), [])

        // Two full-length lines (42 characters) on one row, one from each
        // side, 10 % in: together they are wider than a Flat picture leaves
        // them, in any text face.
        for full in ["I told you never to come back to this town",
                     "Where were you last night, when it rained?",
                     "We have enough rope now for the whole trip"] {
            XCTAssertEqual(full.count, 42)
            // As two cues on screen together (each keeps its own Halign
            // when written)…
            let sideBySide = try smpte([(once.0, once.1, [text("bottom", 8, full, halign: "left", h: 10)]),
                                        (once.0, once.1, [text("bottom", 8, full, halign: "right", h: 10)])])
            XCTAssertEqual(inFile(sideBySide, font: .unknown).count, 1, full)
            XCTAssertEqual(written(sideBySide, font: .unknown).count, 1, full)
            XCTAssertEqual(inFile(sideBySide).count, 1, full)
            // …and as two lines of one cue, in the file.
            let oneCue = try smpte([(once.0, once.1, [text("bottom", 8, full, halign: "left", h: 10),
                                                       text("bottom", 8, full, halign: "right", h: 10)])])
            XCTAssertEqual(inFile(oneCue, font: .unknown).count, 1, full)
            // And both centred on one row, on any picture.
            let centred = try smpte([(once.0, once.1, [text("bottom", 8, full), text("bottom", 8, full)])])
            XCTAssertEqual(inFile(centred, font: .unknown, picture: scope).count, 1, full)
        }
        // The safe side: 42 characters of narrow letters, which would touch
        // by a fifth of an em in Arial Narrow, are not reported unmeasured.
        let slim = "This line of dialogue runs to the full 42."
        let slimPair = try smpte([(once.0, once.1, [text("bottom", 8, slim, halign: "left", h: 10),
                                                     text("bottom", 8, slim, halign: "right", h: 10)])])
        XCTAssertEqual(inFile(slimPair, font: .unknown), [])
        XCTAssertEqual(inFile(slimPair).count, 1, "measured in Helvetica they meet")

        // Two short speakers side by side are left alone.
        let speakers = try smpte([(once.0, once.1, [text("bottom", 8, "- Is that you?", halign: "left", h: 10),
                                                     text("bottom", 8, "- It is.", halign: "right", h: 10)])])
        XCTAssertEqual(inFile(speakers, font: .unknown), [])
        XCTAssertEqual(inFile(speakers), [])
    }

    /// The estimate's widths are a lower bound: 0.86 of the system font's is
    /// under Arial Narrow, the narrowest face packages commonly embed.
    func testEstimatedWidthsAreUnderANarrowFace() throws {
        let narrow = CTFontCreateWithName("ArialNarrow" as CFString, 57, nil)
        try XCTSkipUnless((CTFontCopyPostScriptName(narrow) as String) == "ArialNarrow",
                          "Arial Narrow is not installed")
        let system = DCPLineLayout.rendererFont(size: 57, isBold: false)
        func width(_ font: CTFont, _ s: String) -> CGFloat {
            let a = DCPLineLayout.attributed([TextSegment(text: s, style: [])], font: font,
                                             color: CGColor(gray: 1, alpha: 1), alignment: .left,
                                             applyRunColors: false)
            return CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(a), nil, nil, nil))
        }
        for line in ["I told you not to come back here.", "Where were you last night, then?",
                     "- Yes, I know.  - No, you don't.", "THE WHOLE TOWN CAME DOWN TO THE HARBOUR",
                     "It was the 14th of March, 1987, I think.", "illicit little fillip till it lifts a lid."] {
            XCTAssertLessThan(Measurer.narrowFactor * width(system, line), width(narrow, line), line)
        }
        XCTAssertEqual(Measurer.narrowFactor, 0.86)
        XCTAssertEqual(Measurer.estimatedCapHeight, 0.66)
    }

    // MARK: - 5. Smaller things

    /// The remembered run knows a font by its content: two font files of the
    /// same length are two fonts.
    func testTheRememberedRunKnowsAFontByItsContent() throws {
        let t = track([cue("First line", 0, 48)])
        func key(_ data: Data) -> Check.Key {
            Check.Key(Check.Question(judgement: .export,
                                     written: .init(dialect: .smpte,
                                                    settings: .init(track: t, options: ExportOptions())),
                                     layout: Check.Layout(font: .data(data))), t)
        }
        // Equal length, equal first kilobyte, one byte apart at the end.
        var a = Data(repeating: 7, count: 4096)
        var b = a
        b[4095] = 8
        XCTAssertNotEqual(key(a), key(b))
        XCTAssertEqual(key(a), key(Data(repeating: 7, count: 4096)))
        a.append(0)
        XCTAssertNotEqual(key(a), key(b))

        // With real fonts: a wide face then a narrow one padded to its
        // length must not be answered from the wide face's run.
        let folder = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental")
        guard let wide = try? Data(contentsOf: folder.appendingPathComponent("Arial.ttf")),
              var narrow = try? Data(contentsOf: folder.appendingPathComponent("Arial Narrow.ttf")),
              narrow.count <= wide.count
        else { throw XCTSkip("Arial and Arial Narrow are not both installed") }
        narrow.append(Data(repeating: 0, count: wide.count - narrow.count))
        // Two speakers that meet in Arial and not in Arial Narrow.
        let line = "Speaker says something here, yes"
        let pair = track([placed(line, 0, 48, vertical: .percentage(8), horizontal: .percentage(10), alignment: .left),
                          placed(line, 0, 48, vertical: .percentage(8), horizontal: .percentage(90), alignment: .right)])
        XCTAssertEqual(written(pair, font: .data(wide)).count, 1)
        XCTAssertEqual(written(pair, font: .data(narrow)), [])
        XCTAssertEqual(written(pair, font: .data(wide)).count, 1)
    }

    /// The remembered run knows a line by its runs: the same words with the
    /// bold run somewhere else are another line, measured again.
    func testTheRememberedRunKnowsWhereAStyleIs() throws {
        func line(boldFirst: Bool) -> TextBlock {
            TextBlock(segments: [TextSegment(text: "WWWWWWWWWWWW", style: boldFirst ? [.bold] : []),
                                 TextSegment(text: "iiiiiiiiiiii", style: boldFirst ? [] : [.bold])],
                      verticalPosition: .percentage(8), horizontalPosition: .centered)
        }
        let id = UUID(), trackID = UUID()
        func one(boldFirst: Bool) -> Track {
            let sub = Subtitle(id: id, startTime: tc(0), endTime: tc(48),
                               textBlocks: [line(boldFirst: boldFirst), line(boldFirst: boldFirst)],
                               verticalPosition: .percentage(8), horizontalPosition: .centered,
                               alignment: .center, useCustomPosition: true)
            return Track(id: trackID, name: "Test", subtitles: [sub])
        }
        let a = one(boldFirst: true), b = one(boldFirst: false)
        XCTAssertEqual(a.subtitles[0].textBlocks[0].plainText, b.subtitles[0].textBlocks[0].plainText)
        XCTAssertNotEqual(Check.Key.fingerprint(a), Check.Key.fingerprint(b))
        XCTAssertEqual(Check.Key.fingerprint(a), Check.Key.fingerprint(one(boldFirst: true)))
        // And on the picture: the two are not the same width, and the second
        // answer is not the first one remembered.
        let first = try XCTUnwrap(written(a).first), second = try XCTUnwrap(written(b).first)
        XCTAssertNotEqual(first.firstBox.width, second.firstBox.width)
        XCTAssertEqual(try XCTUnwrap(written(a).first).firstBox.width, first.firstBox.width)
    }

    /// `AspectAdjust` stretches a line across: two speakers that clear each
    /// other at 1 meet at 1.3, and two that meet at 1 clear at 0.7 — in what
    /// an export writes (`dcp_font_aspect`) and in a file (its own `<Font>`).
    func testAspectAdjustStretchesTheWidth() throws {
        let line = "Speaker says something here"   // clear at 1 on Flat
        func speakers(_ text: String, aspect: String?) -> Track {
            var t = track([placed(text, 0, 48, vertical: .percentage(8), horizontal: .percentage(10), alignment: .left),
                           placed(text, 0, 48, vertical: .percentage(8), horizontal: .percentage(90), alignment: .right)])
            if let aspect { t.metadata["dcp_font_aspect"] = aspect }
            return t
        }
        XCTAssertEqual(written(speakers(line, aspect: nil)), [])
        XCTAssertEqual(written(speakers(line, aspect: "1.00")), [])
        XCTAssertEqual(written(speakers(line, aspect: "1.30")).count, 1)
        XCTAssertEqual(Check.Layout.export(track: speakers(line, aspect: nil), options: nil).aspectAdjust, 1)
        XCTAssertEqual(Check.Layout.export(track: speakers(line, aspect: "1.30"), options: nil).aspectAdjust, 1.3)
        let longer = "Speaker says something here, yes it does"
        XCTAssertEqual(written(speakers(longer, aspect: nil)).count, 1)
        XCTAssertEqual(written(speakers(longer, aspect: "0.70")), [])
        // The box reported is the stretched one: wider by the factor, no
        // taller.
        let plain = try XCTUnwrap(written(speakers(longer, aspect: nil)).first)
        let wide = try XCTUnwrap(written(speakers(longer, aspect: "1.30")).first)
        XCTAssertEqual(wide.firstBox.width / plain.firstBox.width, 1.3, accuracy: 0.001)
        XCTAssertEqual(wide.firstBox.height, plain.firstBox.height)
        // Not a number, or not a stretch a player applies: as 1.
        for odd in ["wide", "nan", "0", "-2", "40"] {
            XCTAssertEqual(written(speakers(line, aspect: odd)), [], odd)
        }

        // In a file: the <Font> around the lines says it, and the line
        // remembers it.
        func file(_ aspect: String?, _ body: String) throws -> Track {
            let texts = [text("bottom", 8, body, halign: "left", h: 10), text("bottom", 8, body, halign: "right", h: 10)]
            let inner = aspect.map { ["<Font AspectAdjust=\"\($0)\">"] + texts + ["</Font>"] } ?? texts
            return try smpte([(once.0, once.1, inner)])
        }
        XCTAssertEqual(inFile(try file(nil, line)), [])
        let stretched = try file("1.3", line)
        XCTAssertEqual(stretched.subtitles[0].textBlocks.map { $0.dcpAnchor?.aspect }, [1.3, 1.3])
        XCTAssertEqual(inFile(stretched).count, 1)
        XCTAssertEqual(inFile(try file("0.7", longer)), [])
        XCTAssertEqual(inFile(try file(nil, longer)).count, 1)
        XCTAssertEqual(try file("1.0", line).subtitles[0].textBlocks.map { $0.dcpAnchor?.aspect }, [nil, nil])
        XCTAssertEqual(try file("inf", line).subtitles[0].textBlocks.map { $0.dcpAnchor?.aspect }, [nil, nil])
        // What an export of that import writes is untouched: the importer
        // still keeps no aspect in the track.
        XCTAssertNil(stretched.metadata["dcp_font_aspect"])
    }

    /// More cues on screen at once than each is compared with: the older
    /// ones drop out of the comparison, and the findings say where.
    func testACrowdedPassageIsSaidNotDropped() throws {
        // One long cue at the bottom, then 70 cues elsewhere that stay on
        // screen, then a cue on top of the long one.
        var subs = [placed("A long cue at the bottom", 0, 2_000, vertical: .percentage(8))]
        for i in 0..<70 {
            subs.append(placed("x", Int64(10 + i), 2_000, vertical: .percentage(30 + Double(i) * 0.9),
                               horizontal: .percentage(Double(2 + i)), alignment: .left))
        }
        subs.append(placed("A late cue on top of it", 500, 600, vertical: .percentage(8)))
        let t = track(subs)
        let report = Check.checkExport(of: t, formatID: .dcp_smpte)
        XCTAssertEqual(report.crowdedAt, tc(10 + 64))
        let note = try XCTUnwrap(Check.crowdedNote(report))
        XCTAssertTrue(note.contains(tc(10 + 64).smpteString), note)

        let perCue = ConformanceValidator.validatePerCue([t], formatID: .dcp_smpte)
            .filter { $0.kind == .overlapOnScreen }
        XCTAssertTrue(perCue.contains { $0.cueNumbers.isEmpty && $0.detail == note })
        let summary = ConformanceValidator.validate([t], formatID: .dcp_smpte)
            .filter { $0.kind == .overlapOnScreen }
        XCTAssertEqual(summary.count, 1)
        XCTAssertTrue(summary[0].detail.contains(note), summary[0].detail)

        // An ordinary track says nothing of the kind.
        let ordinary = Check.checkExport(of: track([cue("First line", 0, 60), cue("Second line", 48, 96)]),
                                         formatID: .dcp_smpte)
        XCTAssertNil(ordinary.crowdedAt)
        XCTAssertNil(Check.crowdedNote(ordinary))
    }

    /// A file may nest `<Font Size>` around one cue: its lines are measured
    /// at that size, not the document's.
    func testALineIsMeasuredAtTheSizeNestedAroundIt() throws {
        // Size 72 around a cue in a Size 42 file, lines 5 % apart: 0.55 em
        // at 72 (a collision), 0.94 em at 42 (not one).
        let big = try smpte(size: "42", [(once.0, once.1,
                                          ["<Font Size=\"72\">" + text("bottom", 13, "TITLE") + text("bottom", 8, "CARD") + "</Font>"])])
        XCTAssertEqual(big.subtitles[0].textBlocks.map { $0.dcpAnchor?.fontSize }, [72, 72])
        XCTAssertEqual(inFile(big).count, 1)
        // Size 30 around a cue in a Size 72 file, lines 3.5 % apart: 0.92 em
        // at 30 (not a collision), 0.39 em at 72.
        let small = try smpte(size: "72", [(once.0, once.1,
                                            ["<Font Size=\"30\">" + text("bottom", 11.5, "a small note") + text("bottom", 8, "under the title") + "</Font>"])])
        XCTAssertEqual(inFile(small), [])
        // An ordinary file records no size per line.
        let plain = try pair(text("bottom", 14), text("bottom", 8))
        XCTAssertEqual(plain.subtitles[0].textBlocks.map { $0.dcpAnchor?.fontSize }, [nil, nil])
        // InterOp too.
        let cinecanvas = try interop(size: "42", [("00:00:01:000", "00:00:04:000",
                                                   ["<Font Size=\"72\"><Text VAlign=\"bottom\" VPosition=\"13\">TITLE</Text><Text VAlign=\"bottom\" VPosition=\"8\">CARD</Text></Font>"])])
        XCTAssertEqual(inFile(cinecanvas).count, 1)
        // The exporters write one size for the whole track: 42 here, at
        // which 5 % is a normal stack. That is what the export is judged at.
        XCTAssertEqual(written(big), [])
    }

    /// Ruby annotations are drawn above the base text. The importers flatten
    /// them into the line; the file's own width leaves them out.
    func testRubyAnnotationsAreNotMeasuredInTheLine() throws {
        let ruby = "<Text Valign=\"bottom\" Vposition=\"8\" Halign=\"left\" Hposition=\"10\">"
            + "<Ruby><Rb>Base text</Rb><Rt>a long annotation that is not part of the width of the line at all</Rt></Ruby></Text>"
        let t = try smpte([(once.0, once.1, [ruby, text("bottom", 8, "The other speaker", halign: "right", h: 10)])])
        let block = t.subtitles[0].textBlocks[0]
        XCTAssertEqual(block.dcpAnchor?.baseText, "Base text")
        XCTAssertTrue(block.plainText.contains("annotation"), "the cue's text keeps it")
        XCTAssertEqual(inFile(t), [])
        XCTAssertEqual(inFile(t, font: .unknown), [])
        // A line without ruby records nothing.
        XCTAssertNil(t.subtitles[0].textBlocks[1].dcpAnchor?.baseText)
        // On top of another line it is still found.
        let onTop = try smpte([(once.0, once.1, [ruby, text("bottom", 8, "Under it", halign: "left", h: 10)])])
        XCTAssertEqual(inFile(onTop).count, 1)
    }

    // MARK: - Two cues

    /// The textbook case: two cues on screen together, same place.
    func testTwoCuesOverlappingInTimeAtTheSamePositionAreReported() throws {
        let subs = [cue("First line", 0, 60), cue("Second line", 48, 96)]
        let all = written(subs)
        let hit = try XCTUnwrap(all.first)
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual([hit.firstIndex, hit.secondIndex], [0, 1])
        XCTAssertEqual(hit.firstID, subs[0].id)
        XCTAssertEqual(hit.secondID, subs[1].id)
        XCTAssertEqual(hit.start, tc(48))
        XCTAssertEqual(hit.end, tc(60))
        XCTAssertFalse(hit.isEstimate)
        // Normalised to the picture, top-down: a bottom subtitle.
        XCTAssertGreaterThan(hit.firstBox.minY, 0.7)
        XCTAssertLessThanOrEqual(hit.firstBox.maxY, 1)
        XCTAssertGreaterThan(hit.overlapFraction, 0.5)
    }

    func testBackToBackAtTheSamePositionIsNotReported() {
        let subs = [cue("First line", 0, 48), cue("Second line", 48, 96)]
        XCTAssertEqual(written(subs), [])
        XCTAssertEqual(written(subs, font: .unknown), [])
    }

    func testTopAndBottomTogetherAreNotReported() {
        let subs = [placed("First line", 0, 96, vertical: .top),
                    placed("Second line", 24, 72, vertical: .bottom),
                    perLine([("A line at the top", 90)], 130, 160),
                    perLine([("A line at the bottom", 8)], 130, 160)]
        XCTAssertEqual(written(subs), [])
        XCTAssertEqual(written(subs, font: .unknown), [])
    }

    /// Two lines of one cue at the same position.
    func testTwoLinesOfOneCueAtTheSamePositionAreReported() throws {
        let all = written([perLine([("First line", 8), ("Second line", 8)], 0, 48)])
        let hit = try XCTUnwrap(all.first)
        XCTAssertEqual(all.count, 1)
        XCTAssertTrue(hit.isWithinOneCue)
        XCTAssertEqual([hit.firstLine, hit.secondLine], [0, 1])
    }

    /// Left- and right-aligned on one row: apart, fine; meeting, not.
    func testLeftAndRightOnTheSameLine() {
        let apart = [placed("First", 0, 48, vertical: .percentage(8), horizontal: .leftAligned, alignment: .left),
                     placed("Second", 0, 48, vertical: .percentage(8), horizontal: .rightAligned, alignment: .right)]
        XCTAssertEqual(written(apart), [])
        let long = "A first line long enough to cross the middle of the picture"
        let meeting = [placed(long, 0, 48, vertical: .percentage(8), horizontal: .leftAligned, alignment: .left),
                       placed("A second line from the right edge", 0, 48, vertical: .percentage(8),
                              horizontal: .rightAligned, alignment: .right)]
        XCTAssertEqual(written(meeting).count, 1)
    }

    /// Each line of one cue keeps its own Halign in the file: a left and a
    /// right speaker on one row are where the file puts them.
    func testTwoSpeakersOfOneCueKeepTheirOwnHalignInTheFile() throws {
        let t = try pair(text("bottom", 8, "Speaker one says this", halign: "left", h: 10),
                         text("bottom", 8, "Speaker two says that", halign: "right", h: 10))
        XCTAssertEqual(inFile(t), [])
    }

    /// Right-to-left text is measured and placed like any other.
    func testRightToLeftText() {
        let hebrew = "שורה ראשונה"
        let arabic = "السطر الثاني"
        XCTAssertEqual(written([cue(hebrew, 0, 60), cue(arabic, 24, 72)]).count, 1)
        XCTAssertEqual(written([placed(hebrew, 0, 60, vertical: .top), placed(arabic, 24, 72, vertical: .bottom)]), [])
    }

    // MARK: - Picture and wrapping

    /// Two 34-character speakers, left 10 % and right 10 %: they meet on a
    /// Flat picture and not on a Scope one.
    func testScopeAndFlatDiffer() throws {
        let line = String("Speaker says something here and more".prefix(34))
        let t = try smpte([(once.0, once.1, [text("bottom", 8, line, halign: "left", h: 10)]),
                           (once.0, once.1, [text("bottom", 8, line, halign: "right", h: 10)])])
        XCTAssertEqual(inFile(t).count, 1)
        XCTAssertEqual(inFile(t, picture: scope), [])
        XCTAssertEqual(written(t).count, 1)
        XCTAssertEqual(written(t, picture: scope), [])
        // Through the validator's own parameter.
        XCTAssertTrue(ConformanceValidator.validatePerCue([t], formatID: .dcp_smpte, pictureSize: scope)
            .allSatisfy { $0.kind != .overlapOnScreen })
        XCTAssertEqual(ConformanceValidator.onScreenOverlaps(inFile: t, pictureSize: scope), [])
    }

    /// A projector does not wrap: a long bottom line does not grow up into
    /// the line above it.
    func testALongLineIsNotWrapped() throws {
        let long = String(repeating: "A long line that a preview would wrap ", count: 4)
        let t = try pair(text("bottom", 14, "Short"), text("bottom", 8, long))
        XCTAssertEqual(inFile(t), [])
        XCTAssertEqual(written(t), [])
    }

    // MARK: - Without the package's font

    func testWithoutTheFontTheFindingSaysItIsAnEstimate() throws {
        let textbook = [cue("First line", 0, 60), cue("Second line", 48, 96)]
        let guessed = try XCTUnwrap(written(textbook, font: .unknown).first)
        XCTAssertTrue(guessed.isEstimate)
        // A named font this Mac does not have is not silently replaced.
        XCTAssertTrue(try XCTUnwrap(written(textbook, font: .named("NoSuchFont-Regular-0000")).first).isEstimate)

        let subs = [cue("First line", 24, 96), cue("Second line", 72, 144)]
        let issue = try XCTUnwrap(ConformanceValidator.validatePerCue([track(subs)], formatID: .dcp_smpte)
            .first { $0.kind == .overlapOnScreen })
        XCTAssertTrue(issue.detail.contains(Check.estimateNote), issue.detail)
        XCTAssertFalse(issue.detail.contains("%"), issue.detail)
    }

    // MARK: - Crafted files

    /// A size no picture can mean does not trap, with or without a font.
    func testCraftedSizesDoNotTrap() throws {
        var options = ExportOptions()
        options.fontName = "NoSuchFont-Regular-0000"
        for size in ["inf", "-inf", "nan", "-5", "0", "1e300", "1e-300"] {
            let t = try smpte(size: size, [("00:00:01:00", "00:00:04:00", [text("bottom", 8, "One line")]),
                                           ("00:00:02:00", "00:00:05:00", [text("bottom", 8, "Other line")])])
            for layout in [Check.Layout.export(track: t, options: options).sane, Check.Layout.file(track: t).sane] {
                XCTAssertTrue(layout.fontPoints.isFinite && layout.fontPoints >= 1 && layout.fontPoints <= 500, size)
            }
            XCTAssertEqual(ConformanceValidator.validatePerCue([t], formatID: .dcp_smpte, options: options)
                .filter { $0.kind == .overlapOnScreen }.count, 1, size)
            XCTAssertEqual(ConformanceValidator.onScreenOverlaps(inFile: t).count, 1, size)
        }
        let bad = Check.Layout(pictureSize: CGSize(width: CGFloat.infinity, height: .nan),
                               fontPoints: .infinity, font: .unknown).sane
        XCTAssertEqual(bad.pictureSize, Check.Layout.flat)
        XCTAssertEqual(bad.fontPoints, 40)
    }

    // MARK: - From a DCP document

    func testTwoSpotsAtTheSameVpositionInASMPTEDocument() throws {
        let t = try smpte([("00:00:01:00", "00:00:04:00", [text("bottom", 8, "First line")]),
                           ("00:00:03:12", "00:00:06:00", [text("bottom", 8, "Second line")]),
                           ("00:00:07:00", "00:00:09:00", [text("bottom", 14, "Third line"), text("bottom", 8, "Fourth line")])])
        for all in [inFile(t), written(t)] {
            XCTAssertEqual(all.map { [$0.firstIndex, $0.secondIndex] }, [[0, 1]])
            XCTAssertEqual(all.first?.start.smpteString, "00:00:03:12")
            XCTAssertEqual(all.first?.end.smpteString, "00:00:04:00")
        }
    }

    // MARK: - Through the conformance check

    func testTheDCPConformanceCheckWarnsOncePerCueAndNamesBothTimecodes() throws {
        let subs = [cue("First line", 24, 96), cue("Second line", 72, 144), cue("Third line", 200, 250)]
        let issues = ConformanceValidator.validatePerCue([track(subs)], formatID: .dcp_smpte)
            .filter { $0.kind == .overlapOnScreen }
        let issue = try XCTUnwrap(issues.first)
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issue.severity, .warning)
        XCTAssertEqual(issue.cueNumbers, [2])
        XCTAssertTrue(issue.detail.contains(subs[0].startTime.smpteString), issue.detail)
        XCTAssertTrue(issue.detail.contains(subs[1].startTime.smpteString), issue.detail)
        XCTAssertFalse(ConformanceKind.overlapOnScreen.isAutoFixable)

        XCTAssertEqual(ConformanceValidator.validatePerCue([track(subs)], formatID: .dcp_interop)
            .filter { $0.kind == .overlapOnScreen }.count, 1)
        let summary = ConformanceValidator.validate([track(subs)], formatID: .dcp_smpte)
            .filter { $0.kind == .overlapOnScreen }
        XCTAssertEqual(summary.map(\.cueNumbers), [[2]])
        XCTAssertEqual(summary.first?.severity, .warning)

        XCTAssertTrue(ConformanceValidator.validatePerCue([track(subs)], formatID: .ttml_netflix)
            .allSatisfy { $0.kind != .overlapOnScreen })
    }

    /// Two two-line cues at one place: one finding, naming the pair once.
    func testAPairOfCuesIsNamedOnceInItsFinding() throws {
        let subs = [perLine([("First line", 15), ("Second line", 8)], 24, 96),
                    perLine([("Third line", 15), ("Fourth line", 8)], 72, 144)]
        let issues = ConformanceValidator.validatePerCue([track(subs)], formatID: .dcp_smpte)
            .filter { $0.kind == .overlapOnScreen }
        let issue = try XCTUnwrap(issues.first)
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issue.detail.components(separatedBy: subs[0].startTime.smpteString).count - 1, 1,
                       issue.detail)
    }

    // MARK: - Scale

    /// A feature's worth of placed two-line cues, some overrunning: swept,
    /// not compared pairwise.
    func testAFeatureLengthTrackIsCheckedQuickly() {
        var subs: [Subtitle] = []
        for i in 0..<2_500 {
            let start = Int64(i) * 60
            let end = start + (i % 100 == 0 ? 72 : 50)   // every 100th runs into the next
            subs.append(perLine([("First line number \(i)", 15), ("Second line here", 8)], start, end))
        }
        let began = Date()
        let all = written(subs)
        let elapsed = Date().timeIntervalSince(began)
        XCTAssertEqual(Set(all.map(\.secondIndex)).count, 25)
        XCTAssertLessThan(elapsed, 20, "2,500 cues took \(elapsed) s")
    }

    /// 10,000 cues all on screen at once, none on another (small type on a
    /// grid), and as many with nothing to draw: the sweep is one step per
    /// cue, not one pass over everything on screen per cue.
    func testTenThousandCuesOnScreenAtOnceAreSweptOnce() {
        var subs: [Subtitle] = []
        for i in 0..<10_000 {
            let block = TextBlock(plainText: "o", verticalPosition: .percentage(Double(1 + i / 100)),
                                  horizontalPosition: .percentage(Double(i % 100)))
            subs.append(Subtitle(startTime: tc(Int64(i)), endTime: tc(86_400), textBlocks: [block],
                                 verticalPosition: .percentage(8), horizontalPosition: .percentage(0),
                                 alignment: .left, useCustomPosition: true))
            subs.append(Subtitle(startTime: tc(Int64(i)), endTime: tc(86_400),
                                 textBlocks: [TextBlock(plainText: "  ")]))
        }
        var options = ExportOptions()
        options.fontSize = 8
        let t = track(subs)
        var layout = Check.Layout.export(track: t, options: options)
        layout.font = helvetica
        let began = Date()
        let report = Check.checkExport(of: t, formatID: .dcp_smpte, options: options, layout: layout)
        let elapsed = Date().timeIntervalSince(began)
        XCTAssertEqual(report.collisions, [])
        XCTAssertNotNil(report.crowdedAt)
        XCTAssertLessThan(elapsed, 10, "20,000 cues took \(elapsed) s")
    }

    /// The worst case: 2,000 cues all on screen at once, in one place. The
    /// work and the list are capped, and the list says it was cut and where
    /// the crowd began.
    func testEveryCueOnScreenAtOncePlaceIsCapped() throws {
        var subs: [Subtitle] = []
        for i in 0..<2_000 {
            subs.append(perLine([("Line number \(i) of the track", 14), ("Second line here", 8)], 0, 86_400))
        }
        let began = Date()
        let issues = ConformanceValidator.validatePerCue([track(subs)], formatID: .dcp_smpte)
            .filter { $0.kind == .overlapOnScreen }
        let elapsed = Date().timeIntervalSince(began)
        XCTAssertLessThan(elapsed, 30, "took \(elapsed) s")
        // The two closing findings belong to no cue: they sort with the
        // whole-track findings, first.
        let closing = issues.filter { $0.cueNumbers.isEmpty }
        XCTAssertEqual(issues.count, Check.maxCuesReported + closing.count)
        XCTAssertEqual(closing.map(\.detail).sorted(),
                       [Check.cutNote, try XCTUnwrap(Check.crowdedNote(Check.checkExport(of: track(subs), formatID: .dcp_smpte)))].sorted())
        let crowded = try XCTUnwrap(issues.last)
        XCTAssertEqual(crowded.detail.components(separatedBy: "00:00:00:00) and").count - 1,
                       Check.listedPerCue, crowded.detail)
        XCTAssertLessThan(crowded.detail.count, 2_000)
    }
}
