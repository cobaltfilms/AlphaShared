import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// Subtitles drawn over each other: on screen at the same time, their text in
/// the same place. GitHub issue cobaltfilms/AlphaSub#13 — a DCP in which two
/// lines covered each other on the picture.
final class SubtitleOverlapCheckTests: XCTestCase {

    // MARK: Helpers

    private func tc(_ frames: Int64) -> Timecode { Timecode(totalFrames: frames, frameRate: .fps24) }

    /// A cue hung from the track's default position (safe-area bottom,
    /// centred), every line in one block.
    private func cue(_ text: String, _ from: Int64, _ to: Int64) -> Subtitle {
        Subtitle(startTime: tc(from), endTime: tc(to),
                 textBlocks: text.components(separatedBy: "\n").map { TextBlock(plainText: $0) })
    }

    /// A cue at its own position, as a hand-placed cue is.
    private func placed(_ text: String, _ from: Int64, _ to: Int64,
                        vertical: VerticalPosition,
                        horizontal: HorizontalPosition = .centered,
                        alignment: TextAlignment = .center) -> Subtitle {
        Subtitle(startTime: tc(from), endTime: tc(to),
                 textBlocks: [TextBlock(plainText: text)],
                 verticalPosition: vertical, horizontalPosition: horizontal,
                 alignment: alignment, useCustomPosition: true)
    }

    /// A DCP-style cue: every line carries its own Vposition (model percent,
    /// Valign bottom), as `DCPSMPTEImporter` stores them.
    private func perLine(_ lines: [(String, Double)], _ from: Int64, _ to: Int64) -> Subtitle {
        let blocks = lines.map { TextBlock(plainText: $0.0, verticalPosition: .percentage($0.1),
                                           horizontalPosition: .centered) }
        return Subtitle(startTime: tc(from), endTime: tc(to), textBlocks: blocks,
                        verticalPosition: .percentage(lines.map(\.1).min() ?? 8),
                        horizontalPosition: .centered, alignment: .center,
                        useCustomPosition: true)
    }

    private func track(_ subs: [Subtitle]) -> Track { Track(name: "Test", subtitles: subs) }

    private let layout = SubtitleOverlapCheck.Layout(fontPoints: 42)
    private let estimated = SubtitleOverlapCheck.Layout(fontPoints: 42, font: .unavailable)

    // MARK: One cue

    /// Two stacked lines of one cue are never a collision — neither as one
    /// block nor as two DCP lines a normal line apart.
    func testStackedLinesOfOneCueAreNotReported() {
        let subs = [
            cue("First line\nSecond line", 0, 48),
            perLine([("First line of a DCP cue", 15), ("Second line of a DCP cue", 8)], 100, 148),
            // One em apart (42 pt on a 792-point screen is 5.3 %): as tight as
            // a lab stacks them.
            perLine([("Tightly stacked first line", 13.3), ("Tightly stacked second line", 8)], 200, 248),
        ]
        for layout in [layout, estimated] {
            XCTAssertEqual(SubtitleOverlapCheck.collisions(in: track(subs), layout: layout), [],
                           "font: \(layout.font)")
        }
    }

    /// Two lines of one cue at the same Vposition are drawn over each other.
    func testTwoLinesOfOneCueAtTheSamePositionAreReported() throws {
        let subs = [perLine([("First line", 8), ("Second line", 8)], 0, 48)]
        let found = SubtitleOverlapCheck.collisions(in: track(subs), layout: layout)
        let hit = try XCTUnwrap(found.first)
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(hit.isWithinOneCue)
        XCTAssertEqual([hit.firstLine, hit.secondLine], [0, 1])
        XCTAssertEqual(hit.start, tc(0))
        XCTAssertEqual(hit.end, tc(48))
    }

    // MARK: Two cues

