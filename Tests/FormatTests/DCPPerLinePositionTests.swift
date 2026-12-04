import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// Per-line DCP positioning: ST 428-7 and InterOp both carry Vposition/Valign
/// (and Hposition/Halign) on EVERY <Text> element, and a DCP player/server
/// draws each line at its own position — it does not stack a cue's lines from
/// one anchor. These tests pin that the importers preserve the per-line
/// positions, that the overlay geometry places each line at its own spot
/// (a one-line cue at V=7 and the lower line of a two-line cue at V=7 land at
/// the SAME y), and that none of it leaks into export (byte identity).
final class DCPPerLinePositionTests: XCTestCase {

    // MARK: - Fixtures

    /// A two-line cue whose lines sit at Vposition 14 and 7 (Valign bottom),
    /// plus a one-line cue at Vposition 7 — the exact constellation the player
    /// preview used to misalign by averaging 14 and 7 into a single 10.5.
    private static let smpteXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
    <Id>urn:uuid:11111111-2222-3333-4444-555555555555</Id>
    <ContentTitleText>PerLine</ContentTitleText>
    <IssueDate>2026-01-01T00:00:00Z</IssueDate>
    <ReelNumber>1</ReelNumber>
    <Language>en</Language>
    <EditRate>24 1</EditRate>
    <TimeCodeRate>24</TimeCodeRate>
    <StartTime>00:00:00:00</StartTime>
    <LoadFont ID="FontID">urn:uuid:d86e5ebf-8697-4f0d-b44f-b78a64437d36</LoadFont>
    <SubtitleList>
    <Font ID="FontID" Color="FFF2F2F2" Weight="normal" Size="42" Effect="border" EffectColor="FF000000" EffectSize="1.5" AspectAdjust="1.00">
    <Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:03:00" FadeUpTime="00:00:00:00" FadeDownTime="00:00:00:00">
    <Text Vposition="14" Halign="center" Direction="ltr" Valign="bottom" Hposition="0.0">First line</Text>
    <Text Vposition="7" Halign="center" Direction="ltr" Valign="bottom" Hposition="0.0">Second line</Text>
    </Subtitle>
    <Subtitle SpotNumber="2" TimeIn="00:00:05:00" TimeOut="00:00:07:00" FadeUpTime="00:00:00:00" FadeDownTime="00:00:00:00">
    <Text Vposition="7" Halign="center" Direction="ltr" Valign="bottom" Hposition="0.0">Single line</Text>
    </Subtitle>
    </Font>
    </SubtitleList>
    </SubtitleReel>
    """

    private static let interopXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <DCSubtitle Version="1.1">
    <SubtitleID>11111111-2222-3333-4444-555555555555</SubtitleID>
    <MovieTitle>PerLine</MovieTitle>
    <ReelNumber>1</ReelNumber>
    <Language>EN</Language>
    <TimeCodeRate>24</TimeCodeRate>
    <LoadFont Id="FontID" URI="Arial.ttf"></LoadFont>
    <Font Id="FontID" Color="FFF2F2F2" Weight="normal" Size="42" AspectAdjust="1.00">
    <Subtitle SpotNumber="1" TimeIn="00:00:01:000" TimeOut="00:00:03:000" FadeUpTime="0" FadeDownTime="0">
    <Text VPosition="15" HAlign="center" Direction="horizontal" HPosition="0.0" VAlign="bottom">First line</Text>
    <Text VPosition="8" HAlign="center" Direction="horizontal" HPosition="0.0" VAlign="bottom">Second line</Text>
    </Subtitle>
    </Font>
    </DCSubtitle>
    """

    private func importSMPTE() throws -> Track {
        let tracks = try DCPSMPTEImporter.import(Data(Self.smpteXML.utf8))
        return try XCTUnwrap(tracks.first)
    }

    // MARK: - Import: per-line positions are preserved

    func testSMPTEImportKeepsEachLineOwnVposition() throws {
        let cue = try XCTUnwrap(importSMPTE().subtitles.first)
        XCTAssertEqual(cue.textBlocks.count, 2)
        // Valign bottom → model percentage from bottom = Vposition, verbatim.
        XCTAssertEqual(cue.textBlocks[0].verticalPosition, .percentage(14.0),
                       "line 1 (Vposition 14) must keep its own position")
        XCTAssertEqual(cue.textBlocks[1].verticalPosition, .percentage(7.0),
                       "line 2 (Vposition 7) must keep its own position")
        XCTAssertEqual(cue.textBlocks[0].horizontalPosition, .centered)
        XCTAssertEqual(cue.textBlocks[1].horizontalPosition, .centered)
    }

    func testSMPTESingleLineCueKeepsItsVposition() throws {
        let cue = try XCTUnwrap(importSMPTE().subtitles.dropFirst().first)
        XCTAssertEqual(cue.textBlocks.count, 1)
        XCTAssertEqual(cue.textBlocks[0].verticalPosition, .percentage(7.0))
    }

