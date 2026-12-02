import XCTest
import AlphaSubCore
import AlphaSubLanguage
@testable import AlphaSubFormats

final class DCPInterOpLanguageTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        LanguageBaliseWiring.install()
    }

    private func makeTrack(language: String, fps: FrameRate = .fps24) -> Track {
        Track(
            name: "Test",
            language: LanguageCode(language),
            subtitles: [
                Subtitle(
                    startTime: Timecode(h: 0, m: 0, s: 0, f: 0, frameRate: fps),
                    endTime:   Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: fps),
                    textBlocks: [TextBlock(plainText: "Hello")]
                )
            ]
        )
    }

    func testExportFrenchLanguageBalise() throws {
        let track = makeTrack(language: "fr")
        let data = try DCPInterOpExporter.export([track], options: ExportOptions())
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<Language>FR</Language>"),
            "French track must export <Language>FR</Language>, got:\n\(xml)")
    }

    func testExportEnglishUSLanguageBalise() throws {
        let track = makeTrack(language: "en-US")
        let data = try DCPInterOpExporter.export([track], options: ExportOptions())
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<Language>EUS</Language>"),
            "English-US track must export <Language>EUS</Language>, got:\n\(xml)")
    }

    // MARK: - Bilingual language tag (MUL)

    private func makeBilingualTrack(primary: String, secondary: String) -> Track {
        var t = makeTrack(language: primary)
        t.secondaryLanguage = LanguageCode(secondary)
        return t
    }

    func testExportBilingualDefaultsToMul() throws {
        let track = makeBilingualTrack(primary: "fr", secondary: "nl")
        let data = try DCPInterOpExporter.export([track], options: ExportOptions())
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<Language>MUL</Language>"),
            "a bilingual track must default to <Language>MUL</Language>, got:\n\(xml)")
    }

    func testExportBilingualPrimaryOptionUsesTopLanguage() throws {
        let track = makeBilingualTrack(primary: "fr", secondary: "nl")
        let data = try DCPInterOpExporter.export([track],
            options: ExportOptions(extra: ["dcp_bilingual_lang": "primary"]))
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<Language>FR</Language>"),
            "the primary option must emit the top language, got:\n\(xml)")
        XCTAssertFalse(xml.contains("<Language>MUL</Language>"))
    }

    func testExportMonolingualIgnoresBilingualOption() throws {
        let track = makeTrack(language: "fr")
        let data = try DCPInterOpExporter.export([track],
            options: ExportOptions(extra: ["dcp_bilingual_lang": "mul"]))
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<Language>FR</Language>"),
            "a monolingual track must stay its own language regardless of the bilingual option, got:\n\(xml)")
        XCTAssertFalse(xml.contains("<Language>MUL</Language>"))
    }

    func testExportEmptyLanguageFallsBackToUnd() throws {
        let track = makeTrack(language: "")
        let data = try DCPInterOpExporter.export([track], options: ExportOptions())
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<Language>und</Language>"),
            "Empty language must fall back to <Language>und</Language> per ISDCF, got:\n\(xml)")
    }

    func testExportSimplifiedChineseLanguageBalise() throws {
        let track = makeTrack(language: "zh-Hans")
        let data = try DCPInterOpExporter.export([track], options: ExportOptions())
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<Language>ZHS</Language>"),
            "Simplified Chinese track must export <Language>ZHS</Language>, got:\n\(xml)")
    }

    func testExportLatinAmericanSpanishLanguageBalise() throws {
        // LAS is the ISDCF-preserved code for Latin American Spanish
        let track = makeTrack(language: "es-419")
        let data = try DCPInterOpExporter.export([track], options: ExportOptions())
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<Language>LAS</Language>"),
            "Latin American Spanish (es-419) must export <Language>LAS</Language>, got:\n\(xml)")
    }

    func testImportFrenchLanguage() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCSubtitle Version="1.1">
        <SubtitleID>test</SubtitleID>
        <MovieTitle>Test</MovieTitle>
        <ReelNumber>1</ReelNumber>
        <Language>FR</Language>
        <LoadFont Id="x" URI="x.ttf" />
        <Font Id="x" Color="FFFFFFFF" Size="42" Effect="border" EffectColor="FF000000">
        <Subtitle SpotNumber="1" TimeIn="00:00:00:000" TimeOut="00:00:01:000">
        <Text VPosition="0.92" HAlign="center">Hello</Text>
        </Subtitle>
        </Font>
        </DCSubtitle>
        """
        let data = xml.data(using: .utf8)!
        let tracks = try DCPInterOpImporter.import(data)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].language.rawValue, "fr")
    }

    func testImportEnglishUSLanguage() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCSubtitle Version="1.1">
        <SubtitleID>test</SubtitleID>
        <MovieTitle>Test</MovieTitle>
        <ReelNumber>1</ReelNumber>
        <Language>EUS</Language>
        <LoadFont Id="x" URI="x.ttf" />
        <Font Id="x" Color="FFFFFFFF" Size="42" Effect="border" EffectColor="FF000000">
        <Subtitle SpotNumber="1" TimeIn="00:00:00:000" TimeOut="00:00:01:000">
        <Text VPosition="0.92" HAlign="center">Hello</Text>
        </Subtitle>
        </Font>
        </DCSubtitle>
        """
        let data = xml.data(using: .utf8)!
        let tracks = try DCPInterOpImporter.import(data)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].language.rawValue, "en-US")
    }

    func testImportLASPreserved() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCSubtitle Version="1.1">
        <SubtitleID>test</SubtitleID>
        <MovieTitle>Test</MovieTitle>
        <ReelNumber>1</ReelNumber>
        <Language>LAS</Language>
        <LoadFont Id="x" URI="x.ttf" />
        <Font Id="x" Color="FFFFFFFF" Size="42" Effect="border" EffectColor="FF000000">
        <Subtitle SpotNumber="1" TimeIn="00:00:00:000" TimeOut="00:00:01:000">
        <Text VPosition="0.92" HAlign="center">Hola</Text>
        </Subtitle>
        </Font>
        </DCSubtitle>
        """
        let data = xml.data(using: .utf8)!
        let tracks = try DCPInterOpImporter.import(data)
        XCTAssertEqual(tracks[0].language.rawValue, "es-419")
    }

    // MARK: - Tick-based timecodes are frame-rate independent

    /// InterOp timecodes are ticks (1/250 s) derived from wall-clock seconds,
    /// so any source frame rate exports correctly — the old 24 fps-only gate
    /// was an artifact of the (incorrect) frame-based time emission.
    func testExportAcceptsAnySourceFrameRate() throws {
        let track = makeTrack(language: "en", fps: .fps25)
        let data = try DCPInterOpExporter.export([track], options: ExportOptions())
        let xml = String(data: data, encoding: .utf8) ?? ""
        // makeTrack's cue runs 0 s → 1 s @ 25 fps; tick times are rate-agnostic.
        XCTAssertTrue(xml.contains("TimeIn=\"00:00:00:000\""),
            "0 s must emit tick time 00:00:00:000, got:\n\(xml)")
        XCTAssertTrue(xml.contains("TimeOut=\"00:00:01:000\""),
            "1.0 s at 25 fps must emit tick time 00:00:01:000, got:\n\(xml)")
    }

    /// The font file and the XML's LoadFont URI are named after the chosen
    /// font ("Arial" → "Arial.ttf"), like the validated sample — not "font.ttf".
    func testFontURIUsesSelectedFontName() throws {
        let track = makeTrack(language: "en", fps: .fps24)
        var opts = ExportOptions(fontName: "Arial")
        let xml = String(data: try DCPInterOpExporter.export([track], options: opts), encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("URI=\"Arial.ttf\""), "LoadFont URI must be Arial.ttf, got:\n\(xml)")
        XCTAssertTrue(xml.contains("Supply font with file name: Arial.ttf"))

        opts.fontData = Data([0, 1, 0, 0])
        let result = try DCPInterOpExporter.exportToFiles([track], options: opts)
        XCTAssertEqual(result.files.last?.filename, "Arial.ttf",
            "bundled font file must match the URI")
    }

    /// The validated sample's structural invariants: explicit LoadFont close,
    /// Weight/AspectAdjust on Font, fades on Subtitle, Direction/VAlign on Text.
    func testExportMatchesAcceptedInterOpSampleStructure() throws {
        let track = makeTrack(language: "en", fps: .fps24)
        let data = try DCPInterOpExporter.export([track], options: ExportOptions())
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<DCSubtitle Version=\"1.1\">"))
        XCTAssertTrue(xml.contains("></LoadFont>"), "LoadFont must close explicitly, got:\n\(xml)")
        XCTAssertTrue(xml.contains("Weight=\"normal\""), "Font must carry Weight")
        XCTAssertTrue(xml.contains("AspectAdjust=\"1.00\""), "Font must carry AspectAdjust")
        XCTAssertTrue(xml.contains("FadeUpTime=\"0\" FadeDownTime=\"0\""), "Subtitle must carry fades")
        XCTAssertTrue(xml.contains("Direction=\"horizontal\""), "Text must carry Direction=horizontal")
        XCTAssertTrue(xml.contains("VAlign=\"bottom\""), "default Text must be bottom-anchored")
        XCTAssertTrue(xml.contains("VPosition=\"8.0\""), "default VPosition is 8 % above bottom")
        XCTAssertFalse(xml.contains("Effect="), "Effect must be omitted unless a border is requested")
    }
}
