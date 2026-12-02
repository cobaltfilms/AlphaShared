import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPWrite

/// A reel whose source XML declares a non-zero `<StartTime>` (theatrical
/// reels commonly count from 01:00:00:00) imports with the cues kept on that
/// base and the base in `timecodeOffset` — the timeline subtracts it, so the
/// app shows the cues in sync. The package writer must then RE-BASE the cues
/// to zero: it writes `<StartTime>00:00:00:00</StartTime>`, and emitting the
/// raw cue times under it ships every cue an hour late, past the reel's
/// duration — the "Subtitle exceed track duration" QC failure, and
/// "subtitles completely out of sync" in any player.
final class StartTimeRebaseTests: XCTestCase {

    private func hourOneTrack() throws -> Track {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
        <Id>urn:uuid:11111111-1111-1111-1111-111111111111</Id>
        <ContentTitleText>HourOne</ContentTitleText>
        <IssueDate>2026-08-15T00:00:00Z</IssueDate>
        <ReelNumber>1</ReelNumber>
        <Language>en</Language>
        <EditRate>24 1</EditRate>
        <TimeCodeRate>24</TimeCodeRate>
        <StartTime>01:00:00:00</StartTime>
        <LoadFont ID="FontID">urn:uuid:22222222-2222-2222-2222-222222222222</LoadFont>
        <SubtitleList>
        <Font ID="FontID" Color="FFF2F2F2" Weight="normal" Size="40" Effect="border" EffectColor="FF000000" EffectSize="1.50" AspectAdjust="1.00">
            <Subtitle SpotNumber="1" TimeIn="01:00:10:00" TimeOut="01:00:12:00">
            <Text Vposition="8.0" Halign="center" Direction="ltr" Valign="bottom" Hposition="0.0">Ten seconds in</Text>
              </Subtitle>
        </Font>
        </SubtitleList>
        </SubtitleReel>
        """
        let tracks = try DCPSMPTEImporter.import(Data(xml.utf8), options: nil)
        return try XCTUnwrap(tracks.first)
    }

    func testImportKeepsCueOnStartTimeBaseWithOffset() throws {
        let track = try hourOneTrack()
        XCTAssertEqual(track.timecodeOffset?.totalFrames, 86400, "01:00:00:00 at 24 fps")
        XCTAssertEqual(track.subtitles.first?.startTime.totalFrames, 86640, "01:00:10:00 at 24 fps")
    }

    func testRebaseMovesCuesToZeroAndClearsOffset() throws {
        let track = try hourOneTrack()
        let rebased = DCPPackageWriter.rebasedForExport(track)
        XCTAssertNil(rebased.timecodeOffset)
        XCTAssertEqual(rebased.subtitles.first?.startTime.totalFrames, 240, "10 s at 24 fps")
        XCTAssertEqual(rebased.subtitles.first?.endTime.totalFrames, 288, "12 s at 24 fps")
    }

    func testRebaseIsANoOpForZeroBasedTracks() throws {
        var track = Track(name: "FR", language: "fr")
        track.subtitles = [Subtitle(startTime: Timecode(totalFrames: 240, frameRate: .fps24),
                                    endTime: Timecode(totalFrames: 288, frameRate: .fps24),
                                    textBlocks: [TextBlock(plainText: "Bonjour")])]
        let rebased = DCPPackageWriter.rebasedForExport(track)
        XCTAssertEqual(rebased.subtitles.first?.startTime.totalFrames, 240)
        XCTAssertNil(rebased.timecodeOffset)
    }

    /// The exact pair the writer runs: rebase, then emit. The emitted TimeIn
    /// must be the cue's reel-local position, not its position on the source
    /// reel's declared base.
    func testExportedXMLCarriesRebasedTimes() throws {
        let track = try hourOneTrack()
        var opts = ExportOptions()
        opts.sourceFrameRate = .fps24
        let data = try DCPSMPTEExporter.export([DCPPackageWriter.rebasedForExport(track)],
                                               options: opts)
        let xml = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(xml.contains(#"TimeIn="00:00:10:00""#), xml)
        XCTAssertTrue(xml.contains("<StartTime>00:00:00:00</StartTime>"), xml)
    }
}