    /// A cue's own vertical position is its BOTTOM-MOST line's, not the mean of
    /// its lines. This two-line cue sits at Vposition 14 and 7; the mean, 10.5,
    /// is a height neither line occupies and it drifts every time a cue gains
    /// or loses a line — a cue authored at 7 was reported at 10.5.
    func testSMPTECueLevelUsesBottomLineNotAverage() throws {
        let track = try importSMPTE()
        let cue = try XCTUnwrap(track.subtitles.first)
        XCTAssertEqual(cue.verticalPosition, .percentage(7.0),
                       "cue position must be the bottom line's, not the average")
        // `useCustomPosition` is no longer the proxy for "a position was
        // imported": the layout most cues share becomes the TRACK's, and only
        // the outliers stay custom (see LayoutConsensus). What must hold is
        // that the cue still RESOLVES to the position the file gave it.
        XCTAssertEqual(track.effectivePosition(for: cue).vertical, .percentage(7.0))
    }

    /// Adding a line above must not move the cue: the anchor is the bottom.
    func testSMPTECueLevelIsStableWhenALineIsAddedAbove() throws {
        let oneLine = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2007/DCST">
          <SubtitleList><Font><Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:03:00">
            <Text Valign="bottom" Vposition="7.0" Halign="center" Hposition="0.0">Bottom</Text>
          </Subtitle></Font></SubtitleList>
        </SubtitleReel>
        """
        let tracks = try DCPSMPTEImporter.import(Data(oneLine.utf8), options: nil)
        let single = try XCTUnwrap(tracks.first?.subtitles.first)
        let twoLine = try XCTUnwrap(importSMPTE().subtitles.first)
        XCTAssertEqual(single.verticalPosition, twoLine.verticalPosition,
                       "a second line above must not shift the cue's position")
    }

    /// Lines that declare different anchors still resolve to whichever sits
    /// lowest on screen — a top-anchored line at 90 is 10 % up from the bottom,
    /// below a bottom-anchored line at 14.
    func testSMPTECueLevelNormalisesMixedAnchors() throws {
        let mixed = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2007/DCST">
          <SubtitleList><Font><Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:03:00">
            <Text Valign="bottom" Vposition="14.0" Halign="center" Hposition="0.0">Higher</Text>
            <Text Valign="top" Vposition="90.0" Halign="center" Hposition="0.0">Lower</Text>
          </Subtitle></Font></SubtitleList>
        </SubtitleReel>
        """
        let tracks = try DCPSMPTEImporter.import(Data(mixed.utf8), options: nil)
        let cue = try XCTUnwrap(tracks.first?.subtitles.first)
        XCTAssertEqual(cue.verticalPosition, .percentage(10.0),
                       "top-anchored 90 is 10 % from the bottom — the lower line")
    }