    /// The textbook case: two cues on screen together, same place.
    func testTwoCuesOverlappingInTimeAtTheSamePositionAreReported() throws {
        let subs = [cue("First line", 0, 60), cue("Second line", 48, 96)]
        let found = SubtitleOverlapCheck.collisions(in: track(subs), layout: layout)
        let hit = try XCTUnwrap(found.first)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(hit.firstIndex, 0)
        XCTAssertEqual(hit.secondIndex, 1)
        XCTAssertEqual(hit.firstID, subs[0].id)
        XCTAssertEqual(hit.secondID, subs[1].id)
        // On screen together from the second's in to the first's out.
        XCTAssertEqual(hit.start, tc(48))
        XCTAssertEqual(hit.end, tc(60))
        XCTAssertFalse(hit.isEstimate)
        XCTAssertGreaterThan(hit.overlapFraction, 0.5)
        // Normalised to the picture, top-down: a bottom subtitle.
        XCTAssertGreaterThan(hit.firstBox.minY, 0.7)
        XCTAssertLessThanOrEqual(hit.firstBox.maxY, 1)
        XCTAssertTrue(hit.firstBox.intersects(hit.secondBox))
        let expected = hit.firstBox.intersection(hit.secondBox)
        XCTAssertEqual(hit.intersection.minX, expected.minX, accuracy: 1e-9)
        XCTAssertEqual(hit.intersection.width, expected.width, accuracy: 1e-9)
        XCTAssertEqual(hit.intersection.height, expected.height, accuracy: 1e-9)
    }

    /// One ends on the frame the next begins: never on screen together.
    func testBackToBackAtTheSamePositionIsNotReported() {
        let subs = [cue("First line", 0, 48), cue("Second line", 48, 96)]
        XCTAssertEqual(SubtitleOverlapCheck.collisions(in: track(subs), layout: layout), [])
        XCTAssertEqual(SubtitleOverlapCheck.collisions(in: track(subs), layout: estimated), [])
    }

    /// A sign at the top over dialogue at the bottom is what positioning is for.
    func testTopAndBottomTogetherAreNotReported() {
        let subs = [placed("First line", 0, 96, vertical: .top),
                    placed("Second line", 24, 72, vertical: .bottom),
                    // Later, while nothing else is up.
                    perLine([("A DCP line at the top", 90)], 130, 160),
                    perLine([("A DCP line at the bottom", 8)], 130, 160)]
        XCTAssertEqual(SubtitleOverlapCheck.collisions(in: track(subs), layout: layout), [])
        XCTAssertEqual(SubtitleOverlapCheck.collisions(in: track(subs), layout: estimated), [])
    }

    /// Left- and right-aligned on the same line: apart, fine; meeting, not.
    func testLeftAndRightOnTheSameLine() {
        let apart = [placed("First", 0, 48, vertical: .percentage(8),
                            horizontal: .leftAligned, alignment: .left),
                     placed("Second", 0, 48, vertical: .percentage(8),
                            horizontal: .rightAligned, alignment: .right)]
        XCTAssertEqual(SubtitleOverlapCheck.collisions(in: track(apart), layout: layout), [])
        XCTAssertEqual(SubtitleOverlapCheck.collisions(in: track(apart), layout: estimated), [])

        let long = "A first line long enough to cross the middle of the picture"
        let meeting = [placed(long, 0, 48, vertical: .percentage(8),
                              horizontal: .leftAligned, alignment: .left),
                       placed("A second line from the right edge", 0, 48, vertical: .percentage(8),
                              horizontal: .rightAligned, alignment: .right)]
        XCTAssertEqual(SubtitleOverlapCheck.collisions(in: track(meeting), layout: layout).count, 1)
        XCTAssertEqual(SubtitleOverlapCheck.collisions(in: track(meeting), layout: estimated).count, 1)
    }

    /// Right-to-left text is measured and placed like any other.
    func testRightToLeftText() {
        let hebrew = "שורה ראשונה"
        let arabic = "السطر الثاني"
        let together = [cue(hebrew, 0, 60), cue(arabic, 24, 72)]
        XCTAssertEqual(SubtitleOverlapCheck.collisions(in: track(together), layout: layout).count, 1)
        let apart = [placed(hebrew, 0, 60, vertical: .top), placed(arabic, 24, 72, vertical: .bottom)]
        XCTAssertEqual(SubtitleOverlapCheck.collisions(in: track(apart), layout: layout), [])
    }

    // MARK: No font

