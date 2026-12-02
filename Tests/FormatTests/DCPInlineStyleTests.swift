import XCTest
import AlphaSubCore
import AlphaSubLanguage
@testable import AlphaSubFormats

/// One italicised word inside a cue, on the wire.
///
/// `<Text>` is mixed content in both DCP subtitle schemas — ST 428-7's
/// DCDMSubtitle and InterOp's DCSubtitle — so a nested `<Font>` may wrap a
/// single word. Both importers had always read per-run `Italic` *and* `Weight`,
/// but the exporters only ever wrote `Italic`: a DCP with one bold word
/// imported correctly and then lost the bold on the way back out.
///
/// The two schemas disagree on one spelling, which is easy to get wrong and
/// invalidates the file when you do: ST 428-7 has `Underline`, InterOp has
/// `Underlined`. Verified against DCDMSubtitle-2007/2010/2014.xsd and
/// DCSubtitle.xsd.
final class DCPInlineStyleTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        LanguageBaliseWiring.install()
    }

    /// "Il a dit *non* hier." — plain, italic, plain.
    private func oneItalicWordCue() -> Subtitle {
        Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
                 endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
                 textBlocks: [TextBlock(segments: [
                    TextSegment(text: "Il a dit ", style: []),
                    TextSegment(text: "non", style: .italic),
                    TextSegment(text: " hier.", style: []),
                 ])])
    }

    private func oneBoldWordCue() -> Subtitle {
        Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
                 endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
                 textBlocks: [TextBlock(segments: [
                    TextSegment(text: "Jamais ", style: []),
                    TextSegment(text: "plus", style: .bold),
                 ])])
    }

    private func track(_ subs: [Subtitle], origin: String) -> Track {
        Track(name: "T", subtitles: subs, formatOrigin: origin, frameRate: .fps24)
    }

    // MARK: - SMPTE (ST 428-7)

    func testSMPTEWritesOneItalicWordAsANestedFont() throws {
        let xml = String(decoding: try DCPSMPTEExporter.export(
            [track([oneItalicWordCue()], origin: "dcp_smpte")], options: nil), as: UTF8.self)
        XCTAssertTrue(xml.contains("Il a dit <Font Italic=\"yes\">non</Font> hier."),
                      "expected one italicised run in:\n\(xml)")
    }

    func testSMPTEWritesOneBoldWordAsANestedFont() throws {
        let xml = String(decoding: try DCPSMPTEExporter.export(
            [track([oneBoldWordCue()], origin: "dcp_smpte")], options: nil), as: UTF8.self)
        XCTAssertTrue(xml.contains("<Font Weight=\"bold\">plus</Font>"),
                      "expected a per-run Weight in:\n\(xml)")
    }

    /// ST 428-7 spells it `Underline`. `Underlined` — InterOp's spelling — is
    /// not in the schema and fails validation.
    func testSMPTEUsesTheSchemaSpellingForUnderline() throws {
        let sub = Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
                           endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
                           textBlocks: [TextBlock(segments: [
                            TextSegment(text: "Souligné", style: .underline)])])
        let xml = String(decoding: try DCPSMPTEExporter.export(
            [track([sub], origin: "dcp_smpte")], options: nil), as: UTF8.self)
        XCTAssertTrue(xml.contains("Underline=\"yes\""), xml)
        XCTAssertFalse(xml.contains("Underlined="), "that is InterOp's spelling:\n\(xml)")
    }

    /// A whole-cue bold document already carries `Weight="bold"` on the outer
    /// `<Font>`; repeating it per run is noise, and the run must never write
    /// `normal`, which would cancel it.
    func testSMPTEOmitsRunWeightWhenTheDocumentIsAlreadyBold() throws {
        var options = ExportOptions()
        options.boldFont = true
        let xml = String(decoding: try DCPSMPTEExporter.export(
            [track([oneBoldWordCue()], origin: "dcp_smpte")], options: options), as: UTF8.self)
        XCTAssertFalse(xml.contains("<Font Weight="), "redundant per-run weight in:\n\(xml)")
        XCTAssertFalse(xml.contains("Weight=\"normal\""), xml)
    }

    func testSMPTEInlineStyleSurvivesARoundTrip() throws {
        let exported = try DCPSMPTEExporter.export(
            [track([oneItalicWordCue(), oneBoldWordCue()], origin: "dcp_smpte")], options: nil)
        let back = try DCPSMPTEImporter.import(exported, options: nil)
        let subs = try XCTUnwrap(back.first?.subtitles)
        XCTAssertEqual(subs.count, 2)

        let italic = try XCTUnwrap(subs.first?.textBlocks.first?.segments)
        XCTAssertEqual(italic.map(\.text), ["Il a dit ", "non", " hier."],
                       "the text between the runs is the author's, spaces included")
        XCTAssertEqual(italic.map { $0.style.contains(.italic) }, [false, true, false])

        let bold = try XCTUnwrap(subs.last?.textBlocks.first?.segments)
        XCTAssertEqual(bold.map { $0.style.contains(.bold) }, [false, true])
    }

    // MARK: - InterOp

    func testInterOpWritesOneItalicWordAsANestedFont() throws {
        let xml = String(decoding: try DCPInterOpExporter.export(
            [track([oneItalicWordCue()], origin: "dcp_interop")], options: nil), as: UTF8.self)
        XCTAssertTrue(xml.contains("Il a dit <Font Italic=\"yes\">non</Font> hier."),
                      "expected one italicised run in:\n\(xml)")
    }

    func testInterOpWritesOneBoldWordAsANestedFont() throws {
        let xml = String(decoding: try DCPInterOpExporter.export(
            [track([oneBoldWordCue()], origin: "dcp_interop")], options: nil), as: UTF8.self)
        XCTAssertTrue(xml.contains("<Font Weight=\"bold\">plus</Font>"),
                      "expected a per-run Weight in:\n\(xml)")
    }

    /// InterOp spells it `Underlined`, with the D.
    func testInterOpUsesTheSchemaSpellingForUnderline() throws {
        let sub = Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
                           endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
                           textBlocks: [TextBlock(segments: [
                            TextSegment(text: "Souligné", style: .underline)])])
        let xml = String(decoding: try DCPInterOpExporter.export(
            [track([sub], origin: "dcp_interop")], options: nil), as: UTF8.self)
        XCTAssertTrue(xml.contains("Underlined=\"yes\""), xml)
    }

    func testInterOpInlineStyleSurvivesARoundTrip() throws {
        let exported = try DCPInterOpExporter.export(
            [track([oneItalicWordCue(), oneBoldWordCue()], origin: "dcp_interop")], options: nil)
        let back = try DCPInterOpImporter.import(exported, options: nil)
        let subs = try XCTUnwrap(back.first?.subtitles)
        XCTAssertEqual(subs.count, 2)

        let italic = try XCTUnwrap(subs.first?.textBlocks.first?.segments)
        XCTAssertEqual(italic.map { $0.style.contains(.italic) }, [false, true, false])
        let bold = try XCTUnwrap(subs.last?.textBlocks.first?.segments)
        XCTAssertEqual(bold.map { $0.style.contains(.bold) }, [false, true])
    }

    // MARK: - What a player draws

    /// `DCPLineResolver` is what both apps' overlays draw from. It used to
    /// flatten each line to `plainText`, which is why an imported DCP with one
    /// italic word rendered entirely plain in AlphaDCP.
    func testResolvedLinesKeepTheirRuns() {
        let cue = oneItalicWordCue()
        let lines = DCPLineResolver.lines(for: cue, cuePosition: DCPResolvedPosition(
            vertical: .percentage(8), horizontal: .centered, alignment: .center))

        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].segments.map(\.text), ["Il a dit ", "non", " hier."])
        XCTAssertEqual(lines[0].segments[1].style, .italic)
        XCTAssertEqual(lines[0].text, "Il a dit non hier.", "the flattened text is unchanged")
    }

    /// A cue with no per-line positions is still drawn as one line, with the
    /// line break between blocks preserved — the layout every non-DCP format
    /// relies on.
    func testUnpositionedMultiLineCueKeepsItsLineBreak() {
        let cue = Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
                           endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
                           textBlocks: [TextBlock(plainText: "Bonjour Anne,"),
                                        TextBlock(segments: [TextSegment(text: "comment vas-tu ?", style: .italic)])])
        let lines = DCPLineResolver.lines(for: cue, cuePosition: DCPResolvedPosition(
            vertical: .percentage(8), horizontal: .centered, alignment: .center))

        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].text, "Bonjour Anne,\ncomment vas-tu ?")
        XCTAssertEqual(lines[0].segments.last?.style, .italic)
    }
}