    /// ST 428-7 Table 6: a centre-anchored Vposition is the baseline's offset
    /// from the centre, negative = UP, positive = DOWN. Every centre line used
    /// to import as 50, dropping the offset.
    func testSMPTECentreAnchoredLinesKeepTheirOffset() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
          <SubtitleList><Font><Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:03:00">
            <Text Valign="center" Vposition="-20.0" Halign="center" Hposition="0.0">Above</Text>
            <Text Valign="center" Vposition="10.0" Halign="center" Hposition="0.0">Below</Text>
          </Subtitle></Font></SubtitleList>
        </SubtitleReel>
        """
        let cue = try XCTUnwrap(DCPSMPTEImporter.import(Data(xml.utf8), options: nil).first?.subtitles.first)
        XCTAssertEqual(cue.textBlocks[0].verticalPosition, .percentage(70.0), "20 above the centre")
        XCTAssertEqual(cue.textBlocks[1].verticalPosition, .percentage(40.0), "10 below the centre")
        XCTAssertEqual(cue.verticalPosition, .percentage(40.0), "the cue hangs from its lower line")
    }

    /// Absent, a centre line's Vposition is the attribute default, 0 — the
    /// centre itself, not the 8 % margin a bottom line falls back to.
    func testSMPTECentreAnchoredLineWithoutVpositionSitsOnTheCentre() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
          <SubtitleList><Font><Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:03:00">
            <Text Valign="center" Halign="center">Centre</Text>
          </Subtitle></Font></SubtitleList>
        </SubtitleReel>
        """
        let cue = try XCTUnwrap(DCPSMPTEImporter.import(Data(xml.utf8), options: nil).first?.subtitles.first)
        XCTAssertEqual(cue.textBlocks[0].verticalPosition, .percentage(50.0))
    }

    // MARK: - Export: Valign anchors mean what ST 428-7 Table 6 says

    /// Every `<Text>` Vposition of a one-cue export, in document order.
    private func exportedVpositions(_ vertical: VerticalPosition,
                                    lines: [String]) throws -> (values: [Double], xml: String) {
        var track = Track(name: "T", language: "en")
        track.subtitles = [Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
                                    endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
                                    textBlocks: lines.map { TextBlock(plainText: $0) },
                                    verticalPosition: vertical,
                                    horizontalPosition: .centered,
                                    alignment: .center,
                                    useCustomPosition: true)]
        let xml = String(decoding: try DCPSMPTEExporter.export([track], options: pinnedOptions()),
                         as: UTF8.self)
        let values = xml.matches(of: #/<Text Vposition="(-?[0-9.]+)"/#).compactMap { Double($0.output.1) }
        return (values, xml)
    }

    /// A centred cue is offset 0 from the centre. "50.0" is the bottom edge.
    func testSMPTECentreExportIsZeroOffsetFromTheCentre() throws {
        let (values, xml) = try exportedVpositions(.safeArea(.center), lines: ["Centre"])
        XCTAssertEqual(values, [0.0], xml)
        XCTAssertTrue(xml.contains("Valign=\"center\""), xml)
    }

    /// Two centred lines straddle the centre, the first above it — they used
    /// to be written on top of each other.
    func testSMPTECentreExportStacksLinesAboutTheCentre() throws {
        let (values, xml) = try exportedVpositions(.safeArea(.center), lines: ["One", "Two"])
        XCTAssertEqual(values.count, 2, xml)
        XCTAssertLessThan(values[0], 0, "negative = above the centre")
        XCTAssertEqual(values[0], -values[1], accuracy: 1e-9, xml)
    }

    /// Valign="top" counts DOWN from the top edge: a top cue's lines sit near
    /// 0 and the second line lower (larger) than the first.
    func testSMPTETopExportCountsDownFromTheTopEdge() throws {
        let (values, xml) = try exportedVpositions(.safeArea(.top), lines: ["One", "Two"])
        XCTAssertTrue(xml.contains("Valign=\"top\""), xml)
        XCTAssertEqual(values.count, 2, xml)
        XCTAssertLessThan(values[0], 50, "a top cue must be written near the top edge, got \(values)")
        XCTAssertLessThan(values[0], values[1], "the second line sits below the first")
    }

    /// The symptom, end to end: a top cue exported and read back must still be
    /// in the top half, a centred one near the middle.
    func testSMPTETopAndCentreSurviveARoundTrip() throws {
        for (vertical, range) in [(VerticalPosition.safeArea(.top), 50.0...100.0),
                                  (.safeArea(.center), 40.0...60.0)] {
            let (_, xml) = try exportedVpositions(vertical, lines: ["One", "Two"])
            let cue = try XCTUnwrap(DCPSMPTEImporter.import(Data(xml.utf8), options: nil).first?.subtitles.first)
            guard case .percentage(let pct) = cue.verticalPosition else {
                return XCTFail("\(vertical): expected a percentage, got \(cue.verticalPosition)")
            }
            XCTAssertTrue(range.contains(pct), "\(vertical) came back at \(pct) %")
        }
    }

    // MARK: - Absent anchors and the centre's sign (ST 428-7 / CineCanvas)

    /// One cue holding `text`, imported through the SMPTE or InterOp reader.
    private func importOne(_ text: String, smpte: Bool) throws -> Subtitle {
        let xml = smpte ? """
            <?xml version="1.0" encoding="UTF-8"?>
            <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
              <SubtitleList><Font><Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:03:00">
                \(text)
              </Subtitle></Font></SubtitleList>
            </SubtitleReel>
            """ : """
            <?xml version="1.0" encoding="UTF-8"?>
            <DCSubtitle Version="1.1">
            <SubtitleID>11111111-2222-3333-4444-555555555555</SubtitleID>
            <MovieTitle>T</MovieTitle><ReelNumber>1</ReelNumber><Language>EN</Language>
            <Font Id="F" Size="42">
            <Subtitle SpotNumber="1" TimeIn="00:00:01:000" TimeOut="00:00:03:000" FadeUpTime="0" FadeDownTime="0">
            \(text)
            </Subtitle>
            </Font>
            </DCSubtitle>
            """
        let tracks = smpte ? try DCPSMPTEImporter.import(Data(xml.utf8), options: nil)
                           : try DCPInterOpImporter.import(Data(xml.utf8), options: nil)
        return try XCTUnwrap(tracks.first?.subtitles.first)
    }

    /// ST 428-7 §6.3.3: an absent Valign is "center". A line at Vposition 10
    /// with no Valign sits 10 % BELOW the centre — it imported as 10 % above
    /// the bottom edge.
    func testSMPTEAbsentValignIsTheCentre() throws {
        let cue = try importOne(
            #"<Text Vposition="10.0" Halign="center" Hposition="0.0">Below centre</Text>"#, smpte: true)
        XCTAssertEqual(cue.textBlocks[0].verticalPosition, .percentage(40.0))
        XCTAssertEqual(cue.verticalPosition, .percentage(40.0))
    }

    /// With neither attribute the defaults (center, 0) put the line on the
    /// centre — where libdcp and a projector put it.
    func testSMPTETextWithoutVerticalAttributesSitsOnTheCentre() throws {
        let cue = try importOne("<Text>Centre</Text>", smpte: true)
        XCTAssertNil(cue.textBlocks[0].verticalPosition, "the line states nothing of its own")
        XCTAssertEqual(cue.verticalPosition, .percentage(50.0))
    }

    /// CineCanvas (TI Subtitle Specification 1.1, sheet 20): a positive
    /// centre VPosition moves the line DOWN. It was read as up.
    func testInterOpCentreOffsetPositiveIsDown() throws {
        let cue = try importOne(
            #"<Text VAlign="center" VPosition="10.0" HAlign="center" HPosition="0.0">Below centre</Text>"#,
            smpte: false)
        XCTAssertEqual(cue.textBlocks[0].verticalPosition, .percentage(40.0))
        XCTAssertEqual(cue.verticalPosition, .percentage(40.0))
    }

    /// …and an absent VAlign is "center" there too.
    func testInterOpAbsentVAlignIsTheCentre() throws {
        let cue = try importOne(
            #"<Text VPosition="10.0" HAlign="center" HPosition="0.0">Below centre</Text>"#, smpte: false)
        XCTAssertEqual(cue.verticalPosition, .percentage(40.0))
    }

    /// Every `<Text>` VPosition of a one-cue InterOp export, in document order.
    private func exportedInterOpVpositions(_ vertical: VerticalPosition,
                                           lines: [String]) throws -> (values: [Double], xml: String) {
        var track = Track(name: "T", language: "en")
        track.subtitles = [Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
                                    endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
                                    textBlocks: lines.map { TextBlock(plainText: $0) },
                                    verticalPosition: vertical,
                                    horizontalPosition: .centered,
                                    alignment: .center,
                                    useCustomPosition: true)]
        let xml = String(decoding: try DCPInterOpExporter.export([track], options: nil), as: UTF8.self)
        let values = xml.matches(of: #/<Text VPosition="(-?[0-9.]+)"/#).compactMap { Double($0.output.1) }
        return (values, xml)
    }

    /// The lines of a centred or top InterOp cue shared one VPosition and
    /// were drawn on top of each other.
    func testInterOpCentreExportStacksLinesAboutTheCentre() throws {
        let (values, xml) = try exportedInterOpVpositions(.safeArea(.center), lines: ["One", "Two"])
        XCTAssertEqual(values.count, 2, xml)
        XCTAssertLessThan(values[0], 0, "negative = above the centre")
        XCTAssertEqual(values[0], -values[1], accuracy: 1e-9, xml)
    }

    func testInterOpTopExportStacksLinesDownward() throws {
        let (values, xml) = try exportedInterOpVpositions(.safeArea(.top), lines: ["One", "Two"])
        XCTAssertTrue(xml.contains("VAlign=\"top\""), xml)
        XCTAssertEqual(values.count, 2, xml)
        XCTAssertLessThan(values[0], values[1], "the second line sits below the first")
    }

    /// Exported centre and top InterOp cues read back where they were.
    func testInterOpTopAndCentreSurviveARoundTrip() throws {
        for (vertical, range) in [(VerticalPosition.safeArea(.top), 50.0...100.0),
                                  (.safeArea(.center), 40.0...60.0)] {
            let (_, xml) = try exportedInterOpVpositions(vertical, lines: ["One", "Two"])
            let cue = try XCTUnwrap(DCPInterOpImporter.import(Data(xml.utf8), options: nil).first?.subtitles.first)
            guard case .percentage(let pct) = cue.verticalPosition else {
                return XCTFail("\(vertical): expected a percentage, got \(cue.verticalPosition)")
            }
            XCTAssertTrue(range.contains(pct), "\(vertical) came back at \(pct) %")
        }
    }

    func testInterOpImportKeepsEachLineOwnVPosition() throws {
        let tracks = try DCPInterOpImporter.import(Data(Self.interopXML.utf8))
        let cue = try XCTUnwrap(tracks.first?.subtitles.first)
        XCTAssertEqual(cue.textBlocks.count, 2)
        XCTAssertEqual(cue.textBlocks[0].verticalPosition, .percentage(15.0),
                       "line 1 (VPosition 15, VAlign bottom) must keep its own position")
        XCTAssertEqual(cue.textBlocks[1].verticalPosition, .percentage(8.0),
                       "line 2 (VPosition 8, VAlign bottom) must keep its own position")
    }

    // MARK: - Resolver: each line renders at its own position

    private let cuePosition = DCPResolvedPosition(vertical: .percentage(10.5),
                                                  horizontal: .centered,
                                                  alignment: .center)

    func testResolverExplodesPositionedCueIntoOneLinePerBlock() throws {
        let cue = try XCTUnwrap(importSMPTE().subtitles.first)
        let lines = DCPLineResolver.lines(for: cue, cuePosition: cuePosition)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].text, "First line")
        XCTAssertEqual(lines[0].vertical, .percentage(14.0))
        XCTAssertEqual(lines[1].text, "Second line")
        XCTAssertEqual(lines[1].vertical, .percentage(7.0))
    }

    /// The reported bug, pinned: a one-line cue at V=7 and the lower line of a
    /// two-line cue at V=7 must land at the SAME y.
    func testSameVpositionLandsAtSameY() throws {
        let track = try importSMPTE()
        let twoLine = try XCTUnwrap(track.subtitles.first)
        let oneLine = try XCTUnwrap(track.subtitles.dropFirst().first)

        let lowerOfTwo = try XCTUnwrap(DCPLineResolver.lines(for: twoLine, cuePosition: cuePosition).last)
        let single = try XCTUnwrap(DCPLineResolver.lines(for: oneLine, cuePosition: cuePosition).first)

        let placementA = DCPOverlayGeometry.verticalPlacement(lowerOfTwo.vertical)
        let placementB = DCPOverlayGeometry.verticalPlacement(single.vertical)
        XCTAssertEqual(placementA, placementB,
                       "both lines sit at Vposition 7 — a player draws them at the same y")
        XCTAssertEqual(placementA.anchor, .bottom)
        XCTAssertEqual(placementA.insetFraction, 0.07, accuracy: 1e-9)
    }

    /// Cues without per-line data (every non-DCP format, every older project)
    /// render exactly as before: one block hung from the cue position.
    func testResolverKeepsUnpositionedCuesAsSingleBlock() {
        let cue = Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
                           endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
                           textBlocks: [TextBlock(plainText: "Line one"),
                                        TextBlock(plainText: "Line two")],
                           verticalPosition: .safeArea(.bottom),
                           horizontalPosition: .centered,
                           alignment: .center,
                           useCustomPosition: false)
        let lines = DCPLineResolver.lines(for: cue, cuePosition: cuePosition)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].text, "Line one\nLine two")
        XCTAssertEqual(lines[0].vertical, cuePosition.vertical)
    }

    /// A line without its own position inside a positioned cue defers to the
    /// cue's position, per axis.
    func testResolverFallsBackToCuePositionPerAxis() {
        let cue = Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
                           endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
                           textBlocks: [TextBlock(plainText: "Positioned",
                                                  verticalPosition: .percentage(14.0)),
                                        TextBlock(plainText: "Not positioned")],
                           verticalPosition: .safeArea(.bottom),
                           horizontalPosition: .centered,
                           alignment: .center,
                           useCustomPosition: false)
        let lines = DCPLineResolver.lines(for: cue, cuePosition: cuePosition)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[1].vertical, cuePosition.vertical,
                       "a nil per-line position means: use the cue's")
        XCTAssertEqual(lines[1].horizontal, cuePosition.horizontal)
    }

    // MARK: - Geometry

    /// A DCP font size is points against the virtual 11-inch (792 pt) screen
    /// (issue #63): a 42 pt subtitle must cover 42/792 of the picture height.
    func testFontPixelSizeUsesThe792PointScreen() {
        let on1080 = DCPOverlayGeometry.fontPixelSize(dcpPoints: 42, pictureHeight: 1080)
        XCTAssertEqual(on1080, 42 * 1080 / 792, accuracy: 1e-6)
        // Sanity: on a picture exactly 792 px tall, 1 pt = 1 px.
        XCTAssertEqual(DCPOverlayGeometry.fontPixelSize(dcpPoints: 42, pictureHeight: 792), 42, accuracy: 1e-6)
    }

    /// Subtitle percentages are measured against the CPL's
    /// MainPictureActiveArea, not the view: a 1998×1080 flat picture stored in
    /// a 2048×1080 container leaves 25 px pillarboxes a projector never maps.
    func testPictureRectUsesMainPictureActiveArea() {
        let view = CGSize(width: 2048, height: 1080)
        let rect = DCPOverlayGeometry.pictureRect(in: view,
                                                  storedPictureSize: CGSize(width: 2048, height: 1080),
                                                  activePictureSize: CGSize(width: 1998, height: 1080))
        XCTAssertEqual(rect, CGRect(x: 25, y: 0, width: 1998, height: 1080))
    }

    /// Without an active area the old behaviour stands: aspect-fit the display
    /// aspect; without an aspect, the whole bounds are the picture.
    func testPictureRectFallsBackToAspectThenBounds() {
        let view = CGSize(width: 1000, height: 1000)
        let letterboxed = DCPOverlayGeometry.pictureRect(in: view, videoAspect: 1.85)
        XCTAssertEqual(letterboxed.width, 1000, accuracy: 1e-6)
        XCTAssertEqual(letterboxed.height, 1000 / 1.85, accuracy: 1e-6)
        XCTAssertEqual(letterboxed.midY, 500, accuracy: 1e-6)

        XCTAssertEqual(DCPOverlayGeometry.pictureRect(in: view), CGRect(origin: .zero, size: view))
    }

    /// Filling the raster (SDI output with Fill Frame on), the picture covers
    /// the view and overhangs it: a Flat on 1080p is 1080 tall and 39 px wider
    /// than the raster on each side, so a centred line stays centred and a
    /// bottom line sits on the raster's bottom edge.
    func testPictureRectFillingCoversTheViewAndOverhangs() {
        let view = CGSize(width: 1920, height: 1080)
        let flat = CGSize(width: 1998, height: 1080)
        let fill = DCPOverlayGeometry.pictureRect(in: view, storedPictureSize: flat, fills: true)
        XCTAssertEqual(fill, CGRect(x: -39, y: 0, width: 1998, height: 1080))
        let fit = DCPOverlayGeometry.pictureRect(in: view, storedPictureSize: flat)
        XCTAssertEqual(fit.height, 1920 / (1998.0 / 1080), accuracy: 1e-6)
        XCTAssertEqual(fit.width, 1920, accuracy: 1e-6)
        // Narrower than the view: overhangs top and bottom instead.
        let tall = DCPOverlayGeometry.pictureRect(in: view, videoAspect: 4.0 / 3.0, fills: true)
        XCTAssertEqual(tall.width, 1920, accuracy: 1e-6)
        XCTAssertEqual(tall.height, 1440, accuracy: 1e-6)
        XCTAssertEqual(tall.midY, 540, accuracy: 1e-6)
    }

    func testVerticalPlacementAnchors() {
        // Model convention: 0 = bottom, 100 = top. At or below 50 the line is
        // bottom-anchored (inset = p up from the bottom edge); above 50 it is
        // top-anchored (inset = 100 − p down from the top edge).
        XCTAssertEqual(DCPOverlayGeometry.verticalPlacement(.percentage(86.0)),
                       .init(anchor: .top, insetFraction: 0.14))
        XCTAssertEqual(DCPOverlayGeometry.verticalPlacement(.percentage(20.0)),
                       .init(anchor: .bottom, insetFraction: 0.20))
        XCTAssertEqual(DCPOverlayGeometry.verticalPlacement(.safeArea(.bottom)),
                       .init(anchor: .bottom, insetFraction: 0.08))
        XCTAssertEqual(DCPOverlayGeometry.verticalPlacement(.safeArea(.center)),
                       .init(anchor: .center, insetFraction: 0))
    }

    // MARK: - Export byte identity

    private func pinnedOptions() -> ExportOptions {
        var opts = ExportOptions()
        opts.extra["dcp_resource_id"] = "11111111-2222-3333-4444-555555555555"
        opts.extra["dcp_font_urn"] = "urn:uuid:d86e5ebf-8697-4f0d-b44f-b78a64437d36"
        return opts
    }

    /// Replace the live IssueDate timestamp so two exports are comparable.
    private func normalisingIssueDate(_ data: Data) -> String {
        let text = String(decoding: data, as: UTF8.self)
        guard let open = text.range(of: "<IssueDate>"),
              let close = text.range(of: "</IssueDate>") else { return text }
        return text.replacingCharacters(in: open.upperBound..<close.lowerBound, with: "PINNED")
    }

    /// Per-line positions are import-time detail for the preview; the
    /// exporters derive <Text> positions from the cue exactly as before.
    /// Exporting an imported track must be byte-identical to exporting the
    /// same track with the per-line data stripped.
    func testPerLinePositionsDoNotLeakIntoSMPTEExport() throws {
        let imported = try importSMPTE()
        var stripped = imported
        stripped.subtitles = imported.subtitles.map { cue in
            var copy = cue
            copy.textBlocks = cue.textBlocks.map {
                TextBlock(segments: $0.segments, language: $0.language)
            }
            return copy
        }
        let withLines = try DCPSMPTEExporter.export([imported], options: pinnedOptions())
        let withoutLines = try DCPSMPTEExporter.export([stripped], options: pinnedOptions())
        XCTAssertEqual(normalisingIssueDate(withLines), normalisingIssueDate(withoutLines),
                       "per-line import data must not change the exported bytes")
    }

    func testPerLinePositionsDoNotLeakIntoInterOpExport() throws {
        let tracks = try DCPInterOpImporter.import(Data(Self.interopXML.utf8))
        let imported = try XCTUnwrap(tracks.first)
        var stripped = imported
        stripped.subtitles = imported.subtitles.map { cue in
            var copy = cue
            copy.textBlocks = cue.textBlocks.map {
                TextBlock(segments: $0.segments, language: $0.language)
            }
            return copy
        }
        let withLines = try DCPInterOpExporter.export([imported], options: pinnedOptions())
        let withoutLines = try DCPInterOpExporter.export([stripped], options: pinnedOptions())
        XCTAssertEqual(String(decoding: withLines, as: UTF8.self),
                       String(decoding: withoutLines, as: UTF8.self),
                       "per-line import data must not change the exported bytes")
    }

    // MARK: - Document compatibility

    /// Older projects carry no per-line keys. The addition is optional +
    /// synthesized Codable (same pattern as `TextBlock.language`), so those
    /// documents must still decode, with nil meaning "use the cue's".
    func testTextBlockWithoutPerLineKeysStillDecodes() throws {
        let block = TextBlock(plainText: "Hello")
        let data = try JSONEncoder().encode(block)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["verticalPosition"], "nil keys must be omitted from the document")
        XCTAssertNil(object["horizontalPosition"], "nil keys must be omitted from the document")

        let legacyJSON = Data(#"{"segments":[{"text":"Hello"}]}"#.utf8)
        let decoded = try JSONDecoder().decode(TextBlock.self, from: legacyJSON)
        XCTAssertEqual(decoded.plainText, "Hello")
        XCTAssertNil(decoded.verticalPosition)
        XCTAssertNil(decoded.horizontalPosition)
    }

    /// A positioned block round-trips through Codable unchanged.
    func testTextBlockPerLinePositionRoundTrips() throws {
        let block = TextBlock(plainText: "Hello",
                              verticalPosition: .percentage(93.0),
                              horizontalPosition: .centered)
        let decoded = try JSONDecoder().decode(TextBlock.self, from: JSONEncoder().encode(block))
        XCTAssertEqual(decoded, block)
    }
}