    /// Without a font the boxes are estimated, the finding says so, and the
    /// textbook case is still caught.
    func testWithoutAFontTheSizeIsEstimated() throws {
        let subs = [cue("First line", 0, 60), cue("Second line", 48, 96)]
        let found = SubtitleOverlapCheck.collisions(in: track(subs), layout: estimated)
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(try XCTUnwrap(found.first).isEstimate)

        // A named font this Mac does not have is not silently replaced.
        var missing = layout
        missing.font = .named("NoSuchFont-Regular-0000")
        let viaName = SubtitleOverlapCheck.collisions(in: track(subs), layout: missing)
        XCTAssertEqual(viaName.count, 1)
        XCTAssertTrue(try XCTUnwrap(viaName.first).isEstimate)

        // An installed one is measured.
        var installed = layout
        installed.font = .named("Helvetica")
        XCTAssertFalse(try XCTUnwrap(
            SubtitleOverlapCheck.collisions(in: track(subs), layout: installed).first).isEstimate)
    }

    /// The estimate and the measurement agree on where a line is — they share
    /// the placement — and roughly on its size.
    func testTheEstimateIsCloseToTheMeasurement() throws {
        let subs = [cue("A line of ordinary length here", 0, 60),
                    cue("A line of ordinary length here", 0, 60)]
        let measured = try XCTUnwrap(SubtitleOverlapCheck.collisions(in: track(subs), layout: layout).first)
        let guessed = try XCTUnwrap(SubtitleOverlapCheck.collisions(in: track(subs), layout: estimated).first)
        XCTAssertEqual(guessed.firstBox.midX, measured.firstBox.midX, accuracy: 0.01)
        XCTAssertEqual(guessed.firstBox.width, measured.firstBox.width,
                       accuracy: measured.firstBox.width * 0.35)
        XCTAssertEqual(guessed.firstBox.maxY, measured.firstBox.maxY, accuracy: 0.02)
    }

    // MARK: From a DCP document

