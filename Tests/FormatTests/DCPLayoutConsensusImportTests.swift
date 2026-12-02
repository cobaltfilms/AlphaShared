import XCTest
import AlphaSubCore
import AlphaSubLanguage
@testable import AlphaSubFormats

/// What a DCP import does to the project's layout settings.
///
/// ST 428-7 and CineCanvas both state a position on every `<Text>` — that is
/// the format, not a per-cue authoring decision. Importing it literally marked
/// every cue "custom", so the track defaults described nothing and moving the
/// film's subtitles meant editing every cue. The importers now adopt the layout
/// most cues share as the track's own, and leave custom set only where a cue
/// genuinely departs from it.
final class DCPLayoutConsensusImportTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        LanguageBaliseWiring.install()
    }

    /// Three ordinary cues at Vposition 9 and one raised to 50.
    private let smpte = """
    <?xml version="1.0" encoding="UTF-8"?>
    <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
      <Id>urn:uuid:11111111-2222-3333-4444-555555555555</Id>
      <ContentTitleText>Consensus</ContentTitleText>
      <EditRate>24 1</EditRate>
      <TimeCodeRate>24</TimeCodeRate>
      <SubtitleList>
        <Font ID="F1" Color="FFFFFFFF" Size="42" Weight="normal">
          <Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:03:00">
            <Text Vposition="9.0" Halign="center" Valign="bottom" Hposition="0.0">Une</Text>
          </Subtitle>
          <Subtitle SpotNumber="2" TimeIn="00:00:04:00" TimeOut="00:00:06:00">
            <Text Vposition="9.0" Halign="center" Valign="bottom" Hposition="0.0">Deux</Text>
          </Subtitle>
          <Subtitle SpotNumber="3" TimeIn="00:00:07:00" TimeOut="00:00:09:00">
            <Text Vposition="9.0" Halign="center" Valign="bottom" Hposition="0.0">Trois</Text>
          </Subtitle>
          <Subtitle SpotNumber="4" TimeIn="00:00:10:00" TimeOut="00:00:12:00">
            <Text Vposition="50.0" Halign="center" Valign="bottom" Hposition="0.0">Sur le tiers bas</Text>
          </Subtitle>
        </Font>
      </SubtitleList>
    </SubtitleReel>
    """

    func testTrackAdoptsTheLayoutMostCuesShare() throws {
        let track = try XCTUnwrap(DCPSMPTEImporter.import(Data(smpte.utf8), options: nil).first)
        XCTAssertEqual(track.defaultVerticalPosition, VerticalPosition.percentage(9.0))
        XCTAssertEqual(track.defaultHorizontalPosition, HorizontalPosition.centered)
    }

    func testOrdinaryCuesAreNotCustom() throws {
        let track = try XCTUnwrap(DCPSMPTEImporter.import(Data(smpte.utf8), options: nil).first)
        XCTAssertEqual(track.subtitles.prefix(3).map(\.useCustomPosition), [false, false, false],
                       "a cue sitting where the film sits is not a custom cue")
    }

    func testOnlyTheOutlierIsCustom() throws {
        let track = try XCTUnwrap(DCPSMPTEImporter.import(Data(smpte.utf8), options: nil).first)
        let raised = try XCTUnwrap(track.subtitles.last)
        XCTAssertTrue(raised.useCustomPosition)
        XCTAssertEqual(raised.verticalPosition, VerticalPosition.percentage(50.0))
    }

    /// The point of the whole change: nothing may move. Every cue must still
    /// resolve — and re-export — to the position the file gave it.
    func testEveryCueStillResolvesToItsFilePosition() throws {
        let track = try XCTUnwrap(DCPSMPTEImporter.import(Data(smpte.utf8), options: nil).first)
        XCTAssertEqual(track.subtitles.map { track.effectivePosition(for: $0).vertical },
                       [.percentage(9.0), .percentage(9.0), .percentage(9.0), .percentage(50.0)])
    }

    func testReExportReproducesTheOriginalPositions() throws {
        let tracks = try DCPSMPTEImporter.import(Data(smpte.utf8), options: nil)
        let xml = String(decoding: try DCPSMPTEExporter.export(tracks, options: nil), as: UTF8.self)
        XCTAssertEqual(xml.components(separatedBy: "Vposition=\"9.0\"").count - 1, 3, xml)
        XCTAssertTrue(xml.contains("Vposition=\"50.0\""), xml)
    }

    /// InterOp takes the same route.
    func testInterOpAdoptsTheConsensusToo() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCSubtitle Version="1.0">
          <SubtitleID>urn:uuid:11111111-2222-3333-4444-555555555555</SubtitleID>
          <MovieTitle>Consensus</MovieTitle>
          <Language>fr</Language>
          <TimeCodeRate>24</TimeCodeRate>
          <Font Id="F1" Color="FFFFFFFF" Size="42" Weight="normal">
            <Subtitle SpotNumber="1" TimeIn="00:00:01:000" TimeOut="00:00:03:000" FadeUpTime="0" FadeDownTime="0">
              <Text VPosition="10.0" HAlign="center" HPosition="0.0" VAlign="bottom">Une</Text>
            </Subtitle>
            <Subtitle SpotNumber="2" TimeIn="00:00:04:000" TimeOut="00:00:06:000" FadeUpTime="0" FadeDownTime="0">
              <Text VPosition="10.0" HAlign="center" HPosition="0.0" VAlign="bottom">Deux</Text>
            </Subtitle>
            <Subtitle SpotNumber="3" TimeIn="00:00:07:000" TimeOut="00:00:09:000" FadeUpTime="0" FadeDownTime="0">
              <Text VPosition="80.0" HAlign="center" HPosition="0.0" VAlign="bottom">En haut</Text>
            </Subtitle>
          </Font>
        </DCSubtitle>
        """
        let track = try XCTUnwrap(DCPInterOpImporter.import(Data(xml.utf8), options: nil).first)
        XCTAssertEqual(track.defaultVerticalPosition, VerticalPosition.percentage(10.0))
        XCTAssertEqual(track.subtitles.map(\.useCustomPosition), [false, false, true])
    }
}