// MARK: - Which edge of the text the percentage positions
//
// `HorizontalPosition.percentage` is a point on the SCREEN, left-origin. Which
// part of the TEXT goes there is the other half of the pair, carried by the
// alignment — `DCPHorizontal.placement` builds them together, so a DCP cue with
// `Halign="left" Hposition="5.0"` becomes `.percentage(5)` plus `.left`,
// meaning "left edge at 5 %".
//
// AlphaDCP's overlay read the percentage and ignored the alignment, so it
// centred that line on 5 % and hung most of it off the left of the picture.
// These tests pin the pairing, because the two halves are only meaningful
// together and it is easy to use one and forget the other.

final class DCPHorizontalPlacementTests: XCTestCase {

    private func placement(_ pos: HorizontalPosition, _ alignment: TextAlignment)
        -> DCPOverlayGeometry.HorizontalPlacement {
        DCPOverlayGeometry.horizontalPlacement(pos, alignment: alignment)
    }

    // MARK: The reported defect

    /// Halign="left" Hposition="5.0" — the cue from the package this was found
    /// on. Its LEFT edge belongs at 5 % of the picture width.
    func testALeftAlignedPercentageHangsFromTheLeadingEdge() {
        let p = placement(.percentage(5), .left)
        XCTAssertEqual(p.anchor, .leading)
        XCTAssertEqual(p.insetFraction, 0.05, accuracy: 0.0001)
        XCTAssertEqual(p.centreOffsetFraction, 0)
    }

