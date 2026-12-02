import XCTest
import AlphaSubCore
import AlphaSubLanguage
@testable import AlphaSubFormats

/// Regression: the DCP importers must recover the frame rate declared in the
/// file. SMPTE 428-7 carries it in <EditRate>/<TimeCodeRate>; InterOp/CineCanvas
/// carries it in <TimeCodeRate>. Both were previously ignored — SMPTE looked it
/// up with elements(forLocalName:uri:nil), which does not match namespaced
/// elements, and InterOp hardcoded 24 fps — so imported tracks silently took the
/// wrong rate.
final class DCPFrameRateImportTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        LanguageBaliseWiring.install()
    }

    private func firstCueRate(_ tracks: [Track]) -> FrameRate? {
        tracks.first?.subtitles.first?.startTime.frameRate
    }

    // MARK: - SMPTE 428-7 (namespaced default namespace on the root)

    /// A real DCP file declares its default namespace on <SubtitleReel>, so the
    /// <EditRate>/<TimeCodeRate> children are namespaced. The rate must still be
    /// detected (the bug: it fell back to the 25 fps default regardless).
    func testSMPTEDetects24FromEditRate() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
        <Id>urn:uuid:00000000-0000-0000-0000-000000000000</Id>
        <ContentTitleText>Test</ContentTitleText>
        <EditRate>24 1</EditRate>
        <TimeCodeRate>24</TimeCodeRate>
        <SubtitleList>
        <Font ID="Font1">
        <Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:02:00">
        <Text>Hello</Text>
        </Subtitle>
        </Font>
        </SubtitleList>
        </SubtitleReel>
        """
        let tracks = try DCPSMPTEImporter.import(xml.data(using: .utf8)!)
        XCTAssertEqual(tracks.first?.frameRate, .fps24)
        XCTAssertEqual(firstCueRate(tracks), .fps24)
    }

    func testSMPTEDetects30FromEditRate() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
        <EditRate>30 1</EditRate>
        <TimeCodeRate>30</TimeCodeRate>
        <SubtitleList>
        <Font ID="Font1">
        <Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:02:00">
        <Text>Hello</Text>
        </Subtitle>
        </Font>
        </SubtitleList>
        </SubtitleReel>
        """
        let tracks = try DCPSMPTEImporter.import(xml.data(using: .utf8)!)
        XCTAssertEqual(tracks.first?.frameRate, .fps30)
    }

    /// A real 25 fps sample (private) must import as 25, not by coincidence of
    /// the old default but because the declared rate is read.
    func testSMPTEDetects25FromSample() throws {
        let url = try PrivateFixtures.requireSample("dcp_xml/sample_C_DCP_EN.xml")
        let tracks = try DCPSMPTEImporter.import(try Data(contentsOf: url))
        XCTAssertEqual(tracks.first?.frameRate, .fps25)
    }

    /// Round-trip through our own exporter (which writes EditRate/TimeCodeRate).
    func testSMPTERoundTripsFrameRate() throws {
        for rate in [FrameRate.fps24, .fps25, .fps30] {
            let track = Track(
                name: "T",
                language: LanguageCode("en"),
                subtitles: [Subtitle(
                    startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: rate),
                    endTime:   Timecode(h: 0, m: 0, s: 2, f: 0, frameRate: rate),
                    textBlocks: [TextBlock(plainText: "Hello")])])
            let data = try DCPSMPTEExporter.export([track], options: ExportOptions(sourceFrameRate: rate))
            let back = try DCPSMPTEImporter.import(data)
            XCTAssertEqual(back.first?.frameRate, rate, "SMPTE round-trip lost \(rate)")
        }
    }

    // MARK: - InterOp / CineCanvas

    func testInterOpDetects25FromTimeCodeRate() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCSubtitle Version="1.1">
        <SubtitleID>test</SubtitleID>
        <MovieTitle>Test</MovieTitle>
        <ReelNumber>1</ReelNumber>
        <Language>EN</Language>
        <TimeCodeRate>25</TimeCodeRate>
        <LoadFont Id="x" URI="x.ttf" />
        <Font Id="x" Color="FFFFFFFF" Size="42">
        <Subtitle SpotNumber="1" TimeIn="00:00:01:000" TimeOut="00:00:02:000">
        <Text VPosition="0.92" HAlign="center">Hello</Text>
        </Subtitle>
        </Font>
        </DCSubtitle>
        """
        let tracks = try DCPInterOpImporter.import(xml.data(using: .utf8)!)
        XCTAssertEqual(tracks.first?.frameRate, .fps25)
        XCTAssertEqual(firstCueRate(tracks), .fps25)
    }

    /// No <TimeCodeRate> present → the 24 fps CineCanvas default still applies.
    func testInterOpFallsBackTo24() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCSubtitle Version="1.1">
        <SubtitleID>test</SubtitleID>
        <MovieTitle>Test</MovieTitle>
        <ReelNumber>1</ReelNumber>
        <Language>EN</Language>
        <LoadFont Id="x" URI="x.ttf" />
        <Font Id="x" Color="FFFFFFFF" Size="42">
        <Subtitle SpotNumber="1" TimeIn="00:00:01:000" TimeOut="00:00:02:000">
        <Text VPosition="0.92" HAlign="center">Hello</Text>
        </Subtitle>
        </Font>
        </DCSubtitle>
        """
        let tracks = try DCPInterOpImporter.import(xml.data(using: .utf8)!)
        XCTAssertEqual(tracks.first?.frameRate, .fps24)
    }

    func testInterOpRoundTripsFrameRate() throws {
        for rate in [FrameRate.fps24, .fps25, .fps30] {
            let track = Track(
                name: "T",
                language: LanguageCode("en"),
                subtitles: [Subtitle(
                    startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: rate),
                    endTime:   Timecode(h: 0, m: 0, s: 2, f: 0, frameRate: rate),
                    textBlocks: [TextBlock(plainText: "Hello")])])
            let data = try DCPInterOpExporter.export([track], options: ExportOptions(sourceFrameRate: rate))
            let back = try DCPInterOpImporter.import(data)
            XCTAssertEqual(back.first?.frameRate, rate, "InterOp round-trip lost \(rate)")
        }
    }
}
