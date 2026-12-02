import XCTest
import AlphaSubCore
import AlphaSubLanguage
@testable import AlphaSubFormats

final class DCPSMPTELanguageTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        LanguageBaliseWiring.install()
    }

    private func makeTrack(language: String, frameRate: FrameRate = .fps24) -> Track {
        Track(
            name: "Test",
            language: LanguageCode(language),
            subtitles: [
                Subtitle(
                    startTime: Timecode(h: 0, m: 0, s: 0, f: 0, frameRate: frameRate),
                    endTime:   Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: frameRate),
                    textBlocks: [TextBlock(plainText: "Hello")]
                )
            ]
        )
    }

    // MARK: - Latest (2014) version

    func testExportFrenchLanguageBalise() throws {
        let track = makeTrack(language: "fr")
        let data = try DCPSMPTEExporter.export([track], options: ExportOptions())
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<Language>fr</Language>"),
            "French track must export <Language>fr</Language>, got:\n\(xml)")
    }

    func testExportEnglishUSLanguageBalise() throws {
        let track = makeTrack(language: "en-US")
        let data = try DCPSMPTEExporter.export([track], options: ExportOptions())
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<Language>eus</Language>"),
            "en-US track must export DCNC tag <Language>eus</Language>, got:\n\(xml)")
    }

    func testExportEmptyLanguageFallsBackToUnd() throws {
        let track = makeTrack(language: "")
        let data = try DCPSMPTEExporter.export([track], options: ExportOptions())
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<Language>und</Language>"))
    }

    func testExportSimplifiedChineseLanguageBalise() throws {
        let track = makeTrack(language: "zh-Hans")
        let data = try DCPSMPTEExporter.export([track], options: ExportOptions())
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<Language>zhs</Language>"))
    }

    // MARK: - Bilingual language tag (mul)

    private func makeBilingualTrack(primary: String, secondary: String) -> Track {
        var t = makeTrack(language: primary)
        t.secondaryLanguage = LanguageCode(secondary)
        return t
    }

    func testExportBilingualDefaultsToMul() throws {
        let track = makeBilingualTrack(primary: "fr", secondary: "nl")
        let data = try DCPSMPTEExporter.export([track], options: ExportOptions())
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<Language>mul</Language>"),
            "a bilingual track must default to <Language>mul</Language>, got:\n\(xml)")
    }

    func testExportBilingualPrimaryOptionUsesTopLanguage() throws {
        let track = makeBilingualTrack(primary: "fr", secondary: "nl")
        let data = try DCPSMPTEExporter.export([track],
            options: ExportOptions(extra: ["dcp_bilingual_lang": "primary"]))
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<Language>fr</Language>"),
            "the primary option must emit the top language, got:\n\(xml)")
        XCTAssertFalse(xml.contains("<Language>mul</Language>"))
    }

    func testExportMonolingualIgnoresBilingualOption() throws {
        let track = makeTrack(language: "fr")
        let data = try DCPSMPTEExporter.export([track],
            options: ExportOptions(extra: ["dcp_bilingual_lang": "mul"]))
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("<Language>fr</Language>"),
            "a monolingual track must stay its own language regardless of the bilingual option, got:\n\(xml)")
        XCTAssertFalse(xml.contains("<Language>mul</Language>"))
    }

    // MARK: - Schema version variations

    func testExportLatestUses2014Namespace() throws {
        let track = makeTrack(language: "en")
        let data = try DCPSMPTEExporter.export([track], options: ExportOptions(extra: ["smpte_schema_version": "latest"]))
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("428-7/2014/DCST"))
    }

    func testExportV2010Namespace() throws {
        let track = makeTrack(language: "en")
        let data = try DCPSMPTEExporter.export([track], options: ExportOptions(extra: ["smpte_schema_version": "v2010"]))
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("428-7/2010/DCST"),
            "2010 export should use 428-7/2010/DCST namespace, got:\n\(xml.prefix(300))")
        XCTAssertTrue(xml.contains("Direction="),
            "2010 should include Direction attribute on <Text>")
        XCTAssertTrue(xml.contains("FadeUpTime="),
            "2010 should include FadeUpTime on <Subtitle>")
    }

    func testExportV2007OmitsDirectionAndFade() throws {
        let track = makeTrack(language: "en")
        let data = try DCPSMPTEExporter.export([track], options: ExportOptions(extra: ["smpte_schema_version": "v2007"]))
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("428-7/2007/DCST"),
            "2007 export should use 428-7/2007/DCST namespace")
        XCTAssertFalse(xml.contains("Direction="),
            "2007 should NOT include Direction attribute")
        XCTAssertFalse(xml.contains("FadeUpTime="),
            "2007 should NOT include FadeUpTime")
        // 2007 uses lowercase ID on LoadFont
        XCTAssertTrue(xml.contains("LoadFont ID="),
            "2007 should use LoadFont ID= (lowercase)")
    }

    func testExportV2014UsesUppercaseLoadFontID() throws {
        // Validated against an EasyDCP-accepted 2014 sample: the attribute is
        // uppercase ID (like 2007); mixed-case Id is what the schema rejects.
        let track = makeTrack(language: "en")
        let data = try DCPSMPTEExporter.export([track], options: ExportOptions(extra: ["smpte_schema_version": "v2014"]))
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("LoadFont ID="),
            "2014 must use LoadFont ID= (uppercase)")
        XCTAssertFalse(xml.contains("LoadFont Id="),
            "2014 must NOT use mixed-case Id= (EasyDCP error 60003)")
    }

    /// The exporter keeps a private copy of the LoadFont spelling. The public
    /// `DCPSchemaVersion` said `Id` for 2014 while nothing read it; this holds
    /// the two together so merging them can never bring error 60003 back.
    func testExporterLoadFontAgreesWithDCPSchemaVersion() throws {
        let track = makeTrack(language: "en")
        for version in DCPSchemaVersion.allCases {
            let data = try DCPSMPTEExporter.export([track],
                options: ExportOptions(extra: ["smpte_schema_version": version.rawValue]))
            let xml = String(data: data, encoding: .utf8) ?? ""
            XCTAssertTrue(xml.contains("<LoadFont \(version.loadFontAttributeCase)="),
                "\(version): the exporter and DCPSchemaVersion disagree on LoadFont, got:\n\(xml.prefix(400))")
        }
    }

    /// The default export (no explicit schema version) resolves to `.latest`
    /// (2014). Structure pinned to an EasyDCP-accepted 2014 sample
    /// (Zejtune_EN CC cine ok_fromSTL_PNG):
    ///   <LoadFont ID="FontID">urn:uuid:X</LoadFont>   (uppercase ID)
    ///   <Font ID="FontID" …>                          (symbolic match)
    /// and the bundled font file is named bare-UUID X. Regression for EasyDCP
    /// error 60003 (mixed-case `Id` rejected by the schema) and the follow-up
    /// "Font ID invalid" / "UUID has invalid format" semantic errors.
    func testDefaultExport2014MatchesAcceptedEasyDCPSample() throws {
        let track = makeTrack(language: "en")
        let data = try DCPSMPTEExporter.export([track], options: ExportOptions())
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("428-7/2014/DCST"),
            "default export should declare the 2014 DCST namespace")
        // Uppercase ID attribute, never mixed-case Id, never attribute-less.
        let loadFontMatch = try XCTUnwrap(
            xml.firstMatch(of: #/<LoadFont ID="([^"]+)">(urn:uuid:[0-9a-fA-F-]{36})</LoadFont>/#),
            "LoadFont must be <LoadFont ID=\"…\">urn:uuid:…</LoadFont>, got:\n\(xml)")
        XCTAssertFalse(xml.contains("LoadFont Id="),
            "mixed-case Id is rejected by the 2014 schema (EasyDCP 60003)")
        // Font references the SAME symbolic ID, not the URN.
        let symbolicID = String(loadFontMatch.output.1)
        XCTAssertTrue(xml.contains("<Font ID=\"\(symbolicID)\""),
            "Font ID must match LoadFont's symbolic ID exactly")
        XCTAssertFalse(xml.contains("<Font ID=\"urn:uuid:"),
            "Font ID must be symbolic, not the URN")
    }

    /// All schema versions keep the symbolic LoadFont ↔ Font ID pairing.
    func testAllSchemasKeepSymbolicFontID() throws {
        let track = makeTrack(language: "en")
        for version in ["v2007", "v2010", "v2014"] {
            let data = try DCPSMPTEExporter.export([track],
                options: ExportOptions(extra: ["smpte_schema_version": version]))
            let xml = String(data: data, encoding: .utf8) ?? ""
            XCTAssertTrue(xml.contains("<Font ID=\"FontID\""),
                "\(version) Font ID should be the symbolic name, got:\n\(xml)")
        }
    }

    /// The bundled font asset must be named with the bare UUID from the
    /// LoadFont URN — no "urn:uuid:" prefix, no extension — so EasyDCP can
    /// resolve it (an EasyDCP-accepted package ships its font that way, next to the XML).
    func testBundledFontFileIsNamedBareUUID() throws {
        let track = makeTrack(language: "en")
        var opts = ExportOptions()
        opts.fontData = Data([0x00, 0x01, 0x00, 0x00])  // fake TTF header
        opts.extra["dcp_font_urn"] = "urn:uuid:921d7ba6-69cb-4191-8e9c-657e10b41e8a"
        let result = try DCPSMPTEExporter.exportToFiles([track], options: opts)
        XCTAssertEqual(result.files.count, 2)
        XCTAssertEqual(result.files[1].filename, "921d7ba6-69cb-4191-8e9c-657e10b41e8a",
            "font file must be the bare UUID, no prefix/extension")
        let xml = String(data: result.files[0].data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains(">urn:uuid:921d7ba6-69cb-4191-8e9c-657e10b41e8a</LoadFont>"),
            "LoadFont URN must reference the same UUID as the font filename")
    }

    func testExportV2010HasLoadFontId() throws {
        let track = makeTrack(language: "en")
        let data = try DCPSMPTEExporter.export([track], options: ExportOptions(extra: ["smpte_schema_version": "v2010"]))
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("LoadFont Id="),
            "2010 should use LoadFont Id= (proper case)")
    }

    // MARK: - Export frame-rate conform (no retime)

    /// Choosing an export frame rate must conform timecodes to that rate while
    /// preserving the actual moment each subtitle appears (wall-clock seconds),
    /// and the emitted EditRate/TimeCodeRate must match the chosen rate. This
    /// mirrors the export pipeline: relabel via `convertFrameRate`, then export
    /// with the same `sourceFrameRate`.
    func testExportConformsFrameRateWithoutRetiming() throws {
        // Authored at 25 fps: a cue at exactly 2.0 s (frame 50).
        let track = Track(
            name: "Test",
            language: LanguageCode("en"),
            subtitles: [
                Subtitle(
                    startTime: Timecode(h: 0, m: 0, s: 2, f: 0, frameRate: .fps25),
                    endTime:   Timecode(h: 0, m: 0, s: 5, f: 0, frameRate: .fps25),
                    textBlocks: [TextBlock(plainText: "Hello")]
                )
            ]
        )
        let conformed = track.convertFrameRate(to: .fps24)
        let data = try DCPSMPTEExporter.export([conformed],
            options: ExportOptions(sourceFrameRate: .fps24))
        let xml = String(data: data, encoding: .utf8) ?? ""

        XCTAssertTrue(xml.contains("<EditRate>24 1</EditRate>"),
            "EditRate must reflect the chosen 24 fps, got:\n\(xml)")
        XCTAssertTrue(xml.contains("<TimeCodeRate>24</TimeCodeRate>"),
            "TimeCodeRate must reflect the chosen 24 fps")
        // 2.0 s at 24 fps is 00:00:02:00 — same wall-clock moment, relabeled.
        XCTAssertTrue(xml.contains("TimeIn=\"00:00:02:00\""),
            "start must stay at 2.0 s (frame 48 at 24fps), not retimed, got:\n\(xml)")
        // Wall-clock seconds preserved exactly for a whole-second boundary.
        XCTAssertEqual(conformed.subtitles[0].startTime.seconds, 2.0, accuracy: 0.0005)
        XCTAssertEqual(conformed.subtitles[0].endTime.seconds, 5.0, accuracy: 0.0005)
    }

    // MARK: - Import

    func testImportFrenchLanguage() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
        <Id>urn:uuid:test</Id>
        <ContentTitleText>Test</ContentTitleText>
        <Language>FR</Language>
        <EditRate>24 1</EditRate>
        <TimeCodeRate>24</TimeCodeRate>
        <StartTime>00:00:00:00</StartTime>
        <SubtitleList>
        <Font ID="x" Color="FFF2F2F2" Weight="normal" Size="42" Effect="border" EffectColor="FF000000" AspectAdjust="1.00">
        <Subtitle SpotNumber="1" TimeIn="00:00:00:00" TimeOut="00:00:01:00">
        <Text Vposition="8.0" Halign="center" Valign="bottom">Hello</Text>
        </Subtitle>
        </Font>
        </SubtitleList>
        </SubtitleReel>
        """
        let data = xml.data(using: .utf8)!
        let tracks = try DCPSMPTEImporter.import(data)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].language.rawValue, "fr")
    }

    func testImportDetectsSchemaVersion() throws {
        let xml2010 = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2010/DCST">
        <Id>urn:uuid:test</Id>
        <Language>EN</Language>
        <EditRate>24 1</EditRate>
        <TimeCodeRate>24</TimeCodeRate>
        <StartTime>00:00:00:00</StartTime>
        <SubtitleList>
        <Font ID="x" Color="FFF2F2F2" Weight="normal" Size="42" Effect="border" EffectColor="FF000000" AspectAdjust="1.00">
        </Font>
        </SubtitleList>
        </SubtitleReel>
        """
        let tracks = try DCPSMPTEImporter.import(xml2010.data(using: .utf8)!)
        XCTAssertEqual(tracks[0].metadata["smpte_schema_version"], "2010")
    }

    // MARK: - EffectSize locale-independent formatting (issue #39)

    func testEffectSizeUsesPeriodDecimalSeparator() throws {
        var opts = ExportOptions()
        opts.effectSize = 1.5
        let data = try DCPSMPTEExporter.export([makeTrack(language: "en")], options: opts)
        let xml = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("EffectSize=\"1.50\""),
            "EffectSize must be written with a '.' separator (1.50), never '1,5'. Got:\n\(xml)")
        XCTAssertFalse(xml.contains("EffectSize=\"1,5\""),
            "EffectSize must not use a comma decimal separator")
    }
}