    /// The same percentage read as a centre — what the overlay used to do —
    /// would be a very different place. Kept as an explicit contrast so the
    /// intent survives a refactor.
    func testACentreAlignedPercentageIsACentreOffset() {
        let p = placement(.percentage(5), .center)
        XCTAssertEqual(p.anchor, .center)
        XCTAssertEqual(p.centreOffsetFraction, -0.45, accuracy: 0.0001)
    }

    /// Right-aligned: the model stores the RIGHT edge's screen position, so an
    /// inset from the trailing edge is the complement.
    func testARightAlignedPercentageHangsFromTheTrailingEdge() {
        let p = placement(.percentage(95), .right)
        XCTAssertEqual(p.anchor, .trailing)
        XCTAssertEqual(p.insetFraction, 0.05, accuracy: 0.0001)
    }

    // MARK: Flush and centred

    func testFlushLeftAndRight() {
        XCTAssertEqual(placement(.leftAligned, .left).anchor, .leading)
        XCTAssertEqual(placement(.leftAligned, .left).insetFraction, 0)
        XCTAssertEqual(placement(.rightAligned, .right).anchor, .trailing)
        XCTAssertEqual(placement(.rightAligned, .right).insetFraction, 0)
    }

    func testCentredIsUnshifted() {
        let p = placement(.centered, .center)
        XCTAssertEqual(p.anchor, .center)
        XCTAssertEqual(p.centreOffsetFraction, 0)
    }

