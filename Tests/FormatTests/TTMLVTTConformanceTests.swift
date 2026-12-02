import XCTest
import AlphaSubCore
import AlphaSubLanguage
@testable import AlphaSubFormats

/// Conformance of the TTML variants and WebVTT against the professional
/// (Rougegorge) reference output: integer frame rate, SMPTE timecodes for ITT,
/// IMSC1 for DaVinci, no BOM for WebVTT, etc.
final class TTMLVTTConformanceTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        LanguageBaliseWiring.install()
    }

    private func sampleTrack() -> Track {
        let fr = FrameRate.fps24
        func sub(_ s: Int, _ f: Int, _ es: Int, _ ef: Int, _ text: String,
                 align: TextAlignment = .center, top: Bool = false, italic: Bool = false) -> Subtitle {
            Subtitle(
                startTime: Timecode(h: 1, m: 0, s: s, f: f, frameRate: fr),
                endTime:   Timecode(h: 1, m: 0, s: es, f: ef, frameRate: fr),
                textBlocks: [TextBlock(segments: [TextSegment(text: text, style: italic ? .italic : [])])],
                verticalPosition: top ? .safeArea(.top) : .safeArea(.bottom),
                alignment: align
            )
        }
        return Track(name: "FRENCH", language: LanguageCode("fr"), subtitles: [
            sub(46, 0, 54, 8, "Ville côtière de Saint-Aubé", align: .left),
            sub(55, 0, 56, 0, "Tu m'as reconnu ?"),
            sub(58, 0, 59, 0, "Tu parles italien ?", italic: true),
        ])
    }

    private func export(_ exporter: any FormatExporter.Type) throws -> String {
        var o = ExportOptions(); o.sourceFrameRate = .fps24
        let data = try exporter.export([sampleTrack()], options: o)
        return String(data: data, encoding: .utf8) ?? ""
    }

    // MARK: integer frame rate (was "24.000" / "24.000000" — rejected by validators)

    func testNoFractionalFrameRate() throws {
        for exp: any FormatExporter.Type in [TTMLExporter.self, NetflixTTMLExporter.self,
                                             AmazonTTMLExporter.self, ITunesTTMLExporter.self,
                                             DaVinciTTMLExporter.self] {
            let xml = try export(exp)
            XCTAssertTrue(xml.contains("ttp:frameRate=\"24\""), "\(exp) should use integer frameRate")
            XCTAssertFalse(xml.contains("24.000"), "\(exp) must not emit fractional frameRate")
        }
    }

    // MARK: iTunes ITT — SMPTE timecodes + smpte timebase

    func testITTUsesSMPTETimecodes() throws {
        let xml = try export(ITunesTTMLExporter.self)
        XCTAssertTrue(xml.contains("ttp:timeBase=\"smpte\""))
        XCTAssertTrue(xml.contains("ttp:dropMode=\"nonDrop\""))
        XCTAssertTrue(xml.contains("begin=\"01:00:46:00\""), "SMPTE HH:MM:SS:FF, not milliseconds")
        XCTAssertFalse(xml.contains("01:00:46.000"), "must not use media-time millis")
        XCTAssertTrue(xml.contains("<body region=\"bottom\" style=\"style.ffffff\">"))
        XCTAssertTrue(xml.contains("<span style=\"style.italic.ffffff\">Tu parles italien ?</span>"))
    }

    func testITTForcedColour() throws {
        var o = ExportOptions(); o.sourceFrameRate = .fps24; o.extra["itt_color"] = "#FFFF00"
        let xml = String(data: try ITunesTTMLExporter.export([sampleTrack()], options: o), encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("xml:id=\"style.ffff00\""))
        XCTAssertTrue(xml.contains("tts:color=\"#ffff00\""))
    }

    // MARK: Netflix — media timebase, Arial 100%, xml:id + style on <p>

    func testNetflixStructure() throws {
        let xml = try export(NetflixTTMLExporter.self)
        XCTAssertTrue(xml.contains("ttp:timeBase=\"media\""))
        XCTAssertFalse(xml.contains("ttp:profile=\"netflix\""), "invalid profile id dropped")
        XCTAssertTrue(xml.contains("tts:fontFamily=\"Arial\""))
        XCTAssertTrue(xml.contains("<p xml:id=\"subtitle1\""))
        XCTAssertTrue(xml.contains("style=\"s1\" region=\"bottom\""))
        XCTAssertTrue(xml.contains("<span tts:fontStyle=\"italic\">Tu parles italien ?</span>"))
    }

    // MARK: DaVinci — IMSC1 profile, alignment-grouped divs, per-p sizing

    func testDaVinciIMSC() throws {
        let xml = try export(DaVinciTTMLExporter.self)
        XCTAssertTrue(xml.contains("ttp:profile=\"http://www.w3.org/ns/ttml/profile/imsc1/text\""))
        XCTAssertTrue(xml.contains("imsc1#styling"))
        XCTAssertTrue(xml.contains("<div region=\"bottom_left\" style=\"r0_style\">"))
        XCTAssertTrue(xml.contains("<div region=\"bottom_center\" style=\"r0_style\">"))
        XCTAssertTrue(xml.contains("tts:fontSize=\"55px\""))
        XCTAssertTrue(xml.contains("tts:fontStyle=\"italic\">Tu parles italien ?</p>"))
    }

    // MARK: DaVinci — what a whole cue shares sits on the <p>, never in a span per line

    /// Every cue wrapped in one `<font color>`, the way Resolve writes an SRT. It used to export as
    /// `<span>line</span><br /><span>line</span>`, which Resolve imports with
    /// lines missing. The cue must come out shaped like an uncoloured one.
    func testDaVinciWholeCueColourGoesOnTheParagraph() throws {
        let srt = """
        1
        00:12:04,083 --> 00:12:06,541
        <font color='#f2f2f2'>the tide comes in
        before the boats are back.</font>

        2
        00:12:07,333 --> 00:12:11,708
        <font color='#f2f2f2'>Can you hear it rising along
        the harbour wall, across the quay,</font>

        """
        let tracks = try SRTImporter.import(Data(srt.utf8), options: ImportOptions(targetFrameRate: .fps24))
        var o = ExportOptions(); o.sourceFrameRate = .fps24; o.fontSize = 54
        let xml = String(data: try DaVinciTTMLExporter.export(tracks, options: o), encoding: .utf8) ?? ""
        XCTAssertFalse(xml.contains("<span"), "a uniformly coloured cue needs no span")
        XCTAssertTrue(xml.contains(
            "<p begin=\"00:12:04.083\" end=\"00:12:06.542\" tts:color=\"#f2f2f2\" tts:fontSize=\"54px\">"
            + "the tide comes in<br />before the boats are back.</p>"), xml)
        XCTAssertTrue(xml.contains(
            "tts:color=\"#f2f2f2\" tts:fontSize=\"54px\">"
            + "Can you hear it rising along<br />the harbour wall, across the quay,</p>"), xml)
    }

    private func daVinci(_ blocks: [TextBlock]) throws -> String {
        let fr = FrameRate.fps24
        let track = Track(name: "EN", language: LanguageCode("en"), subtitles: [
            Subtitle(startTime: Timecode(h: 1, m: 0, s: 1, f: 0, frameRate: fr),
                     endTime: Timecode(h: 1, m: 0, s: 3, f: 0, frameRate: fr),
                     textBlocks: blocks)
        ])
        var o = ExportOptions(); o.sourceFrameRate = fr
        return String(data: try DaVinciTTMLExporter.export([track], options: o), encoding: .utf8) ?? ""
    }

    func testDaVinciColouredItalicCueCarriesBothOnTheParagraph() throws {
        let grey = TextColor(r: 0xf2, g: 0xf2, b: 0xf2)
        let xml = try daVinci([
            TextBlock(segments: [TextSegment(text: "first line", style: .italic, color: grey)]),
            TextBlock(segments: [TextSegment(text: "second line", style: .italic, color: grey)]),
        ])
        XCTAssertFalse(xml.contains("<span"))
        XCTAssertTrue(xml.contains(
            "tts:color=\"#f2f2f2\" tts:fontSize=\"55px\" tts:fontStyle=\"italic\">first line<br />second line</p>"), xml)
    }

    /// Measured in Resolve 21.1 (probe files imported, then read back through
    /// the scripting API and off the viewer): the importer keeps one style
    /// per subtitle and stops at the first `</span>`. `plain <span
    /// italic>word</span> tail<br />second line` arrives as "plain word",
    /// wholly italic. A partly styled cue is therefore written as plain text.
    func testDaVinciNeverWritesASpanSoAPartlyStyledCueKeepsItsText() throws {
        let grey = TextColor(r: 0xf2, g: 0xf2, b: 0xf2)
        let italicWord = try daVinci([
            TextBlock(segments: [TextSegment(text: "plain ", color: grey),
                                 TextSegment(text: "word", style: .italic, color: grey),
                                 TextSegment(text: " tail", color: grey)]),
            TextBlock(segments: [TextSegment(text: "second line", color: grey)]),
        ])
        XCTAssertFalse(italicWord.contains("<span"))
        XCTAssertTrue(italicWord.contains(
            "tts:color=\"#f2f2f2\" tts:fontSize=\"55px\">plain word tail<br />second line</p>"), italicWord)

        let italicLine = try daVinci([
            TextBlock(segments: [TextSegment(text: "italic line", style: .italic)]),
            TextBlock(segments: [TextSegment(text: "plain line")]),
        ])
        XCTAssertFalse(italicLine.contains("<span"))
        XCTAssertTrue(italicLine.contains("tts:fontSize=\"55px\">italic line<br />plain line</p>"), italicLine)

        let colouredWord = try daVinci([
            TextBlock(segments: [TextSegment(text: "JOHN:", color: .yellow), TextSegment(text: " hello")]),
            TextBlock(segments: [TextSegment(text: "second line")]),
        ])
        XCTAssertFalse(colouredWord.contains("<span"))
        XCTAssertTrue(colouredWord.contains(
            "tts:color=\"#ffffff\" tts:fontSize=\"55px\">JOHN: hello<br />second line</p>"), colouredWord)
    }

    /// `<i>one</i> <i>two</i>` is an italic cue: the space between the two
    /// runs carries no style of its own.
    func testDaVinciWhitespaceBetweenItalicRunsDoesNotUnmakeAnItalicCue() throws {
        let xml = try daVinci([
            TextBlock(segments: [TextSegment(text: "one", style: .italic), TextSegment(text: " "),
                                 TextSegment(text: "two", style: .italic)]),
        ])
        XCTAssertTrue(xml.contains("tts:fontStyle=\"italic\">one two</p>"), xml)
    }

    // MARK: WebVTT — no BOM, SDH STYLE preset, explicit cue settings, literal apostrophe

    func testWebVTT() throws {
        var o = ExportOptions(); o.sourceFrameRate = .fps24
        let data = try WebVTTExporter.export([sampleTrack()], options: o)
        XCTAssertNotEqual(data.first, 0xEF, "no UTF-8 BOM")
        let vtt = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(vtt.hasPrefix("WEBVTT"))
        XCTAssertTrue(vtt.contains("::cue(.off-screen)"))
        XCTAssertTrue(vtt.contains("align:center position:50%,center line:94.0%"))
        XCTAssertTrue(vtt.contains("align:left position:5.0% size:95.0%"))
        XCTAssertTrue(vtt.contains("Tu m'as reconnu ?"), "apostrophe stays literal")
        XCTAssertTrue(vtt.contains("<i>Tu parles italien ?</i>"))
    }

    // MARK: no apostrophe entity escaping in TTML text content

    func testNoApostropheEntityInTTML() throws {
        for exp: any FormatExporter.Type in [NetflixTTMLExporter.self, ITunesTTMLExporter.self, DaVinciTTMLExporter.self] {
            let xml = try export(exp)
            XCTAssertFalse(xml.contains("&apos;"), "\(exp) should keep apostrophes literal")
            XCTAssertTrue(xml.contains("Tu m'as reconnu ?"))
        }
    }

    // MARK: Amazon — DFXP extension, generic font family, defined regions

    func testAmazonDFXP() throws {
        XCTAssertEqual(AmazonTTMLExporter.fileExtension, "dfxp",
                       "Amazon Prime Video requires a .dfxp extension")
        let xml = try export(AmazonTTMLExporter.self)
        XCTAssertTrue(xml.contains("ttp:timeBase=\"media\""))
        XCTAssertTrue(xml.contains("tts:fontFamily=\"proportionalSansSerif\""),
                      "AWS MediaConvert wants a generic font family")
        XCTAssertTrue(xml.contains("<body style=\"s1\">"))
        // Both regions defined (the old code referenced an undefined "top").
        XCTAssertTrue(xml.contains("xml:id=\"bottom\""))
        XCTAssertTrue(xml.contains("xml:id=\"top\""))
        XCTAssertFalse(xml.contains("style=\"s0\""), "dangling style id must be gone")
    }

    func testAmazonRTLDirection() throws {
        let fr = FrameRate.fps24
        let track = Track(name: "AR", language: LanguageCode("ar"), subtitles: [
            Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: fr),
                     endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: fr),
                     textBlocks: [TextBlock(plainText: "مرحبا")])
        ])
        var o = ExportOptions(); o.sourceFrameRate = fr
        let xml = String(data: try AmazonTTMLExporter.export([track], options: o), encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("tts:direction=\"rtl\""), "Arabic should set RTL direction")
        XCTAssertTrue(xml.contains("tts:unicodeBidi=\"embed\""))
        XCTAssertTrue(xml.contains("xml:lang=\"ar\""))
    }

    // MARK: language override from the export dialog (extra["ttml_lang"])

    func testLanguageOverride() throws {
        var o = ExportOptions(); o.sourceFrameRate = .fps24; o.extra["ttml_lang"] = "de"
        for exp: any FormatExporter.Type in [NetflixTTMLExporter.self, ITunesTTMLExporter.self,
                                             DaVinciTTMLExporter.self, AmazonTTMLExporter.self] {
            let xml = String(data: try exp.export([sampleTrack()], options: o), encoding: .utf8) ?? ""
            XCTAssertTrue(xml.contains("xml:lang=\"de\""), "\(exp) should honour the language override")
        }
    }
}
