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

    /// A cue whose lines carry their own positions (model percent), as one
    /// placed line by line in the editor.
    private func perLine(_ lines: [(String, Double)], _ from: Int64, _ to: Int64) -> Subtitle {
        let blocks = lines.map { TextBlock(plainText: $0.0, verticalPosition: .percentage($0.1),
                                           horizontalPosition: .centered) }
        return Subtitle(startTime: tc(from), endTime: tc(to), textBlocks: blocks,
                        verticalPosition: .percentage(lines.map(\.1).min() ?? 8),
                        horizontalPosition: .centered, alignment: .center,
                        useCustomPosition: true)
    }

    private func track(_ subs: [Subtitle]) -> Track { Track(name: "Test", subtitles: subs) }

    /// Measured: an installed font standing for the package's.
    private let measured = SubtitleOverlapCheck.Layout(fontPoints: 42, font: .named("Helvetica"))
    /// The package's font not known.
    private let estimated = SubtitleOverlapCheck.Layout(fontPoints: 42, font: .unknown)

    private func found(_ subs: [Subtitle], _ layout: SubtitleOverlapCheck.Layout) -> [SubtitleOverlapCheck.Collision] {
        SubtitleOverlapCheck.collisions(in: track(subs), layout: layout)
    }

    /// An ST 428-7 reel with one `<Subtitle>` per entry.
    private func smpte(size: String = "42", _ subs: [(String, String, [String])]) throws -> Track {
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
        <Id>urn:uuid:5d2c7f8e-1a7b-4f0e-9c55-0a1b2c3d4e5f</Id>
        <ContentTitleText>ExampleFilm</ContentTitleText>
        <IssueDate>2026-12-01T00:00:00+00:00</IssueDate>
        <ReelNumber>1</ReelNumber><Language>en</Language>
        <EditRate>24 1</EditRate><TimeCodeRate>24</TimeCodeRate>
        <StartTime>00:00:00:00</StartTime>
        <SubtitleList><Font ID="f" Size="\(size)">
        """
        for (i, s) in subs.enumerated() {
            xml += "<Subtitle SpotNumber=\"\(i + 1)\" TimeIn=\"\(s.0)\" TimeOut=\"\(s.1)\">"
            xml += s.2.joined()
            xml += "</Subtitle>\n"
        }
        xml += "</Font></SubtitleList></SubtitleReel>"
        return try XCTUnwrap(DCPSMPTEImporter.import(Data(xml.utf8)).first)
    }

    private func text(_ valign: String, _ v: Double, _ body: String = "An ordinary line of dialogue",
                      halign: String = "center", h: Double = 0) -> String {
        "<Text Valign=\"\(valign)\" Vposition=\"\(v)\" Halign=\"\(halign)\" Hposition=\"\(h)\">\(body)</Text>"
    }

    private func check(_ t: Track, _ layout: SubtitleOverlapCheck.Layout? = nil) -> [SubtitleOverlapCheck.Collision] {
        var l = layout ?? .dcp(track: t, options: nil)
        if layout == nil { l.font = .named("Helvetica") }
        return SubtitleOverlapCheck.collisions(in: t, layout: l)
    }

    // MARK: Stacked lines

    /// Stacked lines of one cue are never a collision — as one block, or as
    /// lines placed a normal line apart.
    func testStackedLinesOfOneCueAreNotReported() {
        let subs = [
            cue("First line\nSecond line", 0, 48),
            perLine([("First line of a placed cue", 15), ("Second line of a placed cue", 8)], 100, 148),
            // One em apart (42 pt on a 792-point screen is 5.3 %).
            perLine([("Tightly stacked first line", 13.3), ("Tightly stacked second line", 8)], 200, 248),
        ]
        XCTAssertEqual(found(subs, measured), [])
        XCTAssertEqual(found(subs, estimated), [])
    }

    /// Normal stacks at every size the reviewer measured stay silent; a
    /// stack half a line apart does not.
    func testNormalStacksAtAnySizeAreSilent() throws {
        for (size, step) in [("60", 6.0), ("52", 5.0), ("48", 4.5), ("42", 4.0), ("36", 4.0)] {
            let t = try smpte(size: size, [("00:00:01:00", "00:00:04:00",
                                            [text("bottom", 8 + step), text("bottom", 8)])])
            XCTAssertEqual(check(t), [], "Size \(size), step \(step) %")
        }
        let crushed = try smpte(size: "42", [("00:00:01:00", "00:00:04:00",
                                              [text("bottom", 10.5), text("bottom", 8)])])
        XCTAssertEqual(check(crushed).count, 1, "half a line apart")
    }

    /// The vertical threshold: baselines closer than cap height − 0.1 em
    /// collide; a hair further apart do not.
    func testTheVerticalThresholdIsCapHeightLessATenthOfAnEm() {
        let m = SubtitleOverlapCheck.Measurer(layout: measured.sane)
        let limit = m.capHeight - SubtitleOverlapCheck.Measurer.brushingDepth * m.em
        XCTAssertGreaterThan(limit / m.em, 0.55)
        XCTAssertLessThan(limit / m.em, 0.65)
        func pair(_ pitch: CGFloat) -> [Subtitle] {
            let pct = Double(pitch / m.height * 100)
            return [placed("First line", 0, 48, vertical: .percentage(8)),
                    placed("Second line", 0, 48, vertical: .percentage(8 + pct))]
        }
        XCTAssertEqual(found(pair(limit - 0.02 * m.em), measured).count, 1, "just under")
        XCTAssertEqual(found(pair(limit + 0.02 * m.em), measured), [], "just over")
    }

    /// The horizontal threshold: text overlapping by more than 0.15 em meets;
    /// by less, it only touches.
    func testTheHorizontalThresholdIsFifteenHundredthsOfAnEm() throws {
        let m = SubtitleOverlapCheck.Measurer(layout: measured.sane)
        let first = placed("First line", 0, 48, vertical: .percentage(8),
                           horizontal: .percentage(10), alignment: .left)
        let row = try XCTUnwrap(m.rows(for: first, in: track([first])).first)
        func second(overlap: CGFloat) -> Subtitle {
            let left = Double((row.maxX - overlap) / m.width * 100)
            return placed("Second line", 0, 48, vertical: .percentage(8),
                          horizontal: .percentage(left), alignment: .left)
        }
        let tolerance = SubtitleOverlapCheck.Measurer.touchingWidth * m.em
        XCTAssertEqual(found([first, second(overlap: tolerance + 0.03 * m.em)], measured).count, 1, "just over")
        XCTAssertEqual(found([first, second(overlap: tolerance - 0.03 * m.em)], measured), [], "just under")
    }

    // MARK: Valign as the file says it

    /// `Valign="center"` with Vposition −3 and +3 is a two-line stack 6 %
    /// apart; so is any pair of centred lines a line apart, and a bottom pair
    /// that straddles the middle of the picture.
    func testCentredAndStraddlingStacksAreSilent() throws {
        for (a, b) in [(-3.0, 3.0), (-3.5, 3.5), (-6.0, 0.0), (-1.0, 5.0)] {
            let t = try smpte([("00:00:01:00", "00:00:04:00", [text("center", a), text("center", b)])])
            XCTAssertEqual(check(t), [], "centre \(a)/\(b)")
        }
        let straddle = try smpte([("00:00:01:00", "00:00:04:00", [text("bottom", 54), text("bottom", 48)])])
        XCTAssertEqual(check(straddle), [])
        let top = try smpte([("00:00:01:00", "00:00:04:00", [text("top", 10), text("top", 16)])])
        XCTAssertEqual(check(top), [])

        let interop = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCSubtitle Version="1.0"><SubtitleID>5d2c7f8e-1a7b-4f0e-9c55-0a1b2c3d4e5f</SubtitleID>
        <MovieTitle>ExampleFilm</MovieTitle><ReelNumber>1</ReelNumber><Language>en</Language>
        <Font Id="f" Size="42">
        <Subtitle SpotNumber="1" TimeIn="00:00:01:000" TimeOut="00:00:04:000">
        <Text VPosition="0" VAlign="center">Centred line one</Text><Text VPosition="6" VAlign="center">Centred line two</Text>
        </Subtitle></Font></DCSubtitle>
        """
        let t = try XCTUnwrap(DCPInterOpImporter.import(Data(interop.utf8)).first)
        XCTAssertEqual(check(t), [], "InterOp centre 0/6")
    }

    /// A top-anchored line and a bottom-anchored one: 92 from the top is
    /// below a baseline at 8 % (silent); 86 from the top sits on it.
    func testTopAndBottomAnchorsAreComparedOnThePicture() throws {
        let apart = try smpte([("00:00:01:00", "00:00:04:00",
                                [text("top", 92, "Same row by top"), text("bottom", 8, "Same row by bottom")])])
        XCTAssertEqual(check(apart), [])
        let onIt = try smpte([("00:00:01:00", "00:00:04:00",
                               [text("top", 86, "Same row by top"), text("bottom", 8, "Same row by bottom")])])
        XCTAssertEqual(check(onIt).count, 1)
    }

    /// A line moved in the editor no longer follows its file's Valign: it is
    /// placed where the exporters will write it.
    func testAMovedLineIsPlacedWhereItWillBeWritten() throws {
        var t = try smpte([("00:00:01:00", "00:00:04:00", [text("center", -3), text("center", 3)])])
        XCTAssertEqual(check(t), [])
        // Move the second line onto the first's model position.
        let first = try XCTUnwrap(t.subtitles[0].textBlocks[0].verticalPosition)
        t.subtitles[0].textBlocks[1].verticalPosition = first
        XCTAssertEqual(check(t).count, 1)
    }

    /// The anchor is a record of the file: equality, and so undo and change
    /// detection, do not see it.
    func testTheAnchorDoesNotChangeEquality() throws {
        let t = try smpte([("00:00:01:00", "00:00:04:00", [text("center", -3)])])
        let block = t.subtitles[0].textBlocks[0]
        XCTAssertNotNil(block.dcpAnchor)
        var bare = block
        bare.dcpAnchor = nil
        XCTAssertEqual(block, bare)
        let decoded = try JSONDecoder().decode(TextBlock.self, from: JSONEncoder().encode(block))
        XCTAssertEqual(decoded.dcpAnchor, block.dcpAnchor)
    }

    // MARK: Two cues

    /// The textbook case: two cues on screen together, same place.
    func testTwoCuesOverlappingInTimeAtTheSamePositionAreReported() throws {
        let subs = [cue("First line", 0, 60), cue("Second line", 48, 96)]
        let all = found(subs, measured)
        let hit = try XCTUnwrap(all.first)
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual([hit.firstIndex, hit.secondIndex], [0, 1])
        XCTAssertEqual(hit.firstID, subs[0].id)
        XCTAssertEqual(hit.secondID, subs[1].id)
        XCTAssertEqual(hit.start, tc(48))
        XCTAssertEqual(hit.end, tc(60))
        XCTAssertFalse(hit.isEstimate)
        // Normalised to the picture, top-down: a bottom subtitle.
        XCTAssertGreaterThan(hit.firstBox.minY, 0.7)
        XCTAssertLessThanOrEqual(hit.firstBox.maxY, 1)
        XCTAssertGreaterThan(hit.overlapFraction, 0.5)
    }

    func testBackToBackAtTheSamePositionIsNotReported() {
        let subs = [cue("First line", 0, 48), cue("Second line", 48, 96)]
        XCTAssertEqual(found(subs, measured), [])
        XCTAssertEqual(found(subs, estimated), [])
    }

    func testTopAndBottomTogetherAreNotReported() {
        let subs = [placed("First line", 0, 96, vertical: .top),
                    placed("Second line", 24, 72, vertical: .bottom),
                    perLine([("A line at the top", 90)], 130, 160),
                    perLine([("A line at the bottom", 8)], 130, 160)]
        XCTAssertEqual(found(subs, measured), [])
        XCTAssertEqual(found(subs, estimated), [])
    }

    /// Two lines of one cue at the same position.
    func testTwoLinesOfOneCueAtTheSamePositionAreReported() throws {
        let all = found([perLine([("First line", 8), ("Second line", 8)], 0, 48)], measured)
        let hit = try XCTUnwrap(all.first)
        XCTAssertEqual(all.count, 1)
        XCTAssertTrue(hit.isWithinOneCue)
        XCTAssertEqual([hit.firstLine, hit.secondLine], [0, 1])
    }

    /// Left- and right-aligned on one row: apart, fine; meeting, not.
    func testLeftAndRightOnTheSameLine() {
        let apart = [placed("First", 0, 48, vertical: .percentage(8), horizontal: .leftAligned, alignment: .left),
                     placed("Second", 0, 48, vertical: .percentage(8), horizontal: .rightAligned, alignment: .right)]
        XCTAssertEqual(found(apart, measured), [])
        let long = "A first line long enough to cross the middle of the picture"
        let meeting = [placed(long, 0, 48, vertical: .percentage(8), horizontal: .leftAligned, alignment: .left),
                       placed("A second line from the right edge", 0, 48, vertical: .percentage(8),
                              horizontal: .rightAligned, alignment: .right)]
        XCTAssertEqual(found(meeting, measured).count, 1)
        // At 0.8 of the system font's widths they no longer meet: an
        // estimate says nothing it is not sure of.
        XCTAssertEqual(found(meeting, estimated), [])
    }

    /// Each line of one cue keeps its own Halign from the file: a left and a
    /// right speaker on one row are where the file puts them.
    func testTwoSpeakersOfOneCueKeepTheirOwnHalign() throws {
        let t = try smpte([("00:00:01:00", "00:00:04:00",
                            [text("bottom", 8, "Speaker one says this", halign: "left", h: 10),
                             text("bottom", 8, "Speaker two says that", halign: "right", h: 10)])])
        XCTAssertEqual(check(t), [])
    }

    /// Right-to-left text is measured and placed like any other.
    func testRightToLeftText() {
        let hebrew = "שורה ראשונה"
        let arabic = "السطر الثاني"
        XCTAssertEqual(found([cue(hebrew, 0, 60), cue(arabic, 24, 72)], measured).count, 1)
        XCTAssertEqual(found([placed(hebrew, 0, 60, vertical: .top), placed(arabic, 24, 72, vertical: .bottom)],
                             measured), [])
    }

    // MARK: Picture and wrapping

    /// Two 40-character speakers, left 10 % and right 10 %: they meet on a
    /// Flat picture and not on a Scope one.
    func testScopeAndFlatDiffer() throws {
        let line = String(String(repeating: "Speaker says something here and more ", count: 2).prefix(40))
        let t = try smpte([("00:00:01:00", "00:00:04:00", [text("bottom", 8, line, halign: "left", h: 10)]),
                           ("00:00:01:00", "00:00:04:00", [text("bottom", 8, line, halign: "right", h: 10)])])
        XCTAssertEqual(SubtitleOverlapCheck.collisions(in: t, layout: .dcp(track: t, options: nil)).count, 1)
        XCTAssertEqual(SubtitleOverlapCheck.collisions(
            in: t, layout: .dcp(track: t, options: nil, pictureSize: CGSize(width: 2048, height: 858))), [])
        // Through the validator's own parameter.
        XCTAssertTrue(ConformanceValidator.validatePerCue([t], formatID: .dcp_smpte,
                                                          pictureSize: CGSize(width: 2048, height: 858))
            .allSatisfy { $0.kind != .overlapOnScreen })
    }

    /// A projector does not wrap: a long bottom line does not grow up into
    /// the line above it.
    func testALongLineIsNotWrapped() throws {
        let long = String(repeating: "A long line that a preview would wrap ", count: 4)
        let t = try smpte([("00:00:01:00", "00:00:04:00", [text("bottom", 14, "Short"), text("bottom", 8, long)])])
        XCTAssertEqual(check(t), [])
    }

    // MARK: Without the package's font

    /// Without the font the result is an estimate and leans towards silence:
    /// two speakers that meet in Helvetica are not reported at 0.8 of the
    /// system font's widths; the textbook case still is.
    func testWithoutTheFontTheEstimateLeansTowardsSilence() throws {
        let line = String(String(repeating: "Speaker says something here and more ", count: 2).prefix(35))
        let pair = [placed(line, 0, 48, vertical: .percentage(8), horizontal: .percentage(10), alignment: .left),
                    placed(line, 0, 48, vertical: .percentage(8), horizontal: .percentage(90), alignment: .right)]
        XCTAssertEqual(found(pair, measured).count, 1)
        XCTAssertEqual(found(pair, estimated), [])

        let textbook = [cue("First line", 0, 60), cue("Second line", 48, 96)]
        let guessed = try XCTUnwrap(found(textbook, estimated).first)
        XCTAssertTrue(guessed.isEstimate)

        // A named font this Mac does not have is not silently replaced.
        var missing = measured
        missing.font = .named("NoSuchFont-Regular-0000")
        XCTAssertTrue(try XCTUnwrap(found(textbook, missing).first).isEstimate)
    }

    func testTheEstimateIsSaidInTheFindingWithoutAPercentage() throws {
        let subs = [cue("First line", 24, 96), cue("Second line", 72, 144)]
        let issue = try XCTUnwrap(ConformanceValidator.validatePerCue([track(subs)], formatID: .dcp_smpte)
            .first { $0.kind == .overlapOnScreen })
        XCTAssertTrue(issue.detail.contains(SubtitleOverlapCheck.estimateNote), issue.detail)
        XCTAssertFalse(issue.detail.contains("%"), issue.detail)
    }

    // MARK: Crafted files

    /// A size no picture can mean does not trap, with or without a font.
    func testCraftedSizesDoNotTrap() throws {
        var options = ExportOptions()
        options.fontName = "NoSuchFont-Regular-0000"
        for size in ["inf", "-inf", "nan", "-5", "0", "1e300", "1e-300"] {
            let t = try smpte(size: size, [("00:00:01:00", "00:00:04:00", [text("bottom", 8, "One line")]),
                                           ("00:00:02:00", "00:00:05:00", [text("bottom", 8, "Other line")])])
            let layout = SubtitleOverlapCheck.Layout.dcp(track: t, options: options).sane
            XCTAssertTrue(layout.fontPoints.isFinite && layout.fontPoints >= 1 && layout.fontPoints <= 500, size)
            XCTAssertEqual(ConformanceValidator.validatePerCue([t], formatID: .dcp_smpte, options: options)
                .filter { $0.kind == .overlapOnScreen }.count, 1, size)
        }
        var bad = SubtitleOverlapCheck.Layout(pictureSize: CGSize(width: CGFloat.infinity, height: .nan),
                                              fontPoints: .infinity, font: .unknown, baseVPosition: .nan)
        bad = bad.sane
        XCTAssertEqual(bad.pictureSize, SubtitleOverlapCheck.Layout.flat)
        XCTAssertEqual(bad.baseVPosition, 8)
    }

    func testCraftedPositionsAreLeftOut() throws {
        for v in ["nan", "inf", "-inf"] {
            let t = try smpte([("00:00:01:00", "00:00:04:00",
                                ["<Text Valign=\"bottom\" Vposition=\"\(v)\">One line</Text>"]),
                               ("00:00:02:00", "00:00:05:00",
                                ["<Text Valign=\"bottom\" Vposition=\"\(v)\">Other line</Text>"])])
            XCTAssertEqual(check(t), [], v)
        }
    }

    // MARK: From a DCP document

    func testTwoSpotsAtTheSameVpositionInASMPTEDocument() throws {
        let t = try smpte([("00:00:01:00", "00:00:04:00", [text("bottom", 8, "First line")]),
                           ("00:00:03:12", "00:00:06:00", [text("bottom", 8, "Second line")]),
                           ("00:00:07:00", "00:00:09:00", [text("bottom", 14, "Third line"), text("bottom", 8, "Fourth line")])])
        let all = check(t)
        XCTAssertEqual(all.map { [$0.firstIndex, $0.secondIndex] }, [[0, 1]])
        XCTAssertEqual(all.first?.start.smpteString, "00:00:03:12")
        XCTAssertEqual(all.first?.end.smpteString, "00:00:04:00")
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

        XCTAssertEqual(ConformanceValidator.validatePerCue([track(subs)], formatID: .dcp_interop)
            .filter { $0.kind == .overlapOnScreen }.count, 1)
        let summary = ConformanceValidator.validate([track(subs)], formatID: .dcp_smpte)
            .filter { $0.kind == .overlapOnScreen }
        XCTAssertEqual(summary.map(\.cueNumbers), [[2]])
        XCTAssertEqual(summary.first?.severity, .warning)

        XCTAssertTrue(ConformanceValidator.validatePerCue([track(subs)], formatID: .ttml_netflix)
            .allSatisfy { $0.kind != .overlapOnScreen })
    }

    /// Two two-line cues at one place: one finding, naming the pair once.
    func testAPairOfCuesIsNamedOnceInItsFinding() throws {
        let subs = [perLine([("First line", 15), ("Second line", 8)], 24, 96),
                    perLine([("Third line", 15), ("Fourth line", 8)], 72, 144)]
        let issues = ConformanceValidator.validatePerCue([track(subs)], formatID: .dcp_smpte)
            .filter { $0.kind == .overlapOnScreen }
        let issue = try XCTUnwrap(issues.first)
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issue.detail.components(separatedBy: subs[0].startTime.smpteString).count - 1, 1,
                       issue.detail)
    }

    // MARK: Scale

    /// A feature's worth of placed two-line cues, some overrunning: swept,
    /// not compared pairwise.
    func testAFeatureLengthTrackIsCheckedQuickly() {
        var subs: [Subtitle] = []
        for i in 0..<2_500 {
            let start = Int64(i) * 60
            let end = start + (i % 100 == 0 ? 72 : 50)   // every 100th runs into the next
            subs.append(perLine([("First line number \(i)", 15), ("Second line here", 8)], start, end))
        }
        let began = Date()
        let all = found(subs, measured)
        let elapsed = Date().timeIntervalSince(began)
        XCTAssertEqual(Set(all.map(\.secondIndex)).count, 25)
        XCTAssertLessThan(elapsed, 20, "2,500 cues took \(elapsed) s")
    }

    /// The worst case: 2,000 cues all on screen at once, in one place. The
    /// work and the list are capped, and the list says it was cut.
    func testEveryCueOnScreenAtOncePlaceIsCapped() throws {
        var subs: [Subtitle] = []
        for i in 0..<2_000 {
            subs.append(perLine([("Line number \(i) of the track", 14), ("Second line here", 8)], 0, 86_400))
        }
        let began = Date()
        let issues = ConformanceValidator.validatePerCue([track(subs)], formatID: .dcp_smpte)
            .filter { $0.kind == .overlapOnScreen }
        let elapsed = Date().timeIntervalSince(began)
        XCTAssertLessThan(elapsed, 30, "took \(elapsed) s")
        XCTAssertEqual(issues.count, SubtitleOverlapCheck.maxCuesReported + 1)
        // The closing finding belongs to no cue: it sorts with the
        // whole-track findings, first.
        let cut = issues.filter { $0.cueNumbers.isEmpty }
        XCTAssertEqual(cut.count, 1)
        XCTAssertEqual(cut.first?.detail.hasPrefix(SubtitleOverlapCheck.cutNote), true)
        let crowded = try XCTUnwrap(issues.last)
        XCTAssertEqual(crowded.detail.components(separatedBy: "00:00:00:00) and").count - 1,
                       SubtitleOverlapCheck.listedPerCue, crowded.detail)
        XCTAssertLessThan(crowded.detail.count, 2_000)
    }
}