    /// 50 % centre-aligned is the centre — the one value where reading the
    /// percentage without the alignment happened to be right, which is why the
    /// bug survived so long.
    func testFiftyPercentCentredIsTheCentre() {
        XCTAssertEqual(placement(.percentage(50), .center).centreOffsetFraction, 0,
                       accuracy: 0.0001)
    }

    // MARK: Round trip with the importer

    /// The pair the importer produces has to be the pair this reads. Anything
    /// else means the overlay and the exported XML describe different pictures.
    func testItAgreesWithWhatTheImporterBuilds() {
        for (halign, hposition, expectedAnchor, expectedInset) in [
            ("left", 5.0, DCPOverlayGeometry.HorizontalPlacement.Anchor.leading, 0.05),
            ("left", 0.0, .leading, 0.0),
            ("right", 5.0, .trailing, 0.05),
            ("right", 0.0, .trailing, 0.0),
        ] as [(String, Double, DCPOverlayGeometry.HorizontalPlacement.Anchor, Double)] {
            let (horizontal, alignment) = DCPHorizontal.placement(halign: halign,
                                                                  hposition: hposition)
            let p = placement(horizontal, alignment)
            XCTAssertEqual(p.anchor, expectedAnchor, "\(halign) \(hposition)")
            XCTAssertEqual(p.insetFraction, expectedInset, accuracy: 0.0001,
                           "\(halign) \(hposition)")
        }
    }

