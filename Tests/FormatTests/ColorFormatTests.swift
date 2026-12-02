import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// Per-segment text colour: import + export coverage for SRT, EBU STL, ASS,
/// WebVTT, and TTML.
final class ColorFormatTests: XCTestCase {

    private let fr = FrameRate.fps25

    private func makeTrack(_ blocks: [TextBlock], language: String = "en") -> Track {
        Track(
            name: "Color",
            language: LanguageCode(language),
            subtitles: [
                Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: fr),
                         endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: fr),
                         textBlocks: blocks),
            ]
        )
    }

    // MARK: - SRT

    func testSRTImportNamedFontColor() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:03,000
        <font color="yellow">JOHN:</font> Hello there

        """
        let tracks = try SRTImporter.import(Data(srt.utf8))
        let segs = try XCTUnwrap(tracks.first?.subtitles.first?.textBlocks.first?.segments)
        XCTAssertEqual(segs.first?.color, .yellow)
        XCTAssertEqual(segs.first?.text, "JOHN:")
        XCTAssertNil(segs.last?.color)
        XCTAssertTrue(segs.last?.text.contains("Hello there") ?? false)
    }

    func testSRTImportHexFontColor() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:03,000
        <font color="#ff0000">red</font> and <i><font color="#0f0">green italic</font></i>

        """
        let tracks = try SRTImporter.import(Data(srt.utf8))
        let segs = try XCTUnwrap(tracks.first?.subtitles.first?.textBlocks.first?.segments)
        XCTAssertEqual(segs.first?.color, .red)
        let greenSeg = try XCTUnwrap(segs.first { $0.text.contains("green italic") })
        XCTAssertEqual(greenSeg.color, .green)
        XCTAssertTrue(greenSeg.style.contains(.italic))
        // Text between the tags stays uncoloured.
        XCTAssertTrue(segs.contains { $0.color == nil && $0.text.contains("and") })
    }

    func testSRTExportRoundTrip() throws {
        let track = makeTrack([TextBlock(segments: [
            TextSegment(text: "CYAN ", color: .cyan),
            TextSegment(text: "plain"),
        ])])
        let data = try SRTExporter.export([track])
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("<font color=\"#00ffff\">CYAN </font>plain"), text)

        let back = try SRTImporter.import(data)
        let segs = try XCTUnwrap(back.first?.subtitles.first?.textBlocks.first?.segments)
        XCTAssertEqual(segs.first?.color, .cyan)
        XCTAssertNil(segs.last?.color)
    }

    func testSRTExportColorlessHasNoFontTags() throws {
        let track = makeTrack([TextBlock(plainText: "No colour here")])
        let data = try SRTExporter.export([track])
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(text.contains("<font"))
    }

    // MARK: - EBU STL

    func testSTLTeletextColorRoundTrip() throws {
        let track = makeTrack([TextBlock(segments: [
            TextSegment(text: "YELLOW ", color: .yellow),
            TextSegment(text: "white"),
        ])], language: "en")
        // Default STL settings are teletext level 2.
        let data = try EBUSTLExporter.export([track], options: ExportOptions(sourceFrameRate: fr))

        // The TTI text field must carry AlphaYellow (0x03) before the coloured
        // run and AlphaWhite (0x07) before the return to default.
        let tti = [UInt8](data.dropFirst(1024 + 16))
        XCTAssertTrue(tti.contains(0x03), "AlphaYellow control code missing")
        XCTAssertTrue(tti.contains(0x07), "AlphaWhite control code missing on return to default")

        let back = try EBUSTLImporter.import(data)
        let segs = try XCTUnwrap(back.first?.subtitles.first?.textBlocks.first?.segments)
        XCTAssertEqual(segs.first?.color, .yellow)
        XCTAssertTrue(segs.first?.text.contains("YELLOW") ?? false)
        XCTAssertNil(segs.last?.color)
        XCTAssertTrue(segs.last?.text.contains("white") ?? false)
    }

    func testSTLOpenModeEmitsNoColorCodes() throws {
        let track = makeTrack([TextBlock(segments: [
            TextSegment(text: "YELLOW", color: .yellow),
        ])])
        var opts = ExportOptions(sourceFrameRate: fr)
        opts.extra["stl_dsc"] = "0"                      // open subtitles
        let data = try EBUSTLExporter.export([track], options: opts)
        let textField = [UInt8](data.dropFirst(1024 + 16).prefix(112))
        XCTAssertFalse(textField.contains { $0 <= 0x07 },
                       "open-subtitle mode must not carry teletext colour codes")
    }

    func testSTLColorlessTeletextExportUnchangedByColorSupport() throws {
        // A colourless cue must produce a text field without any alpha-colour
        // codes (byte-compatibility with pre-colour versions).
        let track = makeTrack([TextBlock(plainText: "Plain white text")])
        let data = try EBUSTLExporter.export([track], options: ExportOptions(sourceFrameRate: fr))
        let textField = [UInt8](data.dropFirst(1024 + 16).prefix(112))
        XCTAssertFalse(textField.contains { $0 <= 0x07 })
    }

    func testSTLNonTeletextColorSnapsToPalette() throws {
        // Orange is not a teletext colour — it must export as its closest
        // palette entry (yellow) and re-import as yellow.
        let orange = TextColor(r: 0xFF, g: 0xA5, b: 0x00)
        let track = makeTrack([TextBlock(segments: [TextSegment(text: "ORANGE", color: orange)])])
        let data = try EBUSTLExporter.export([track], options: ExportOptions(sourceFrameRate: fr))
        let back = try EBUSTLImporter.import(data)
        let seg = try XCTUnwrap(back.first?.subtitles.first?.textBlocks.first?.segments.first)
        XCTAssertEqual(seg.color, orange.closestTeletextColor)
    }

    // MARK: - ASS

    func testASSImportInlineColorOverrideAndStylePrimary() throws {
        let ass = """
        [Script Info]
        ScriptType: v4.00+

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H80000000,0,0,0,0,100,100,0,0,1,1,0,2,10,10,30,1
        Style: Yellow,Arial,20,&H0000FFFF,&H000000FF,&H00000000,&H80000000,0,0,0,0,100,100,0,0,1,1,0,2,10,10,30,1

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,white {\\1c&H0000FF&}red{\\1c&HFFFFFF&} white again
        Dialogue: 0,0:00:04.00,0:00:06.00,Yellow,,0,0,0,,style coloured
        """
        let tracks = try ASSImporter.import(Data(ass.utf8))
        let subs = try XCTUnwrap(tracks.first?.subtitles)
        XCTAssertEqual(subs.count, 2)

        // Inline override: &H0000FF& is BGR for red; &HFFFFFF& resets to default.
        let segs = try XCTUnwrap(subs[0].textBlocks.first?.segments)
        XCTAssertNil(segs.first?.color)
        let redSeg = try XCTUnwrap(segs.first { $0.text == "red" })
        XCTAssertEqual(redSeg.color, .red)
        XCTAssertNil(segs.last?.color)

        // Style PrimaryColour &H0000FFFF& is BGR for yellow.
        let styled = try XCTUnwrap(subs[1].textBlocks.first?.segments.first)
        XCTAssertEqual(styled.color, .yellow)
    }

    func testASSExportInlineColorOverrides() throws {
        let track = makeTrack([TextBlock(segments: [
            TextSegment(text: "YELLOW ", color: .yellow),
            TextSegment(text: "plain"),
        ])])
        let data = try ASSExporter.export([track])
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        // Yellow (RGB ffff00) in BGR override order is 00FFFF; the following
        // uncoloured run resets to the style's white.
        XCTAssertTrue(text.contains("{\\1c&H00FFFF&}YELLOW "), text)
        XCTAssertTrue(text.contains("{\\1c&HFFFFFF&}plain"), text)
    }

    // MARK: - WebVTT

    func testVTTImportColorClasses() throws {
        let vtt = """
        WEBVTT

        1
        00:00:01.000 --> 00:00:03.000
        <c.yellow>JOHN:</c> <c.cyan>hello</c> plain

        """
        let tracks = try WebVTTImporter.import(Data(vtt.utf8))
        let segs = try XCTUnwrap(tracks.first?.subtitles.first?.textBlocks.first?.segments)
        XCTAssertEqual(segs.first?.color, .yellow)
        let cyanSeg = try XCTUnwrap(segs.first { $0.text == "hello" })
        XCTAssertEqual(cyanSeg.color, .cyan)
        XCTAssertNil(segs.last?.color)
    }

    func testVTTExportColorClasses() throws {
        let offPalette = TextColor(r: 0x12, g: 0x34, b: 0x56)
        let track = makeTrack([TextBlock(segments: [
            TextSegment(text: "MAGENTA", color: .magenta),
            TextSegment(text: " plain"),
            TextSegment(text: " odd", color: offPalette),
        ])])
        let data = try WebVTTExporter.export([track])
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("<c.magenta>MAGENTA</c>"), text)
        // Colours without a standard class name are skipped on export.
        XCTAssertFalse(text.contains("123456"))
        XCTAssertTrue(text.contains(" odd"))
    }

    // MARK: - TTML

    func testTTMLImportSpanColor() throws {
        let ttml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:tts="http://www.w3.org/ns/ttml#styling" xml:lang="en">
          <body><div>
            <p begin="00:00:01.000" end="00:00:03.000"><span tts:color="yellow">JOHN:</span> <span tts:color="#00ffff">hi</span> <span tts:color="white">plain</span></p>
          </div></body>
        </tt>
        """
        let tracks = try TTMLImporter.import(Data(ttml.utf8))
        let segs = try XCTUnwrap(tracks.first?.subtitles.first?.textBlocks.first?.segments)
        let yellow = try XCTUnwrap(segs.first { $0.text.contains("JOHN") })
        XCTAssertEqual(yellow.color, .yellow)
        let cyan = try XCTUnwrap(segs.first { $0.text == "hi" })
        XCTAssertEqual(cyan.color, .cyan)
        // Explicit white is the format default → nil.
        let white = try XCTUnwrap(segs.first { $0.text == "plain" })
        XCTAssertNil(white.color)
    }

    func testTTMLExportersEmitColorSpans() throws {
        let track = makeTrack([TextBlock(segments: [
            TextSegment(text: "GREEN", color: .green),
            TextSegment(text: " rest"),
        ])])
        let exports: [(String, Data)] = [
            ("generic", try TTMLExporter.export([track])),
            ("netflix", try NetflixTTMLExporter.export([track])),
            ("amazon", try AmazonTTMLExporter.export([track])),
            ("itunes", try ITunesTTMLExporter.export([track])),
        ]
        for (name, data) in exports {
            let text = try XCTUnwrap(String(data: data, encoding: .utf8))
            XCTAssertTrue(text.contains("tts:color=\"#00ff00\">GREEN</span>"),
                          "\(name) exporter must emit tts:color span, got: \(text.prefix(400))")
        }
        // Resolve drops everything after a </span> (measured in 21.1), so its
        // dialect carries a colour only when the whole cue has it — on the <p>.
        let davinci = try XCTUnwrap(String(data: try DaVinciTTMLExporter.export([track]), encoding: .utf8))
        XCTAssertFalse(davinci.contains("<span"))
        XCTAssertTrue(davinci.contains(">GREEN rest</p>"), String(davinci.suffix(300)))
        let allGreen = makeTrack([TextBlock(segments: [TextSegment(text: "GREEN", color: .green)])])
        let whole = try XCTUnwrap(String(data: try DaVinciTTMLExporter.export([allGreen]), encoding: .utf8))
        XCTAssertTrue(whole.contains("tts:color=\"#00ff00\""), String(whole.suffix(300)))
        XCTAssertTrue(whole.contains(">GREEN</p>"), String(whole.suffix(300)))
    }

    func testTTMLGenericExportRoundTrip() throws {
        let track = makeTrack([TextBlock(segments: [
            TextSegment(text: "GREEN", color: .green),
            TextSegment(text: "rest"),
        ])])
        let data = try TTMLExporter.export([track])
        let back = try TTMLImporter.import(data)
        let segs = try XCTUnwrap(back.first?.subtitles.first?.textBlocks.first?.segments)
        let green = try XCTUnwrap(segs.first { $0.text == "GREEN" })
        XCTAssertEqual(green.color, .green)
        let rest = try XCTUnwrap(segs.first { $0.text == "rest" })
        XCTAssertNil(rest.color)
    }
}
