import XCTest
import AlphaSubCore
import AlphaSubLanguage
@testable import AlphaSubFormats

/// Issue #50: colours encoded in a DCP subtitle file never showed anywhere.
/// Both importers walked the `<Font>` elements for italics and weight but
/// ignored `Color`, so every cue arrived white — and the exporters, having
/// nothing to write, dropped the colour permanently on the next round trip.
final class DCPColorImportTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        LanguageBaliseWiring.install()
    }

    // MARK: - Hex conversion

    /// DCP writes AARRGGBB. Read as #RRGGBBAA the channels rotate, so a yellow
    /// cue (FFFFFF00) would come back white.
    func testAlphaFirstHexIsNotMisread() {
        XCTAssertEqual(DCPColor.textColor(fromHex: "FFFFFF00"), .yellow)
        XCTAssertEqual(DCPColor.textColor(fromHex: "FFFF0000"), .red)
        XCTAssertEqual(DCPColor.textColor(fromHex: "FF00FF00"), .green)
    }

    func testBareSixDigitHexIsAccepted() {
        XCTAssertEqual(DCPColor.textColor(fromHex: "00FFFF"), .cyan)
    }

    func testGarbageHexIsRejected() {
        XCTAssertNil(DCPColor.textColor(fromHex: ""))
        XCTAssertNil(DCPColor.textColor(fromHex: "nope"))
        XCTAssertNil(DCPColor.textColor(fromHex: "FFF"))
    }

    func testHexRoundTrip() throws {
        let c = try XCTUnwrap(DCPColor.textColor(fromHex: "FF1E90FF"))
        XCTAssertEqual(DCPColor.hex(from: c), "FF1E90FF")
    }

    // MARK: - SMPTE import

    private let smpteWithColor = """
    <?xml version="1.0" encoding="UTF-8"?>
    <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
      <Id>urn:uuid:11111111-2222-3333-4444-555555555555</Id>
      <ContentTitleText>Colour Test</ContentTitleText>
      <EditRate>24 1</EditRate>
      <TimeCodeRate>24</TimeCodeRate>
      <SubtitleList>
        <Font ID="F1" Color="FFF2F2F2" Size="42" Weight="normal" Effect="border" EffectColor="FF000000" EffectSize="1.50">
          <Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:03:00">
            <Text Vposition="8.0" Halign="center" Valign="bottom" Hposition="0.0"><Font Color="FFFFFF00">Yellow speaker</Font></Text>
          </Subtitle>
          <Subtitle SpotNumber="2" TimeIn="00:00:04:00" TimeOut="00:00:06:00">
            <Font Color="FF00FF00"><Text Vposition="8.0" Halign="center" Valign="bottom" Hposition="0.0">Whole cue green</Text></Font>
          </Subtitle>
        </Font>
      </SubtitleList>
    </SubtitleReel>
    """

    func testSMPTEImportsPerRunColor() throws {
        let tracks = try DCPSMPTEImporter.import(Data(smpteWithColor.utf8), options: nil)
        let seg = try XCTUnwrap(tracks.first?.subtitles.first?.textBlocks.first?.segments.first)
        XCTAssertEqual(seg.color, .yellow)
    }

    /// A colour set on a `<Font>` that *wraps* the `<Text>` is how a whole-cue
    /// colour is written — the same shape as whole-cue italics.
    func testSMPTEInheritsColorFromWrappingFont() throws {
        let tracks = try DCPSMPTEImporter.import(Data(smpteWithColor.utf8), options: nil)
        let sub = try XCTUnwrap(tracks.first?.subtitles.dropFirst().first)
        let seg = try XCTUnwrap(sub.textBlocks.first?.segments.first)
        XCTAssertEqual(seg.color, .green)
    }

    func testSMPTEReportsColorPresence() throws {
        let tracks = try DCPSMPTEImporter.import(Data(smpteWithColor.utf8), options: nil)
        XCTAssertTrue(try XCTUnwrap(tracks.first?.subtitles.first).hasColor)
    }

    // MARK: - SMPTE export

    func testSMPTEExportWritesSegmentColor() throws {
        let sub = Subtitle(
            startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
            endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
            textBlocks: [TextBlock(segments: [TextSegment(text: "Yellow", style: [], color: .yellow)])])
        let track = Track(name: "T", subtitles: [sub], formatOrigin: "dcp_smpte", frameRate: .fps24)
        let xml = String(data: try DCPSMPTEExporter.export([track], options: nil), encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("Color=\"FFFFFF00\""), "expected the segment colour in:\n\(xml)")
    }

    /// A segment whose colour already matches the track default doesn't need
    /// restating — the enclosing <Font> covers it, and repeating it on every run
    /// bloats the file for nothing.
    func testSMPTEExportOmitsRedundantColor() throws {
        let sub = Subtitle(
            startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
            endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
            textBlocks: [TextBlock(segments: [TextSegment(text: "Plain", style: [],
                                                          color: TextColor(hex: "F2F2F2"))])])
        let track = Track(name: "T", subtitles: [sub], formatOrigin: "dcp_smpte", frameRate: .fps24)
        let xml = String(data: try DCPSMPTEExporter.export([track], options: nil), encoding: .utf8) ?? ""
        XCTAssertFalse(xml.contains("<Font Color="), "the track default shouldn't be repeated per run:\n\(xml)")
    }

    func testSMPTEColorSurvivesRoundTrip() throws {
        let imported = try DCPSMPTEImporter.import(Data(smpteWithColor.utf8), options: nil)
        let reexported = try DCPSMPTEExporter.export(imported, options: nil)
        let reimported = try DCPSMPTEImporter.import(reexported, options: nil)
        let seg = try XCTUnwrap(reimported.first?.subtitles.first?.textBlocks.first?.segments.first)
        XCTAssertEqual(seg.color, .yellow)
    }

    // MARK: - InterOp

    private let interopWithColor = """
    <?xml version="1.0" encoding="UTF-8"?>
    <DCSubtitle Version="1.0">
      <SubtitleID>urn:uuid:11111111-2222-3333-4444-555555555555</SubtitleID>
      <MovieTitle>Colour Test</MovieTitle>
      <Language>en</Language>
      <TimeCodeRate>24</TimeCodeRate>
      <Font Id="F1" Color="FFFFFFFF" Size="42" Weight="normal">
        <Subtitle SpotNumber="1" TimeIn="00:00:01:000" TimeOut="00:00:03:000" FadeUpTime="0" FadeDownTime="0">
          <Text VPosition="8.0" HAlign="center" HPosition="0.0" VAlign="bottom"><Font Color="FFFF0000">Red line</Font></Text>
        </Subtitle>
      </Font>
    </DCSubtitle>
    """

    func testInterOpImportsColor() throws {
        let tracks = try DCPInterOpImporter.import(Data(interopWithColor.utf8), options: nil)
        let seg = try XCTUnwrap(tracks.first?.subtitles.first?.textBlocks.first?.segments.first)
        XCTAssertEqual(seg.color, .red)
    }

    func testInterOpColorSurvivesRoundTrip() throws {
        let imported = try DCPInterOpImporter.import(Data(interopWithColor.utf8), options: nil)
        let reexported = try DCPInterOpExporter.export(imported, options: nil)
        let reimported = try DCPInterOpImporter.import(reexported, options: nil)
        let seg = try XCTUnwrap(reimported.first?.subtitles.first?.textBlocks.first?.segments.first)
        XCTAssertEqual(seg.color, .red)
    }

    // MARK: - Placement readout (#50)

    /// The H attribute pair is anchor-relative, so it differs from the
    /// left-origin percentage the editor shows — the conversion lives here.
    func testCentredCueMapsToZeroOffsetFromCentre() {
        let h = DCPHorizontal.attributes(horizontal: .centered, alignment: .center)
        XCTAssertEqual(h.halign, "center")
        XCTAssertEqual(h.hposition, 0, accuracy: 0.001)
    }

    /// Bottom-origin convention: the stored percentage IS the bottom-anchored
    /// DCP Vposition — no complement anywhere.
    func testBottomPercentageExportsVerbatim() {
        let v = DCPVertical.attributes(vertical: .percentage(14))
        XCTAssertEqual(v.valign, "bottom")
        XCTAssertEqual(v.vposition, 14, accuracy: 0.001)
    }

    func testSafeAreaBottomUsesTheBaseOffset() {
        let v = DCPVertical.attributes(vertical: .safeArea(.bottom), baseVPosition: 8)
        XCTAssertEqual(v.valign, "bottom")
        XCTAssertEqual(v.vposition, 8, accuracy: 0.001)
    }
}