    /// A centred cue nudged 10 % right writes Hposition="10" and must come back
    /// as a centre offset of a tenth of the width, not an edge inset.
    func testACentreNudgeRoundTrips() {
        let (horizontal, alignment) = DCPHorizontal.placement(halign: "center", hposition: 10)
        let p = placement(horizontal, alignment)
        XCTAssertEqual(p.anchor, .center)
        XCTAssertEqual(p.centreOffsetFraction, 0.10, accuracy: 0.0001)
    }

    // MARK: Out of range

    /// A malformed package can carry anything; clamping beats drawing off the
    /// edge of the screen.
    func testPercentagesAreClamped() {
        XCTAssertEqual(placement(.percentage(-20), .left).insetFraction, 0, accuracy: 0.0001)
        XCTAssertEqual(placement(.percentage(140), .left).insetFraction, 1, accuracy: 0.0001)
    }
}

// MARK: - The AlphaSUB round trip must not move anything
//
// AlphaDCP ships an imported subtitle verbatim: the reel's asset has no
// `sourceTrackID`, so `DCPExportPlanner` returns `.absent()` and the writer
// copies the package's own track file. The one path that genuinely re-emits
// cues is the AlphaSUB hand-off — and it must return them where they started.
//
// Positions survive that trip only because the cue-level value is the BOTTOM
// line's. The exporters deliberately discard per-line positions (see
// `testPerLinePositionsDoNotLeakIntoSMPTEExport`) and restack a cue's lines
// upward from its single anchor, so whatever the cue says becomes the last
// line's position. While the cue carried the MEAN of its lines, a two-line cue
// authored at 14/7 went back out anchored at 10.5 — every two-line subtitle in
// the package drifting up the screen, once per round trip, in a file the
// operator had only opened to fix a typo.