    /// Two spots that overlap by half a second at the same Vposition and
    /// Valign, read from ST 428-7 XML.
    func testTwoSpotsAtTheSameVpositionInASMPTEDocument() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
        <Id>urn:uuid:5d2c7f8e-1a7b-4f0e-9c55-0a1b2c3d4e5f</Id>
        <ContentTitleText>ExampleFilm</ContentTitleText>
        <IssueDate>2026-12-01T00:00:00+00:00</IssueDate>
        <ReelNumber>1</ReelNumber><Language>en</Language>
        <EditRate>24 1</EditRate><TimeCodeRate>24</TimeCodeRate>
        <StartTime>00:00:00:00</StartTime>
        <SubtitleList><Font ID="f" Size="42">
        <Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:04:00" FadeUpTime="00:00:00:00" FadeDownTime="00:00:00:00">
        <Text Vposition="8.0" Halign="center" Valign="bottom" Hposition="0.0">First line</Text>
        </Subtitle>
        <Subtitle SpotNumber="2" TimeIn="00:00:03:12" TimeOut="00:00:06:00" FadeUpTime="00:00:00:00" FadeDownTime="00:00:00:00">
        <Text Vposition="8.0" Halign="center" Valign="bottom" Hposition="0.0">Second line</Text>
        </Subtitle>
        <Subtitle SpotNumber="3" TimeIn="00:00:07:00" TimeOut="00:00:09:00" FadeUpTime="00:00:00:00" FadeDownTime="00:00:00:00">
        <Text Vposition="14.0" Halign="center" Valign="bottom" Hposition="0.0">Third line</Text>
        <Text Vposition="8.0" Halign="center" Valign="bottom" Hposition="0.0">Fourth line</Text>
        </Subtitle>
        </Font></SubtitleList></SubtitleReel>
        """
        let imported = try XCTUnwrap(DCPSMPTEImporter.import(Data(xml.utf8)).first)
        let found = SubtitleOverlapCheck.collisions(
            in: imported, layout: .dcp(track: imported, options: nil))
        XCTAssertEqual(found.map { [$0.firstIndex, $0.secondIndex] }, [[0, 1]])
        XCTAssertEqual(found.first?.start.smpteString, "00:00:03:12")
        XCTAssertEqual(found.first?.end.smpteString, "00:00:04:00")
    }

    // MARK: Through the conformance check

    func testTheDCPConformanceCheckWarnsOncePerCueAndNamesBothTimecodes() throws {
        let subs = [cue("First line", 24, 96), cue("Second line", 72, 144), cue("Third line", 200, 250)]
        let issues = ConformanceValidator.validatePerCue([track(subs)], formatID: .dcp_smpte)
            .filter { $0.kind == .overlapOnScreen }
        let issue = try XCTUnwrap(issues.first)
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issue.severity, .warning)
        XCTAssertEqual(issue.cueNumbers, [2])
        XCTAssertTrue(issue.detail.contains(subs[0].startTime.smpteString), issue.detail)
        XCTAssertTrue(issue.detail.contains(subs[1].startTime.smpteString), issue.detail)
        XCTAssertFalse(ConformanceKind.overlapOnScreen.isAutoFixable)

        // InterOp too, and the pre-export summary.
        XCTAssertEqual(ConformanceValidator.validatePerCue([track(subs)], formatID: .dcp_interop)
            .filter { $0.kind == .overlapOnScreen }.count, 1)
        let summary = ConformanceValidator.validate([track(subs)], formatID: .dcp_smpte)
            .filter { $0.kind == .overlapOnScreen }
        XCTAssertEqual(summary.map(\.cueNumbers), [[2]])
        XCTAssertEqual(summary.first?.severity, .warning)

        // Only for a DCP: other formats are drawn by their own players.
        XCTAssertTrue(ConformanceValidator.validatePerCue([track(subs)], formatID: .ttml_netflix)
            .allSatisfy { $0.kind != .overlapOnScreen })
    }

    /// Two two-line cues at one place cover each other line by line; the
    /// finding names the pair once.
    func testAPairOfCuesIsNamedOnceInItsFinding() throws {
        let subs = [perLine([("First line", 15), ("Second line", 8)], 24, 96),
                    perLine([("Third line", 15), ("Fourth line", 8)], 72, 144)]
        XCTAssertEqual(SubtitleOverlapCheck.collisions(in: track(subs), layout: layout).count, 2)
        let issue = try XCTUnwrap(ConformanceValidator.validatePerCue([track(subs)], formatID: .dcp_smpte)
            .first { $0.kind == .overlapOnScreen })
        XCTAssertEqual(issue.detail.components(separatedBy: subs[0].startTime.smpteString).count - 1, 1,
                       issue.detail)
    }

    func testTheEstimateIsSaidInTheFinding() throws {
        let subs = [cue("First line", 24, 96), cue("Second line", 72, 144)]
        var options = ExportOptions()
        options.fontName = "NoSuchFont-Regular-0000"
        let issue = try XCTUnwrap(ConformanceValidator.validatePerCue(
            [track(subs)], formatID: .dcp_smpte, options: options)
            .first { $0.kind == .overlapOnScreen })
        XCTAssertTrue(issue.detail.contains(SubtitleOverlapCheck.estimateNote), issue.detail)
    }

    // MARK: Scale

    /// A feature's worth of DCP cues, two lines each, with some overlaps: swept,
    /// not compared pairwise. The budget is loose — it is there to catch an
    /// accidental n², not to benchmark.
    func testAFeatureLengthTrackIsCheckedQuickly() {
        var subs: [Subtitle] = []
        for i in 0..<2_500 {
            let start = Int64(i) * 60
            // Every 100th cue runs 12 frames into the next one.
            let end = start + (i % 100 == 0 ? 72 : 50)
            subs.append(perLine([("First line number \(i)", 15), ("Second line here", 8)], start, end))
        }
        let began = Date()
        let found = SubtitleOverlapCheck.collisions(in: track(subs), layout: layout)
        let elapsed = Date().timeIntervalSince(began)
        // Each overrunning cue covers the next one's two lines with its two.
        XCTAssertEqual(Set(found.map(\.secondIndex)).count, 25)
        XCTAssertTrue(found.allSatisfy { !$0.isWithinOneCue })
        XCTAssertLessThan(elapsed, 20, "2,500 cues took \(elapsed) s")
        print("SubtitleOverlapCheck: 2,500 cues in \(String(format: "%.2f", elapsed)) s")
    }
}
