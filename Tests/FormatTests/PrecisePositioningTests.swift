import XCTest
import AlphaSubCore
import AlphaSubLanguage
@testable import AlphaSubFormats

/// Tests for precise per-subtitle H/V positioning as a percentage of the
/// active pixel area, exported in conformance with the relevant standards.
final class PrecisePositioningTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        LanguageBaliseWiring.install()
    }

    private func makeTrack(vertical: VerticalPosition = .safeArea(.bottom),
                           horizontal: HorizontalPosition = .centered,
                           alignment: TextAlignment = .center,
                           useCustom: Bool = true) -> Track {
        let sub = Subtitle(
            startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
            endTime:   Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
            textBlocks: [TextBlock(plainText: "Hello")],
            verticalPosition: vertical,
            horizontalPosition: horizontal,
            alignment: alignment,
            useCustomPosition: useCustom
        )
        return Track(
            name: "Test",
            language: LanguageCode("en"),
            subtitles: [sub],
            formatOrigin: "test",
            metadata: [:]
        )
    }

    // MARK: - DCP SMPTE ST 428-7

    /// Our model: 0 = bottom, 100 = top — the same convention as SMPTE
    /// Vposition with Valign="bottom" (1 = bottom, 100 = top), so the
    /// percentage exports verbatim (clamped to [1, 100]).
    func testSMPTEVpositionMatchesBottomOrigin() throws {
        // pct = 100 (top of screen) → SMPTE Vposition = 100.0
        let trackTop = makeTrack(vertical: .percentage(100.0))
        let xmlTop = try DCPSMPTEExporter.export([trackTop], options: ExportOptions()).xmlString()
        XCTAssertTrue(xmlTop.contains("Vposition=\"100.0\""), "Vposition at top must be 100.0, got:\n\(xmlTop)")

        // pct = 0 (bottom) → SMPTE Vposition = 1.0 (clamped minimum)
        let trackBottom = makeTrack(vertical: .percentage(0.0))
        let xmlBottom = try DCPSMPTEExporter.export([trackBottom], options: ExportOptions()).xmlString()
        XCTAssertTrue(xmlBottom.contains("Vposition=\"1.0\""), "Vposition at bottom must clamp to 1.0, got:\n\(xmlBottom)")
    }

    /// SMPTE Hposition is measured from the Halign ANCHOR, not always from the
    /// centre: from the screen centre for Halign="center" (positive = right),
    /// from the LEFT edge for Halign="left" (positive = right), and from the
    /// RIGHT edge for Halign="right" (positive = left). A centred cue is
    /// Halign="center" Hposition="0.0" (matching real DCP samples); a cue at
    /// the left edge is Halign="left" Hposition="0.0" — NOT "-50.0", which a
    /// compliant renderer would push half off-screen.
    func testSMPTEHpositionIsAnchorRelative() throws {
        // Centred must be 0.0 (the case that was wrongly emitting the left edge).
        let trackCentre = makeTrack(horizontal: .centered, alignment: .center)
        let xmlCentre = try DCPSMPTEExporter.export([trackCentre], options: ExportOptions()).xmlString()
        XCTAssertTrue(xmlCentre.contains("Hposition=\"0.0\""), "centred must be 0.0, got:\n\(xmlCentre)")
        XCTAssertTrue(xmlCentre.contains("Halign=\"center\""), "Halign must be 'center', got:\n\(xmlCentre)")

        // Left edge (0 %) → 0.0 from the left anchor.
        let trackLeft = makeTrack(horizontal: .percentage(0.0), alignment: .left)
        let xmlLeft = try DCPSMPTEExporter.export([trackLeft], options: ExportOptions()).xmlString()
        XCTAssertTrue(xmlLeft.contains("Hposition=\"0.0\""), "left edge must be 0.0 from the left anchor, got:\n\(xmlLeft)")
        XCTAssertTrue(xmlLeft.contains("Halign=\"left\""), "Halign must be 'left', got:\n\(xmlLeft)")

        // 10 % in from the left edge → 10.0 from the left anchor.
        let trackLeftInset = makeTrack(horizontal: .percentage(10.0), alignment: .left)
        let xmlLeftInset = try DCPSMPTEExporter.export([trackLeftInset], options: ExportOptions()).xmlString()
        XCTAssertTrue(xmlLeftInset.contains("Hposition=\"10.0\""), "10 % from left must be 10.0, got:\n\(xmlLeftInset)")

        // Right edge (100 %) → 0.0 from the right anchor.
        let trackRight = makeTrack(horizontal: .percentage(100.0), alignment: .right)
        let xmlRight = try DCPSMPTEExporter.export([trackRight], options: ExportOptions()).xmlString()
        XCTAssertTrue(xmlRight.contains("Hposition=\"0.0\""), "right edge must be 0.0 from the right anchor, got:\n\(xmlRight)")
        XCTAssertTrue(xmlRight.contains("Halign=\"right\""), "Halign must be 'right', got:\n\(xmlRight)")
    }

    /// Regression for the reported bug: a real centred SMPTE cue
    /// (Halign="center" Hposition="0.0") must import as `.centered`, NOT
    /// `.percentage(0)` (the left edge).
    func testSMPTECentredCueImportsCentred() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
        <SubtitleList>
        <Font ID="F1">
        <Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:02:00">
        <Text Vposition="8.0" Halign="center" Direction="ltr" Valign="bottom" Hposition="0.0">Bonjour</Text>
        </Subtitle>
        </Font>
        </SubtitleList>
        </SubtitleReel>
        """
        let tracks = try DCPSMPTEImporter.import(xml.data(using: .utf8)!)
        XCTAssertEqual(tracks.first?.subtitles.first?.horizontalPosition, .centered)
        XCTAssertEqual(tracks.first?.subtitles.first?.alignment, .center)
    }

    /// Multi-line custom-positioned cues must stack lines upward by `lineHeight`,
    /// just like regular bottom-anchored cues. The stored percentage is the
    /// BASELINE (bottom-most) line; earlier blocks sit higher.
    /// Reproduces the reported bug: a two-line cue at V:8 (default line height 7)
    /// used to emit both lines at Vposition="8.0"; it must emit the top line at
    /// 15.0 (= 8 + 7) and the bottom line at 8.0.
    func testSMPTEMultiLineCustomPositionStacksUpward() throws {
        let topBlock = TextBlock(plainText: "Ville Côtière de Saint-Aubé")
        let bottomBlock = TextBlock(plainText: "Norvège")
        let sub = Subtitle(
            startTime: Timecode(h: 0, m: 2, s: 29, f: 9, frameRate: .fps24),
            endTime:   Timecode(h: 0, m: 2, s: 31, f: 19, frameRate: .fps24),
            textBlocks: [topBlock, bottomBlock],
            verticalPosition: .percentage(8.0),
            horizontalPosition: .percentage(18.0),
            alignment: .left,
            useCustomPosition: true
        )
        let track = Track(name: "Test", language: LanguageCode("fr"),
                          subtitles: [sub], formatOrigin: "test", metadata: [:])
        let xml = try DCPSMPTEExporter.export([track], options: ExportOptions()).xmlString()
        // V:8 → SMPTE baseline 8.0; top line = 8.0 + 7.0 = 15.0.
        XCTAssertTrue(xml.contains("Vposition=\"15.0\""), "top line must stack above baseline, got:\n\(xml)")
        XCTAssertTrue(xml.contains("Vposition=\"8.0\""), "bottom line must be at baseline, got:\n\(xml)")
        // Verify the lines are emitted in order with their own text.
        XCTAssertTrue(xml.contains(">Ville Côtière de Saint-Aubé</Text>"))
        XCTAssertTrue(xml.contains(">Norvège</Text>"))
    }

    /// DCP SMPTE round-trip: SMPTE 14.0 → .percentage(14.0) → SMPTE 14.0.
    func testSMPTEVpositionRoundTrip() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
        <Id>urn:uuid:test</Id>
        <Language>en</Language>
        <EditRate>24 1</EditRate>
        <TimeCodeRate>24</TimeCodeRate>
        <StartTime>00:00:00:00</StartTime>
        <SubtitleList>
        <Font Color="FFF2F2F2" Effect="border" EffectColor="FF000000" ID="F" Size="42" Weight="normal" AspectAdjust="1.00">
        <Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:02:00" FadeUpTime="00:00:00:00" FadeDownTime="00:00:00:00">
        <Text Vposition="14.0" Halign="center" Direction="ltr" Valign="bottom" Hposition="0.0">Hi</Text>
        </Subtitle>
        </Font>
        </SubtitleList>
        </SubtitleReel>
        """
        let tracks = try DCPSMPTEImporter.import(xml.data(using: .utf8)!)
        let sub = tracks[0].subtitles[0]
        // SMPTE 14.0 (Valign=bottom) → our pct = 14 (same bottom-origin convention)
        XCTAssertEqual(sub.verticalPosition, .percentage(14.0))

        // Re-export and verify we get Vposition=14.0 back
        let exported = try DCPSMPTEExporter.export(tracks).xmlString()
        XCTAssertTrue(exported.contains("Vposition=\"14.0\""), "Round-trip should preserve Vposition=14.0, got:\n\(exported)")
    }

    /// When a cue has no custom position (useCustomPosition=false) and the
    /// track has a default vertical position of `.percentage(8)` (the house
    /// default — 8 % up from the bottom), the SMPTE exporter must derive its
    /// base V position from the track default. With no `opts.vPosition`
    /// override, baseVPosition = 8.0, so a single-line cue writes
    /// `Vposition="8.0"` and a two-line cue stacks the top line at 8 +
    /// lineHeight. Reproduces the fallback added with the DCP Subtitle
    /// Settings sheet.
    func testSMPTETrackDefaultVPositionFlowsToBaseV() throws {
        let sub = Subtitle(
            startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
            endTime:   Timecode(h: 0, m: 0, s: 2, f: 0, frameRate: .fps24),
            textBlocks: [TextBlock(plainText: "Hello"),
                         TextBlock(plainText: "World")],
            // No custom position — the track default applies.
            useCustomPosition: false
        )
        var track = Track(name: "Test", language: LanguageCode("en"),
                           subtitles: [sub], formatOrigin: "test", metadata: [:])
        // Track default: 8 % up from bottom → baseVPosition = 8.0.
        track.defaultVerticalPosition = .percentage(8.0)
        // No opts.vPosition — the exporter must fall back to the track default.
        let xml = try DCPSMPTEExporter.export([track], options: ExportOptions()).xmlString()
        // Single cue, two lines: bottom line at 8.0, top line at 8 + lineHeight (default 7) = 15.0.
        XCTAssertTrue(xml.contains("Vposition=\"8.0\""), "baseline line must use track default, got:\n\(xml)")
        XCTAssertTrue(xml.contains("Vposition=\"15.0\""), "top line must stack above baseline, got:\n\(xml)")
    }

    /// The DCP Subtitle Settings sheet stores `dcp_font_aspect` in track
    /// metadata. The SMPTE exporter already read it; the InterOp exporter was
    /// previously hardcoded to "1.00" and must now honour the metadata too.
    func testInterOpAspectAdjustReadsTrackMetadata() throws {
        let sub = Subtitle(
            startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
            endTime:   Timecode(h: 0, m: 0, s: 2, f: 0, frameRate: .fps24),
            textBlocks: [TextBlock(plainText: "Hi")]
        )
        let track = Track(name: "Test", language: LanguageCode("en"),
                          subtitles: [sub], formatOrigin: "test",
                          metadata: ["dcp_font_aspect": "1.10"])
        let xml = try DCPInterOpExporter.export([track]).xmlString()
        XCTAssertTrue(xml.contains("AspectAdjust=\"1.10\""),
                      "InterOp AspectAdjust must read track metadata, got:\n\(xml)")
    }

    // MARK: - DLP InterOp CineCanvas

    /// InterOp VPosition (validated against an EasyDCP-accepted sample):
    /// PERCENT measured from the VAlign anchor — VPosition="8.0"
    /// VAlign="bottom" is 8 % above the bottom edge, NOT a 0–1 fraction.
    /// Our model is 0 = bottom … 100 = top — the same convention, so the
    /// percentage exports verbatim.
    func testInterOpVpositionIsPercentFromBottomAnchor() throws {
        let trackHigh = makeTrack(vertical: .percentage(90.0))   // near top
        let xmlHigh = try DCPInterOpExporter.export([trackHigh]).xmlString()
        XCTAssertTrue(xmlHigh.contains("VPosition=\"90.0\"") && xmlHigh.contains("VAlign=\"bottom\""),
            "90 % up from bottom exports as VPosition 90.0, got:\n\(xmlHigh)")

        let trackLow = makeTrack(vertical: .percentage(8.0))    // near bottom
        let xmlLow = try DCPInterOpExporter.export([trackLow]).xmlString()
        XCTAssertTrue(xmlLow.contains("VPosition=\"8.0\""),
            "8 % up from bottom = the standard 8 % above bottom, got:\n\(xmlLow)")
    }

    /// InterOp HPosition: percent offset from the HAlign anchor
    /// (0.0 = centered for HAlign="center"), like the accepted sample.
    func testInterOpHpositionIsPercentOffsetFromCenter() throws {
        let centered = makeTrack(horizontal: .centered)
        let xmlC = try DCPInterOpExporter.export([centered]).xmlString()
        XCTAssertTrue(xmlC.contains("HPosition=\"0.0\""), "centered must be 0.0, got:\n\(xmlC)")

        let offset = makeTrack(horizontal: .percentage(60.0))    // 10 % right of center
        let xmlO = try DCPInterOpExporter.export([offset]).xmlString()
        XCTAssertTrue(xmlO.contains("HPosition=\"10.0\""), "60 % → +10 offset, got:\n\(xmlO)")
    }

    /// Multi-line custom-positioned InterOp cues must stack lines upward by
    /// `lineHeight`, matching the regular bottom-anchored behaviour. The stored
    /// percentage is the BASELINE (bottom-most) line; earlier blocks sit higher.
    func testInterOpMultiLineCustomPositionStacksUpward() throws {
        let sub = Subtitle(
            startTime: Timecode(h: 0, m: 2, s: 29, f: 9, frameRate: .fps24),
            endTime:   Timecode(h: 0, m: 2, s: 31, f: 19, frameRate: .fps24),
            textBlocks: [TextBlock(plainText: "Ville Côtière de Saint-Aubé"),
                         TextBlock(plainText: "Norvège")],
            verticalPosition: .percentage(8.0),
            horizontalPosition: .percentage(18.0),
            alignment: .left,
            useCustomPosition: true
        )
        let track = Track(name: "Test", language: LanguageCode("fr"),
                          subtitles: [sub], formatOrigin: "test", metadata: [:])
        let xml = try DCPInterOpExporter.export([track]).xmlString()
        // V:8 → InterOp baseline 8.0; top line = 8.0 + 7.0 = 15.0.
        XCTAssertTrue(xml.contains("VPosition=\"15.0\""), "top line must stack above baseline, got:\n\(xml)")
        XCTAssertTrue(xml.contains("VPosition=\"8.0\""), "bottom line must be at baseline, got:\n\(xml)")
        XCTAssertTrue(xml.contains(">Ville Côtière de Saint-Aubé</Text>"))
        XCTAssertTrue(xml.contains(">Norvège</Text>"))
    }

    /// InterOp round-trip with the real percent/anchor conventions and
    /// tick-based timecodes (1 tick = 4 ms).
    func testInterOpPositionAndTickRoundTrip() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCSubtitle Version="1.1">
        <SubtitleID>test</SubtitleID>
        <MovieTitle>Test</MovieTitle>
        <ReelNumber>1</ReelNumber>
        <Language>EN</Language>
        <LoadFont Id="F" URI="f.ttf"></LoadFont>
        <Font Id="F" Color="FFF2F2F2" Weight="normal" Size="42" AspectAdjust="1.00">
        <Subtitle SpotNumber="1" TimeIn="00:00:01:125" TimeOut="00:00:02:000" FadeUpTime="0" FadeDownTime="0">
        <Text VPosition="20.0" HAlign="left" Direction="horizontal" HPosition="10.0" VAlign="bottom">Hi</Text>
        </Subtitle>
        </Font>
        </DCSubtitle>
        """
        let tracks = try DCPInterOpImporter.import(xml.data(using: .utf8)!)
        let sub = tracks[0].subtitles[0]
        // 125 ticks = 0.5 s → TimeIn 1.5 s
        XCTAssertEqual(sub.startTime.seconds, 1.5, accuracy: 0.005)
        XCTAssertEqual(sub.endTime.seconds, 2.0, accuracy: 0.005)
        // VPosition 20 above bottom → our 20 from bottom (same convention);
        // HPosition is measured from the HAlign anchor: left + 10 → 10 % from
        // the LEFT edge.
        XCTAssertEqual(sub.verticalPosition, .percentage(20.0))
        XCTAssertEqual(sub.horizontalPosition, .percentage(10.0))
        XCTAssertEqual(sub.alignment, .left)
        // The only cue in the file IS the file's layout, so it resolves through
        // the track default rather than being flagged custom — and the
        // re-export below proves the numbers survive that route intact.
        let resolved = tracks[0].effectivePosition(for: sub)
        XCTAssertEqual(resolved.vertical, .percentage(20.0))
        XCTAssertEqual(resolved.horizontal, .percentage(10.0))
        XCTAssertEqual(resolved.alignment, .left)

        // Re-export preserves the file's values.
        let exported = try DCPInterOpExporter.export(tracks).xmlString()
        XCTAssertTrue(exported.contains("VPosition=\"20.0\""), "got:\n\(exported)")
        XCTAssertTrue(exported.contains("HPosition=\"10.0\""), "got:\n\(exported)")
        XCTAssertTrue(exported.contains("TimeIn=\"00:00:01:125\""),
            "1.5 s must re-emit as 125 ticks, got:\n\(exported)")
    }

    /// Regression for the reported bug: a centred InterOp cue
    /// (HAlign="center" HPosition="0") must import as `.centered`, not the left
    /// edge.
    func testInterOpCentredCueImportsCentred() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCSubtitle Version="1.1">
        <SubtitleID>test</SubtitleID>
        <MovieTitle>Test</MovieTitle>
        <ReelNumber>1</ReelNumber>
        <Language>EN</Language>
        <Font Id="F" Color="FFF2F2F2" Size="42">
        <Subtitle SpotNumber="1" TimeIn="00:00:01:000" TimeOut="00:00:02:000">
        <Text VPosition="8.0" HAlign="center" Direction="horizontal" HPosition="0.0" VAlign="bottom">Bonjour</Text>
        </Subtitle>
        </Font>
        </DCSubtitle>
        """
        let tracks = try DCPInterOpImporter.import(xml.data(using: .utf8)!)
        XCTAssertEqual(tracks.first?.subtitles.first?.horizontalPosition, .centered)
        XCTAssertEqual(tracks.first?.subtitles.first?.alignment, .center)
    }

    // MARK: - TTML

    /// TTML should emit a per-cue custom region with `tts:origin` for percentage positioning.
    func testTTMLEmitsCustomRegionForPercentagePosition() throws {
        let track = makeTrack(
            vertical: .percentage(30.0),
            horizontal: .percentage(40.0),
            alignment: .left
        )
        let xml = try TTMLExporter.export([track]).xmlString()

        // Model 30 % up from the bottom → TTML origin y 70 % down from the top.
        XCTAssertTrue(xml.contains("tts:origin=\"40.0% 70.0%\""),
                      "Expected tts:origin for percentage position, got:\n\(xml)")
        XCTAssertTrue(xml.contains("tts:textAlign=\"left\""),
                      "Expected tts:textAlign left for left alignment, got:\n\(xml)")
        XCTAssertTrue(xml.contains("region=\"custom1\""),
                      "Expected <p> to reference custom1 region, got:\n\(xml)")
    }

    /// TTML should deduplicate identical origin+align regions across cues.
    func testTTMLDeduplicatesIdenticalRegions() throws {
        let s1 = Subtitle(
            startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
            endTime:   Timecode(h: 0, m: 0, s: 2, f: 0, frameRate: .fps24),
            textBlocks: [TextBlock(plainText: "A")],
            verticalPosition: .percentage(30.0),
            horizontalPosition: .percentage(40.0),
            alignment: .left,
            useCustomPosition: true
        )
        let s2 = Subtitle(
            startTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
            endTime:   Timecode(h: 0, m: 0, s: 4, f: 0, frameRate: .fps24),
            textBlocks: [TextBlock(plainText: "B")],
            verticalPosition: .percentage(30.0),
            horizontalPosition: .percentage(40.0),
            alignment: .left,
            useCustomPosition: true
        )
        let track = Track(name: "Test", language: LanguageCode("en"),
                          subtitles: [s1, s2], formatOrigin: "test", metadata: [:])
        let xml = try TTMLExporter.export([track]).xmlString()

        // Should have exactly one custom1 region
        let matches = xml.components(separatedBy: "xml:id=\"custom1\"").count - 1
        XCTAssertEqual(matches, 1, "Expected exactly one custom1 region, got \(matches) in:\n\(xml)")

        // Both <p> should reference custom1
        let pMatches = xml.components(separatedBy: "region=\"custom1\"").count - 1
        XCTAssertEqual(pMatches, 2, "Expected both <p> to reference custom1, got \(pMatches) in:\n\(xml)")
    }

    // MARK: - WebVTT

    /// WebVTT should emit `line:N%` for vertical percentage and `position:N%` for horizontal.
    func testWebVTTEmitsLineAndPosition() throws {
        let track = makeTrack(
            vertical: .percentage(70.0),
            horizontal: .percentage(25.0),
            alignment: .center
        )
        let vtt = try WebVTTExporter.export([track]).vttString()
        // Line is now a one-decimal percentage (matches the reference exporter's
        // `line:94.0%` form); WebVTT line:% is top-origin, so the model's 70 %
        // up from the bottom exports as 30 %; the custom horizontal % is
        // preserved.
        XCTAssertTrue(vtt.contains("line:30.0%"),
                      "Expected line:30.0% in WebVTT, got:\n\(vtt)")
        XCTAssertTrue(vtt.contains("position:25%"),
                      "Expected position:25% in WebVTT, got:\n\(vtt)")
    }
}

// MARK: - String helpers

private extension Data {
    func xmlString() -> String { String(data: self, encoding: .utf8) ?? "" }
    func vttString() -> String { String(data: self, encoding: .utf8) ?? "" }
}