final class DCPRoundTripPositionTests: XCTestCase {

    /// The same two-line-at-14/7 plus one-line-at-7 constellation.
    private static let smpteXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
    <Id>urn:uuid:11111111-2222-3333-4444-555555555555</Id>
    <ContentTitleText>RoundTrip</ContentTitleText>
    <IssueDate>2026-01-01T00:00:00+00:00</IssueDate>
    <ReelNumber>1</ReelNumber>
    <Language>en</Language>
    <EditRate>24 1</EditRate>
    <TimeCodeRate>24</TimeCodeRate>
    <StartTime>00:00:00:00</StartTime>
    <LoadFont ID="FontID">urn:uuid:d86e5ebf-8697-4f0d-b44f-b78a64437d36</LoadFont>
    <SubtitleList>
    <Font ID="FontID" Color="FFF2F2F2" Weight="normal" Size="42" Effect="border" EffectColor="FF000000" EffectSize="1.5" AspectAdjust="1.00">
    <Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:03:00" FadeUpTime="00:00:00:00" FadeDownTime="00:00:00:00">
    <Text Vposition="14" Halign="center" Direction="ltr" Valign="bottom" Hposition="0.0">First line</Text>
    <Text Vposition="7" Halign="center" Direction="ltr" Valign="bottom" Hposition="0.0">Second line</Text>
    </Subtitle>
    <Subtitle SpotNumber="2" TimeIn="00:00:05:00" TimeOut="00:00:07:00" FadeUpTime="00:00:00:00" FadeDownTime="00:00:00:00">
    <Text Vposition="7" Halign="center" Direction="ltr" Valign="bottom" Hposition="0.0">Single line</Text>
    </Subtitle>
    </Font>
    </SubtitleList>
    </SubtitleReel>
    """

    private func imported() throws -> Track {
        try XCTUnwrap(try DCPSMPTEImporter.import(Data(Self.smpteXML.utf8)).first)
    }

    private func options() -> ExportOptions {
        var opts = ExportOptions()
        opts.extra["dcp_resource_id"] = "11111111-2222-3333-4444-555555555555"
        opts.extra["dcp_font_urn"] = "urn:uuid:d86e5ebf-8697-4f0d-b44f-b78a64437d36"
        return opts
    }

    /// Import → export → import leaves every cue where it was.
    func testAPositionSurvivesTheRoundTrip() throws {
        let original = try imported()
        let exported = try DCPSMPTEExporter.export([original], options: options())
        let returned = try XCTUnwrap(try DCPSMPTEImporter.import(exported, options: nil).first)

        XCTAssertEqual(returned.subtitles.count, original.subtitles.count)
        for (before, after) in zip(original.subtitles, returned.subtitles) {
            XCTAssertEqual(after.verticalPosition, before.verticalPosition,
                           "a round trip must not move the cue")
            XCTAssertEqual(after.horizontalPosition, before.horizontalPosition)
        }
    }

    /// A second trip must not drift either — the failure mode of an anchor that
    /// depends on the line count is that it moves a little further every time.
    func testASecondRoundTripDoesNotDriftFurther() throws {
        let once = try DCPSMPTEExporter.export([try imported()], options: options())
        let back = try XCTUnwrap(try DCPSMPTEImporter.import(once, options: nil).first)
        let twice = try DCPSMPTEExporter.export([back], options: options())
        let again = try XCTUnwrap(try DCPSMPTEImporter.import(twice, options: nil).first)

        for (a, b) in zip(back.subtitles, again.subtitles) {
            XCTAssertEqual(b.verticalPosition, a.verticalPosition)
        }
    }

    /// Stated in the package's own numbers: the bottom line goes back out at
    /// the 7 it came in at, and the mean never appears anywhere.
    func testTheBottomLineGoesBackOutWhereItCameIn() throws {
        let xml = String(decoding: try DCPSMPTEExporter.export([try imported()],
                                                               options: options()),
                         as: UTF8.self)
        XCTAssertFalse(xml.contains("Vposition=\"10.5\""),
                       "the mean of the two lines must not reach the file:\n\(xml)")
        XCTAssertTrue(xml.contains("Vposition=\"7.0\"") || xml.contains("Vposition=\"7\""),
                      "the bottom line must go back out at 7:\n\(xml)")
    }
}
