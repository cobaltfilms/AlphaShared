import XCTest
@testable import AlphaSubCore
@testable import AlphaSubFormats

/// Regression tests for subtitle-position import across formats.
///
/// Root causes covered (the "DLP import is broken" bug wave, 2026-07):
/// 1. DLP InterOp / DCP SMPTE: `<Text>` wrapped in a `<Font>` inside
///    `<Subtitle>` (the standard whole-cue-italics structure) imported with no
///    text and no position at all — the importers only looked at direct
///    children of `<Subtitle>`.
/// 2. `Hposition`/`HPosition` is measured from the `Halign` anchor, not always
///    from the screen centre — left/right-anchored cues were mis-placed.
/// 3. DCP SMPTE `<StartTime>` (hour-based theatrical reels) was ignored, so
///    every cue sat an hour off the right edge of the timeline.
/// 4. Several importers (SRT, ASS, FCPXML, TTML, WebVTT, STL) parsed a
///    placement but left `useCustomPosition` false (or too narrow), so
///    `effectivePosition()` silently replaced it with the track default.
final class PositionImportRegressionTests: XCTestCase {

    // MARK: - DLP InterOp

    func testInterOpDirectTextPositions() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCSubtitle Version="1.0">
        <SubtitleID>c6b6f896-5a2e-4fc1-aad9-9518e3fbe0e6</SubtitleID>
        <MovieTitle>Probe</MovieTitle>
        <ReelNumber>1</ReelNumber>
        <Language>fr</Language>
        <Font Id="theFont" Color="FFFFFFFF" Size="42">
        <Subtitle SpotNumber="1" TimeIn="00:00:05:000" TimeOut="00:00:07:120">
          <Text HAlign="center" HPosition="0.0" VAlign="bottom" VPosition="10.0">Bottom centre</Text>
        </Subtitle>
        <Subtitle SpotNumber="2" TimeIn="00:00:08:000" TimeOut="00:00:10:000">
          <Text HAlign="left" HPosition="10.0" VAlign="top" VPosition="20.0">Top left</Text>
        </Subtitle>
        </Font>
        </DCSubtitle>
        """
        let tracks = try DCPInterOpImporter.import(Data(xml.utf8), options: nil)
        let subs = try XCTUnwrap(tracks.first?.subtitles)
        XCTAssertEqual(subs.count, 2)

        // Bottom cue at 10 % up from the bottom — the model's own convention.
        XCTAssertEqual(subs[0].verticalPosition, .percentage(10))
        XCTAssertEqual(subs[0].horizontalPosition, .centered)
        // The cue resolves to its imported position whether that came from the
        // cue itself or from the track default it set (see LayoutConsensus).
        let track = try XCTUnwrap(tracks.first)
        XCTAssertEqual(track.effectivePosition(for: subs[0]).vertical, .percentage(10))
        XCTAssertEqual(track.effectivePosition(for: subs[0]).horizontal, .centered)

        // HPosition is measured from the HAlign anchor: left + 10 → 10 % from
        // the LEFT edge (not 60 % as the old centre-relative math produced).
        // VAlign top + VPosition 20 → 20 % down from the top → 80 from bottom.
        XCTAssertEqual(subs[1].verticalPosition, .percentage(80))
        XCTAssertEqual(subs[1].horizontalPosition, .percentage(10))
        XCTAssertEqual(subs[1].alignment, .left)
        XCTAssertTrue(subs[1].useCustomPosition)
    }

    /// Whole-cue italics: `<Subtitle><Font Italic="yes"><Text …>` — the text,
    /// its style AND its position must all survive.
    func testInterOpFontWrappedText() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCSubtitle Version="1.0">
        <SubtitleID>c6b6f896-5a2e-4fc1-aad9-9518e3fbe0e6</SubtitleID>
        <MovieTitle>Probe</MovieTitle>
        <ReelNumber>1</ReelNumber>
        <Language>fr</Language>
        <Font Id="theFont" Color="FFFFFFFF" Size="42">
        <Subtitle SpotNumber="1" TimeIn="00:00:05:000" TimeOut="00:00:07:120">
          <Font Italic="yes">
            <Text HAlign="center" HPosition="0.0" VAlign="top" VPosition="15.0">Wrapped italic top</Text>
          </Font>
        </Subtitle>
        </Font>
        </DCSubtitle>
        """
        let tracks = try DCPInterOpImporter.import(Data(xml.utf8), options: nil)
        let sub = try XCTUnwrap(tracks.first?.subtitles.first)
        XCTAssertEqual(sub.textBlocks.count, 1, "Font-wrapped <Text> must still import")
        XCTAssertEqual(sub.plainText, "Wrapped italic top")
        XCTAssertTrue(sub.textBlocks[0].segments.allSatisfy { $0.style.contains(.italic) },
                      "style of the wrapping <Font> must be inherited")
        XCTAssertEqual(sub.verticalPosition, .percentage(85))
        XCTAssertEqual(try XCTUnwrap(tracks.first).effectivePosition(for: sub).vertical,
                       .percentage(85))
    }

    // MARK: - DCP SMPTE

    func testSMPTEFontWrappedText() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
        <Id>urn:uuid:4b835baf-b0aa-4318-aa35-236eaa0e433f</Id>
        <ContentTitleText>Probe</ContentTitleText>
        <ReelNumber>1</ReelNumber>
        <Language>EN</Language>
        <EditRate>25 1</EditRate>
        <TimeCodeRate>25</TimeCodeRate>
        <StartTime>00:00:00:00</StartTime>
        <SubtitleList>
        <Font ID="FontID" Color="FFF2F2F2" Size="40">
        <Subtitle SpotNumber="1" TimeIn="00:00:05:00" TimeOut="00:00:07:00">
        <Font Italic="yes">
        <Text Vposition="14.0" Halign="center" Valign="bottom" Hposition="0.0">Wrapped italic</Text>
        </Font>
        </Subtitle>
        </Font>
        </SubtitleList>
        </SubtitleReel>
        """
        let tracks = try DCPSMPTEImporter.import(Data(xml.utf8), options: nil)
        let sub = try XCTUnwrap(tracks.first?.subtitles.first)
        XCTAssertEqual(sub.plainText, "Wrapped italic")
        XCTAssertTrue(sub.textBlocks[0].segments.allSatisfy { $0.style.contains(.italic) })
        XCTAssertEqual(sub.verticalPosition, .percentage(14))
        XCTAssertEqual(try XCTUnwrap(tracks.first).effectivePosition(for: sub).vertical,
                       .percentage(14))
    }

    /// Hour-based theatrical reel: <StartTime>01:00:00:00</StartTime> must land
    /// in the track's timecode offset so the timeline/preview can subtract it.
    func testSMPTEStartTimeBecomesTrackOffset() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
        <Id>urn:uuid:4b835baf-b0aa-4318-aa35-236eaa0e433f</Id>
        <ContentTitleText>Probe</ContentTitleText>
        <ReelNumber>1</ReelNumber>
        <Language>EN</Language>
        <EditRate>24 1</EditRate>
        <TimeCodeRate>24</TimeCodeRate>
        <StartTime>01:00:00:00</StartTime>
        <SubtitleList>
        <Font ID="FontID" Color="FFF2F2F2" Size="40">
        <Subtitle SpotNumber="1" TimeIn="01:00:13:20" TimeOut="01:00:16:05">
        <Text Vposition="8.0" Halign="center" Valign="bottom" Hposition="0.0">Hour one</Text>
        </Subtitle>
        </Font>
        </SubtitleList>
        </SubtitleReel>
        """
        let tracks = try DCPSMPTEImporter.import(Data(xml.utf8), options: nil)
        let track = try XCTUnwrap(tracks.first)
        XCTAssertEqual(track.timecodeOffset?.seconds ?? 0, 3600, accuracy: 0.001)
        XCTAssertEqual(track.metadata["dcp_start_time"], "01:00:00:00")

        // …but the exporter never writes a non-zero origin back out: not every
        // player/server honours <StartTime>, and those that do subtract it from
        // every TimeIn. The cue timecodes stay absolute; the reel starts at zero.
        let data = try DCPSMPTEExporter.export([track], options: nil)
        let out = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(out.contains("<StartTime>00:00:00:00</StartTime>"))
        XCTAssertTrue(out.contains("TimeIn=\"01:00:13:20\""))
    }

    /// An offset applied to a track shifts the cue timecodes only — it must not
    /// reappear as a non-zero reel origin in the exported XML.
    func testSMPTEStartTimeStaysZeroAfterTrackOffset() throws {
        let track = Track(
            name: "Offset",
            language: LanguageCode("en"),
            subtitles: [Subtitle(
                startTime: Timecode(h: 0, m: 0, s: 10, f: 0, frameRate: .fps24),
                endTime: Timecode(h: 0, m: 0, s: 12, f: 0, frameRate: .fps24),
                textBlocks: [TextBlock(segments: [TextSegment(text: "Shifted")])]
            )],
            frameRate: .fps24
        ).offsetAll(by: Timecode(h: 0, m: 0, s: 5, f: 0, frameRate: .fps24))

        XCTAssertEqual(track.timecodeOffset?.seconds ?? 0, 5, accuracy: 0.001)

        let out = String(decoding: try DCPSMPTEExporter.export([track], options: nil), as: UTF8.self)
        XCTAssertTrue(out.contains("<StartTime>00:00:00:00</StartTime>"))
        XCTAssertTrue(out.contains("TimeIn=\"00:00:15:00\""))
    }

    func testSMPTESamplePositionsStayCustomBottom() throws {
        // A real delivered subtitle XML: a private sample, skipped without it.
        let url = try PrivateFixtures.requireSample("dcp_xml/sample_A_DCP.xml")
        let data = try Data(contentsOf: url)
        let tracks = try DCPSMPTEImporter.import(data, options: nil)
        let track = try XCTUnwrap(tracks.first)
        XCTAssertNil(track.timecodeOffset, "zero StartTime must not create an offset")
        let sub = try XCTUnwrap(track.subtitles.first)
        XCTAssertEqual(sub.verticalPosition, .percentage(8))
        XCTAssertEqual(sub.horizontalPosition, .centered)
    }

    // MARK: - DCPHorizontal anchor semantics

    func testDCPHorizontalAnchorRoundTrip() {
        // (horizontal, alignment) → attributes → placement must be stable.
        let cases: [(HorizontalPosition, TextAlignment)] = [
            (.centered, .center),
            (.leftAligned, .left),
            (.rightAligned, .right),
            (.percentage(10), .left),
            (.percentage(90), .right),
            (.percentage(60), .center),
        ]
        for (h, a) in cases {
            let attrs = DCPHorizontal.attributes(horizontal: h, alignment: a)
            let back = DCPHorizontal.placement(halign: attrs.halign, hposition: attrs.hposition)
            XCTAssertEqual(back.0, h, "round-trip of \(h)/\(a)")
            XCTAssertEqual(back.1, a, "round-trip of \(h)/\(a)")
        }
        // Right-anchored: HPosition is measured from the RIGHT edge, positive
        // moving left. right + 10 → 90 % left-origin.
        let right = DCPHorizontal.placement(halign: "right", hposition: 10)
        XCTAssertEqual(right.0, .percentage(90))
        XCTAssertEqual(right.1, .right)
    }

    // MARK: - useCustomPosition flag across formats

    func testSRTAnTagSetsUseCustomPosition() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:03,000
        {\\an8}Top title

        2
        00:00:04,000 --> 00:00:06,000
        Normal bottom cue
        """
        let tracks = try SRTImporter.import(Data(srt.utf8), options: nil)
        let subs = try XCTUnwrap(tracks.first?.subtitles)
        XCTAssertEqual(subs.count, 2)
        XCTAssertTrue(subs[0].useCustomPosition, "{\\an8} placement must not be discarded by effectivePosition()")
        XCTAssertEqual(subs[0].verticalPosition, .safeArea(.top))
        XCTAssertFalse(subs[1].useCustomPosition)
    }

    func testVTTCueSettingsOnTimingLine() throws {
        let vtt = """
        WEBVTT

        1
        00:00:01.000 --> 00:00:03.000 align:left position:10% line:20%
        Top-left cue

        2
        00:00:04.000 --> 00:00:06.000
        Default cue
        """
        let tracks = try WebVTTImporter.import(Data(vtt.utf8), options: nil)
        let subs = try XCTUnwrap(tracks.first?.subtitles)
        XCTAssertEqual(subs.count, 2)
        // WebVTT line:20% counts down from the top → 80 up from the bottom.
        XCTAssertEqual(subs[0].verticalPosition, .percentage(80))
        XCTAssertEqual(subs[0].horizontalPosition, .percentage(10))
        XCTAssertEqual(subs[0].alignment, .left)
        XCTAssertTrue(subs[0].useCustomPosition)
        XCTAssertFalse(subs[1].useCustomPosition)
    }

    /// Our own exporter's canonical default cue settings must import back as
    /// the non-custom default (no flag churn on round-trip).
    func testVTTDefaultRoundTripStaysDefault() throws {
        let vtt = """
        WEBVTT

        1
        00:00:01.000 --> 00:00:03.000 align:center position:50%,center line:94.0%
        Default cue
        """
        let tracks = try WebVTTImporter.import(Data(vtt.utf8), options: nil)
        let sub = try XCTUnwrap(tracks.first?.subtitles.first)
        XCTAssertEqual(sub.verticalPosition, .safeArea(.bottom))
        XCTAssertEqual(sub.horizontalPosition, .centered)
        XCTAssertFalse(sub.useCustomPosition)
    }
}
