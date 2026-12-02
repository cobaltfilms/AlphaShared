import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

final class ConformanceValidatorTests: XCTestCase {

    private let fr = FrameRate.fps24

    private func sub(_ start: Double, _ end: Double, _ lines: [String]) -> Subtitle {
        Subtitle(
            startTime: Timecode(totalFrames: Int64(start * 24), frameRate: fr),
            endTime:   Timecode(totalFrames: Int64(end * 24), frameRate: fr),
            textBlocks: lines.map { TextBlock(plainText: $0) }
        )
    }

    private func track(_ subs: [Subtitle], lang: String = "en") -> [Track] {
        [Track(name: "T", language: LanguageCode(lang), subtitles: subs)]
    }

    private func titles(_ issues: [ConformanceIssue]) -> [String] { issues.map(\.title) }

    func testCleanNetflixHasNoIssues() {
        let t = track([
            sub(1, 3, ["Bonjour."]),
            sub(4, 6, ["Comment", "ça va ?"]),
        ])
        XCTAssertTrue(ConformanceValidator.validate(t, formatID: .ttml_netflix).isEmpty)
    }

    func testNetflixLineTooLong() {
        let long = String(repeating: "a", count: 50)
        let issues = ConformanceValidator.validate(track([sub(1, 3, [long])]), formatID: .ttml_netflix)
        XCTAssertTrue(titles(issues).contains { $0.contains("Line too long") })
        XCTAssertEqual(issues.first { $0.title.contains("Line too long") }?.cueNumbers, [1])
    }

    func testNetflixTooManyLines() {
        let issues = ConformanceValidator.validate(track([sub(1, 4, ["a", "b", "c"])]), formatID: .ttml_netflix)
        XCTAssertTrue(titles(issues).contains { $0.contains("Too many lines") })
    }

    func testNetflixDurationAndOverlap() {
        // cue 1 too short (0.1s), cue 2 overlaps cue 1, cue 3 too long (9s)
        let t = track([
            sub(1.0, 1.1, ["Hi"]),
            sub(1.05, 2.0, ["Over"]),
            sub(3.0, 12.0, ["Long one"]),
        ])
        let issues = ConformanceValidator.validate(t, formatID: .ttml_netflix)
        XCTAssertTrue(titles(issues).contains { $0.contains("too short") })
        XCTAssertTrue(titles(issues).contains { $0.contains("Overlapping") })
        XCTAssertTrue(titles(issues).contains { $0.contains("too long") })
        // errors (overlap) sort before warnings
        XCTAssertEqual(issues.first?.severity, .error)
    }

    func testSTLUnrepresentableCharacters() {
        // A CJK character is not in ISO 6937 and has no normalization
        // equivalent, so it is genuinely unrepresentable. The em-dash "—"
        // IS now normalized to the G2 horizontal bar (U+2015 → 0xD0), so it
        // is no longer flagged — see testSTLEmDashNormalized below.
        let issues = ConformanceValidator.validate(track([sub(1, 3, ["長い"])]), formatID: .stl)
        XCTAssertTrue(titles(issues).contains { $0.contains("character set") },
                      "Expected an ISO 6937 character-set warning, got \(titles(issues))")
    }

    func testSTLFrenchCurlyQuotesRepresentable() {
        // French typography uses curly quotes and guillemets, which are all
        // in the ISO 6937 G2 set: ‘ (0xA9) ’ (0xB9) “ (0xAA) ” (0xBA)
        // « (0xAB) » (0xBB). The conformance check must NOT flag them.
        let french = "« Bonjour l'été » — «ça va»"
        let issues = ConformanceValidator.validate(track([sub(1, 3, [french])]), formatID: .stl)
        XCTAssertFalse(titles(issues).contains { $0.contains("character set") },
                       "French curly quotes and guillemets should be representable in ISO 6937, got: \(titles(issues))")
    }

    func testSTLEmDashNormalized() {
        // The em-dash U+2014 is normalized to the G2 horizontal bar U+2015
        // (0xD0), so it is no longer flagged as unrepresentable.
        let unrep = EBUSTL.unrepresentable(in: "Hello — world")
        XCTAssertTrue(unrep.isEmpty, "Em-dash should be normalized to the G2 horizontal bar, got unrepresentable: \(unrep)")
    }

    func testSTLEllipsisNormalized() {
        // The ellipsis U+2026 is normalized to three ASCII dots.
        let unrep = EBUSTL.unrepresentable(in: "Wait…")
        XCTAssertTrue(unrep.isEmpty, "Ellipsis should be normalized to three dots, got unrepresentable: \(unrep)")
    }

    func testSTLEnDashNormalized() {
        // The en-dash U+2013 is normalized to an ASCII hyphen.
        let unrep = EBUSTL.unrepresentable(in: "pages 10–20")
        XCTAssertTrue(unrep.isEmpty, "En-dash should be normalized to a hyphen, got unrepresentable: \(unrep)")
    }

    func testSTLFrenchAccentedLettersRepresentable() {
        // All common French accented letters are representable via ISO 6937
        // diacritic composition (grave/acute/circumflex/diaeresis/cedilla).
        let french = "é è ê ë à â ç î ï ô ù û É È Ê Ë À Â Ç Î Ï Ô Ù Û"
        let unrep = EBUSTL.unrepresentable(in: french)
        XCTAssertTrue(unrep.isEmpty, "French accented letters should be representable in ISO 6937, got: \(unrep)")
    }

    func testSTLNormalizeForISO6937() {
        // Direct test of the normalization function.
        XCTAssertEqual(EBUSTL.normalizeForISO6937("Hello — world…"), "Hello \u{2015} world...")
        XCTAssertEqual(EBUSTL.normalizeForISO6937("pages 10–20"), "pages 10-20")
        // Curly quotes pass through unchanged (they're in the G2 set).
        XCTAssertEqual(EBUSTL.normalizeForISO6937("‘test’"), "‘test’")
        XCTAssertEqual(EBUSTL.normalizeForISO6937("«test»"), "«test»")
    }

    func testSTLG2CurlyQuotesRoundTrip() {
        // Every G2 curly quote character should encode and decode back to the
        // same Unicode character, confirming the G2 table is complete.
        let quotes: [(Character, UInt8)] = [
            ("\u{2018}", 0xA9),   // ‘
            ("\u{2019}", 0xB9),   // ’
            ("\u{201C}", 0xAA),   // “
            ("\u{201D}", 0xBA),   // ”
            ("\u{00AB}", 0xAB),   // «
            ("\u{00BB}", 0xBB),   // »
        ]
        for (ch, expectedByte) in quotes {
            let bytes = EBUSTL.encodeLine(String(ch))
            XCTAssertEqual(bytes, [expectedByte], "Encoding \(ch) should produce 0x\(String(format: "%02X", expectedByte))")
            let decoded = EBUSTL.decodeText(bytes)
            XCTAssertEqual(decoded.first, ch, "Decoding 0x\(String(format: "%02X", expectedByte)) should produce \(ch)")
        }
    }

    func testSTLG2HorizontalBarEncodes() {
        // The G2 horizontal bar (U+2015) at 0xD0 should encode directly.
        let bytes = EBUSTL.encodeLine("\u{2015}")
        XCTAssertEqual(bytes, [0xD0])
    }

    func testSTLLineLength() {
        let long = String(repeating: "x", count: 45)
        let issues = ConformanceValidator.validate(track([sub(1, 3, [long])]), formatID: .stl)
        XCTAssertTrue(titles(issues).contains { $0.contains("Line too long") })
    }

    func testAmazonZeroHourStart() {
        // First cue at 01:00:00 → not zero-hour.
        let oneHour = 3600.0
        let issues = ConformanceValidator.validate(track([sub(oneHour, oneHour + 2, ["Hi"])]), formatID: .ttml_amazon)
        XCTAssertTrue(titles(issues).contains { $0.contains("zero hour") })
    }

    func testSCCLineLengthIsError() {
        let long = String(repeating: "x", count: 40)
        let issues = ConformanceValidator.validate(track([sub(1, 3, [long])]), formatID: .scc)
        let cpl = issues.first { $0.title.contains("Line too long") }
        XCTAssertEqual(cpl?.severity, .error, "SCC over-length is a hard error")
    }

    func testFormatsWithoutSpecReturnNoIssues() {
        let long = String(repeating: "x", count: 200)
        XCTAssertTrue(ConformanceValidator.validate(track([sub(1, 3, [long])]), formatID: .srt).isEmpty)
        XCTAssertTrue(ConformanceValidator.validate(track([sub(1, 3, [long])]), formatID: .ass).isEmpty)
    }

    func testEmptyCueFlagged() {
        let issues = ConformanceValidator.validate(track([sub(1, 3, ["   "])]), formatID: .webvtt)
        XCTAssertTrue(titles(issues).contains { $0.contains("Empty cues") })
    }

    // MARK: - Line counting is block-structure agnostic (Subtitle Editor bug)

    /// A cue edited in the Subtitle Editor used to store all lines in ONE
    /// TextBlock with embedded "\n". The line-count check must still flag it,
    /// exactly as it would a cue with one block per line.
    func testTooManyLinesCountsEmbeddedNewlines() {
        // Single block, three embedded lines → over Netflix's 2-line max.
        let oneBlockThreeLines = Subtitle(
            startTime: Timecode(totalFrames: 24, frameRate: fr),
            endTime:   Timecode(totalFrames: 96, frameRate: fr),
            textBlocks: [TextBlock(plainText: "a\nb\nc")])
        let t = [Track(name: "T", language: LanguageCode("en"), subtitles: [oneBlockThreeLines])]
        let issues = ConformanceValidator.validate(t, formatID: .ttml_netflix)
        XCTAssertTrue(titles(issues).contains { $0.contains("Too many lines") },
                      "embedded-newline lines must be counted, got \(titles(issues))")
    }

    func testTwoEmbeddedLinesIsNotFlagged() {
        let oneBlockTwoLines = Subtitle(
            startTime: Timecode(totalFrames: 24, frameRate: fr),
            endTime:   Timecode(totalFrames: 96, frameRate: fr),
            textBlocks: [TextBlock(plainText: "a\nb")])
        let t = [Track(name: "T", language: LanguageCode("en"), subtitles: [oneBlockTwoLines])]
        let issues = ConformanceValidator.validate(t, formatID: .ttml_netflix)
        XCTAssertFalse(titles(issues).contains { $0.contains("Too many lines") })
    }

    // MARK: - EBU STL frame rate (23.976/24/25/29.97/30; ARTE: 25 only)

    private func stlOptions(_ fr: FrameRate, arte: Bool) -> ExportOptions {
        var o = ExportOptions()
        o.sourceFrameRate = fr
        o.extra["stl_for_arte"] = arte ? "1" : "0"
        return o
    }

    func testSTLFrameRate25IsValid() {
        let t = track([sub(1, 3, ["Bonjour."])])
        for arte in [true, false] {
            let issues = ConformanceValidator.validate(t, formatID: .stl, options: stlOptions(.fps25, arte: arte))
            XCTAssertFalse(titles(issues).contains { $0.contains("frame rate") },
                           "25 fps must be valid (arte=\(arte)): \(titles(issues))")
        }
    }

    func testSTLGeneric30IsValidButArte30IsNot() {
        let t = track([sub(1, 3, ["Bonjour."])])
        let generic = ConformanceValidator.validate(t, formatID: .stl, options: stlOptions(.fps30, arte: false))
        XCTAssertFalse(titles(generic).contains { $0.contains("frame rate") }, "generic STL allows 30 fps")

        let arte = ConformanceValidator.validate(t, formatID: .stl, options: stlOptions(.fps30, arte: true))
        let issue = arte.first { $0.kind == .unsupportedFrameRate }
        XCTAssertNotNil(issue, "ARTE must reject 30 fps")
        XCTAssertEqual(issue?.severity, .error)
        XCTAssertTrue(issue?.cueNumbers.isEmpty == true, "frame-rate issue is whole-document")
    }

    func testSTL23_976And24And29_97AreNowValid() {
        // Expanded allow-list: STL23.01 / STL24.01 / STL30.01 DFC prefixes
        // cover 23.976, 24, and 29.97 (NDF/DF) respectively. These were
        // previously rejected but the importer already maps them, so the
        // conformance check is now aligned with the DFC prefixes.
        let t = track([sub(1, 3, ["Bonjour."])])
        for fr in [FrameRate.fps23_976, .fps24, .fps29_97_ndf, .fps29_97_df] {
            let issues = ConformanceValidator.validate(t, formatID: .stl, options: stlOptions(fr, arte: false))
            XCTAssertFalse(titles(issues).contains { $0.contains("frame rate") },
                           "generic STL must allow \(fr.rawValue) fps: \(titles(issues))")
        }
    }

    func testSTLArteRejectsNon25Rates() {
        let t = track([sub(1, 3, ["Bonjour."])])
        for fr in [FrameRate.fps23_976, .fps24, .fps29_97_ndf, .fps30] {
            let issues = ConformanceValidator.validate(t, formatID: .stl, options: stlOptions(fr, arte: true))
            XCTAssertEqual(issues.first?.kind, .unsupportedFrameRate,
                           "ARTE must reject \(fr.rawValue) fps")
            XCTAssertEqual(issues.first?.severity, .error)
        }
    }

    func testSTL50And60AreStillRejected() {
        // 50/60 fps have no DFC prefix and cannot be represented by EBU STL.
        let t = track([sub(1, 3, ["Bonjour."])])
        for fr in [FrameRate.fps50, .fps60, .fps48, .fps59_94_ndf] {
            let issues = ConformanceValidator.validate(t, formatID: .stl, options: stlOptions(fr, arte: false))
            XCTAssertEqual(issues.first?.kind, .unsupportedFrameRate,
                           "STL must reject \(fr.rawValue) fps")
        }
    }

    func testNonSTLFormatsIgnoreFrameRate() {
        // The STL-only frame-rate rule must not leak into other formats.
        let t = track([sub(1, 3, ["Bonjour."])])
        let issues = ConformanceValidator.validate(t, formatID: .ttml_netflix, options: stlOptions(.fps24, arte: true))
        XCTAssertFalse(titles(issues).contains { $0.contains("frame rate") })
    }

    // MARK: - DCP SMPTE ST 428-7 frame rate

    private func dcpOptions(_ fr: FrameRate) -> ExportOptions {
        var o = ExportOptions()
        o.sourceFrameRate = fr
        return o
    }

    func testDCPSMPTEStandardRatesAreValid() {
        let t = track([sub(1, 3, ["Hello."])])
        for fr in [FrameRate.fps24, .fps25, .fps30, .fps48, .fps50, .fps60] {
            let issues = ConformanceValidator.validate(t, formatID: .dcp_smpte, options: dcpOptions(fr))
            XCTAssertFalse(titles(issues).contains { $0.contains("frame rate") },
                           "DCP SMPTE must allow \(fr.rawValue) fps: \(titles(issues))")
        }
    }

    func testDCPSMPTEFractionalNTSCRatesAreValid() {
        let t = track([sub(1, 3, ["Hello."])])
        for fr in [FrameRate.fps23_976, .fps29_97_ndf, .fps29_97_df, .fps47_952, .fps59_94_ndf, .fps59_94_df] {
            let issues = ConformanceValidator.validate(t, formatID: .dcp_smpte, options: dcpOptions(fr))
            XCTAssertFalse(titles(issues).contains { $0.contains("frame rate") },
                           "DCP SMPTE must allow fractional \(fr.rawValue) fps: \(titles(issues))")
        }
    }

    // No current FrameRate enum case is outside the SMPTE allow-list, so
    // there's no "rejected" case to test for DCP SMPTE — every FrameRate
    // case is permitted. The reject path is exercised by DCP InterOp below.

    // MARK: - DCP InterOp (CineCanvas) frame rate — 24 fps only

    func testDCPInterOp24IsValid() {
        let t = track([sub(1, 3, ["Hello."])])
        let issues = ConformanceValidator.validate(t, formatID: .dcp_interop, options: dcpOptions(.fps24))
        XCTAssertFalse(titles(issues).contains { $0.contains("frame rate") },
                       "InterOp must allow 24 fps: \(titles(issues))")
    }

    func testDCPInterOpRejectsNon24Rates() {
        let t = track([sub(1, 3, ["Hello."])])
        for fr in [FrameRate.fps25, .fps30, .fps23_976, .fps50, .fps60, .fps48] {
            let issues = ConformanceValidator.validate(t, formatID: .dcp_interop, options: dcpOptions(fr))
            let issue = issues.first { $0.kind == .unsupportedFrameRate }
            XCTAssertNotNil(issue, "InterOp must reject \(fr.rawValue) fps")
            XCTAssertEqual(issue?.severity, .error)
            XCTAssertTrue(issue?.detail.contains("24 fps") == true,
                          "InterOp error should mention 24 fps: \(issue?.detail ?? "")")
        }
    }

    // MARK: - Kind

    func testIssuesCarryKind() {
        let long = String(repeating: "a", count: 50)
        let issues = ConformanceValidator.validate(track([sub(1, 3, [long])]), formatID: .ttml_netflix)
        XCTAssertEqual(issues.first { $0.kind == .lineTooLong }?.kind, .lineTooLong)
        // SCC over-length is an error, not just a warning.
        let sccIssues = ConformanceValidator.validate(track([sub(1, 3, [String(repeating: "x", count: 40)])]), formatID: .scc)
        XCTAssertEqual(sccIssues.first { $0.kind == .lineTooLong }?.severity, .error)
    }

    func testKindIsAutoFixable() {
        XCTAssertTrue(ConformanceKind.lineTooLong.isAutoFixable)
        XCTAssertTrue(ConformanceKind.tooManyLines.isAutoFixable)
        XCTAssertTrue(ConformanceKind.cueTooShort.isAutoFixable)
        XCTAssertTrue(ConformanceKind.cueTooLong.isAutoFixable)
        XCTAssertFalse(ConformanceKind.overlap.isAutoFixable)
        XCTAssertFalse(ConformanceKind.emptyCues.isAutoFixable)
        XCTAssertFalse(ConformanceKind.zeroHourStart.isAutoFixable)
        XCTAssertFalse(ConformanceKind.stlUnrepresentable.isAutoFixable)
    }

    // MARK: - Per-cue variant (line numbers)

    func testValidatePerCueEmitsOneIssuePerCueWithLineNumber() {
        // Cues 1 and 3 are over the 42-cpl Netflix limit; cue 2 is fine.
        let long = String(repeating: "a", count: 50)
        let t = track([
            sub(1, 3, [long]),
            sub(4, 6, ["ok"]),
            sub(7, 9, [long]),
        ])
        let issues = ConformanceValidator.validatePerCue(t, formatID: .ttml_netflix)
        let lineIssues = issues.filter { $0.kind == .lineTooLong }
        XCTAssertEqual(lineIssues.count, 2)
        XCTAssertEqual(lineIssues[0].cueNumbers, [1])
        XCTAssertEqual(lineIssues[1].cueNumbers, [3])
        // Each per-cue issue's cueNumbers holds exactly one entry.
        XCTAssertTrue(lineIssues.allSatisfy { $0.cueNumbers.count == 1 })
    }

    func testValidatePerCueSortedByLineNumber() {
        let long = String(repeating: "a", count: 50)
        let t = track([
            sub(1, 3, [long]),   // line 1: lineTooLong
            sub(3.05, 4, ["Over"]), // line 2: overlap (starts before cue 1 ends... actually cue 1 ends at 3s, cue 2 starts at 3.05 — no overlap. Let me make them overlap)
        ])
        // Use a clearer overlap: cue 2 starts at 2.5 while cue 1 ends at 3.
        let t2 = track([
            sub(1, 3, [long]),
            sub(2.5, 4, ["Over"]),
            sub(5, 7, [long]),
        ])
        let issues = ConformanceValidator.validatePerCue(t2, formatID: .ttml_netflix)
        // First issue should be for line 1, second for line 2, third for line 3.
        XCTAssertEqual(issues.first?.cueNumbers.first, 1)
        // Line 2 has the overlap issue (cue 2 starts before cue 1 ends).
        let overlap = issues.first { $0.kind == .overlap }
        XCTAssertEqual(overlap?.cueNumbers.first, 2)
        // _ means we don't care about t beyond this; silence unused warning.
        _ = t
    }

    func testValidatePerCueCueListShowsLineNumbers() {
        let long = String(repeating: "a", count: 50)
        let issues = ConformanceValidator.validatePerCue(track([sub(1, 3, [long])]), formatID: .ttml_netflix)
        let list = issues.first?.cueList ?? ""
        XCTAssertTrue(list.contains("Line"), "cueList should say 'Line(s)': \(list)")
        XCTAssertTrue(list.contains("1"), "cueList should contain the line number: \(list)")
    }

    // MARK: - formatsWithSpec

    func testFormatsWithSpecListsConformingFormats() {
        registerAllFormats()
        let specs = ConformanceValidator.formatsWithSpec()
        let ids = Set(specs.map(\.formatID))
        XCTAssertTrue(ids.contains(.stl))
        XCTAssertTrue(ids.contains(.scc))
        XCTAssertTrue(ids.contains(.ttml_netflix))
        XCTAssertTrue(ids.contains(.ttml_itunes))
        XCTAssertTrue(ids.contains(.ttml_amazon))
        XCTAssertTrue(ids.contains(.webvtt))
        // Formats without a strict spec are NOT listed.
        XCTAssertFalse(ids.contains(.srt))
        XCTAssertFalse(ids.contains(.ass))
    }

    func testSpecPublicAccessor() {
        XCTAssertNotNil(ConformanceValidator.spec(for: .stl))
        XCTAssertNil(ConformanceValidator.spec(for: .srt))
        XCTAssertEqual(ConformanceValidator.spec(for: .stl)?.displayName, "EBU STL")
    }

    // MARK: - applyFixes

    func testApplyFixesReWrapsOverLengthLines() {
        // Use a string with spaces so LineWrapper can break it.
        let long = (0..<10).map { _ in "word" }.joined(separator: " ")  // 49 chars, 10 words
        let t = track([sub(1, 3, [long])])
        let (fixed, count) = ConformanceValidator.applyFixes(t, formatID: .ttml_netflix)
        XCTAssertEqual(count, 1)
        XCTAssertLessThanOrEqual(fixed[0].subtitles[0].maxCPL, 42,
                                 "rewrapped line should fit within 42 cpl, got \(fixed[0].subtitles[0].maxCPL)")
    }

    func testApplyFixesExtendsShortDurations() {
        // Netflix min duration is 5/6 ≈ 0.833s. Cue is 0.1s.
        let t = track([sub(1.0, 1.1, ["Hi"])])
        let (fixed, count) = ConformanceValidator.applyFixes(t, formatID: .ttml_netflix)
        XCTAssertEqual(count, 1)
        let dur = fixed[0].subtitles[0].endTime.seconds - fixed[0].subtitles[0].startTime.seconds
        XCTAssertGreaterThanOrEqual(dur, 5.0 / 6.0 - 0.01)
    }

    /// Owner decision 2026-11-10: a pass over the whole track never shortens
    /// a cue that runs long — where it should end is a spotting call. It is
    /// shortened only when asked for.
    func testApplyFixesLeavesLongDurationsUnlessAsked() {
        // Netflix max duration is 7s. Cue is 9s.
        let t = track([sub(1.0, 10.0, ["Hi"])])
        let (untouched, none) = ConformanceValidator.applyFixes(t, formatID: .ttml_netflix)
        XCTAssertEqual(none, 0)
        XCTAssertEqual(untouched[0].subtitles[0].endTime, t[0].subtitles[0].endTime)

        let (fixed, count) = ConformanceValidator.applyFixes(t, formatID: .ttml_netflix, shortenLongCues: true)
        XCTAssertEqual(count, 1)
        let dur = fixed[0].subtitles[0].endTime.seconds - fixed[0].subtitles[0].startTime.seconds
        XCTAssertLessThanOrEqual(dur, 7.0 + 0.01)
    }

    /// Extending a short cue must stop short of the next one: the fix for one
    /// rule may not break another (overlap, minimum gap).
    func testApplyFixesNeverExtendsIntoTheNextCue() {
        // Netflix: min 5/6 s, gap 2 frames. Second cue starts 6 frames after
        // the first one starts.
        let a = Subtitle(startTime: Timecode(totalFrames: 24, frameRate: fr),
                         endTime: Timecode(totalFrames: 26, frameRate: fr),
                         textBlocks: [TextBlock(plainText: "Hi")])
        let b = Subtitle(startTime: Timecode(totalFrames: 30, frameRate: fr),
                         endTime: Timecode(totalFrames: 78, frameRate: fr),
                         textBlocks: [TextBlock(plainText: "Hello there.")])
        let t = [Track(name: "T", language: LanguageCode("en"), subtitles: [a, b])]
        let (fixed, _) = ConformanceValidator.applyFixes(t, formatID: .ttml_netflix)
        XCTAssertLessThanOrEqual(fixed[0].subtitles[0].endTime.totalFrames, 28,
                                 "must leave the 2-frame gap before the next cue")
        XCTAssertGreaterThanOrEqual(fixed[0].subtitles[0].endTime.totalFrames, 26,
                                    "and must never shorten the cue to get there")
    }

    /// A conformity fix changes line breaks and timing, nothing else: styling,
    /// flags and provenance all survive, and the result is one block per line.
    func testApplyFixesKeepsStylingAndEveryOtherField() {
        var s = Subtitle(
            startTime: Timecode(totalFrames: 24, frameRate: fr),
            endTime: Timecode(totalFrames: 96, frameRate: fr),
            textBlocks: [TextBlock(segments: [
                TextSegment(text: "I really never wanted to take ", style: []),
                TextSegment(text: "Casablanca", style: .italic),
                TextSegment(text: " away from him at all.", style: []),
            ])])
        s.useCustomPosition = true
        s.isAI = true
        s.spotNumber = 7
        let t = [Track(name: "T", language: LanguageCode("en"), subtitles: [s])]
        let (fixed, count) = ConformanceValidator.applyFixes(t, formatID: .ttml_netflix)
        XCTAssertEqual(count, 1)
        let out = fixed[0].subtitles[0]
        XCTAssertEqual(out.textBlocks.count, 2)
        XCTAssertFalse(out.textBlocks.contains { $0.plainText.contains("\n") })
        XCTAssertTrue(InlineStyling.markup(of: out.textBlocks).contains("<i>Casablanca</i>"))
        var expected = s
        expected.textBlocks = out.textBlocks
        XCTAssertEqual(out, expected)
    }

    /// Two speakers stay on two lines even when they would fit on one.
    func testApplyFixesKeepsSpeakersOnSeparateLines() {
        let t = track([sub(1, 4, ["- Are you coming?", "- yes, in a minute.", "- Good."])])
        let (fixed, _) = ConformanceValidator.applyFixes(t, formatID: .ttml_netflix)
        XCTAssertEqual(fixed[0].subtitles[0].plainText,
                       "- Are you coming?\n- yes, in a minute.\n- Good.",
                       "three speakers cannot be made to fit two lines by joining them")
    }

    /// After the fix, the check must be clean: every rate, many start frames,
    /// a frame-based minimum (DCP) and a seconds-based one (Netflix).
    func testApplyFixesReachesTheMinimumAtEveryRate() {
        for format in [FormatID.dcp_smpte, .ttml_netflix] {
            for rate in FrameRate.allCases {
                for start in stride(from: Int64(0), through: 2000, by: 13) {
                    let s = Subtitle(startTime: Timecode(totalFrames: start, frameRate: rate),
                                     endTime: Timecode(totalFrames: start + 3, frameRate: rate),
                                     textBlocks: [TextBlock(plainText: "Hi")])
                    let t = [Track(name: "T", language: LanguageCode("en"), subtitles: [s])]
                    let (fixed, _) = ConformanceValidator.applyFixes(t, formatID: format)
                    let stillShort = ConformanceValidator.validatePerCue(fixed, formatID: format)
                        .contains { $0.kind == .cueTooShort }
                    XCTAssertFalse(stillShort, "\(format) \(rate) start \(start)")
                }
            }
        }
    }

    func testApplyFixesPreservesCueID() {
        let long = String(repeating: "a", count: 50)
        let originalID = UUID()
        let s = Subtitle(
            id: originalID,
            startTime: Timecode(totalFrames: 24, frameRate: fr),
            endTime: Timecode(totalFrames: 72, frameRate: fr),
            textBlocks: [TextBlock(plainText: long)])
        let t = [Track(name: "T", language: LanguageCode("en"), subtitles: [s])]
        let (fixed, _) = ConformanceValidator.applyFixes(t, formatID: .ttml_netflix)
        XCTAssertEqual(fixed[0].subtitles[0].id, originalID)
    }

    func testApplyFixesNoOpOnCleanTrack() {
        let t = track([sub(1, 3, ["Hello."])])
        let (fixed, count) = ConformanceValidator.applyFixes(t, formatID: .ttml_netflix)
        XCTAssertEqual(count, 0)
        // Returns the original tracks when nothing changed.
        XCTAssertTrue(fixed.first?.subtitles.first?.plainText == "Hello.")
    }

    func testApplyFixesNormalizesSTLTypography() {
        // EBU STL: the em-dash and ellipsis are not in ISO 6937, but
        // normalizeForISO6937 maps them to representable equivalents.
        // applyFixes should normalize the text so the "Fix on Copy" button
        // brings the project text in line with what the export will write.
        let t = track([sub(1, 3, ["Hello — world…"])])
        let (fixed, count) = ConformanceValidator.applyFixes(t, formatID: .stl)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(fixed[0].subtitles[0].plainText, "Hello \u{2015} world...")
    }

    func testApplyFixesPreservesFrenchCurlyQuotesInSTL() {
        // Curly quotes and guillemets are in the ISO 6937 G2 set, so they
        // should pass through normalization unchanged — applyFixes must not
        // alter them.
        let french = "« l'été »"
        let t = track([sub(1, 3, [french])])
        let (fixed, count) = ConformanceValidator.applyFixes(t, formatID: .stl)
        XCTAssertEqual(count, 0, "French curly quotes and guillemets should not be changed")
        XCTAssertEqual(fixed[0].subtitles[0].plainText, french)
    }

    // MARK: - Frame rate mismatch (track vs detected video)

    /// Build a subtitle whose timecodes are at `frameRate` (seconds preserved).
    private func sub(at frameRate: FrameRate, _ startSec: Double, _ endSec: Double, _ lines: [String]) -> Subtitle {
        Subtitle(
            startTime: Timecode(totalFrames: Int64(startSec * frameRate.value), frameRate: frameRate),
            endTime:   Timecode(totalFrames: Int64(endSec * frameRate.value), frameRate: frameRate),
            textBlocks: lines.map { TextBlock(plainText: $0) }
        )
    }

    func testFrameRateMismatchFiresWhenTrackDiffersFromVideo() {
        // Track authored at 25 fps, video at 23.976 fps → mismatch warning.
        let t = [Track(name: "T", language: LanguageCode("en"),
                       subtitles: [sub(at: .fps25, 1, 3, ["Bonjour."])])]
        let issues = ConformanceValidator.validate(t, formatID: .ttml_netflix,
                                                  expectedFrameRate: .fps23_976)
        let mismatch = issues.first { $0.kind == .frameRateMismatch }
        XCTAssertNotNil(mismatch, "track 25 fps vs video 23.976 fps should warn")
        XCTAssertEqual(mismatch?.severity, .warning)
        XCTAssertTrue(mismatch?.cueNumbers.isEmpty == true, "mismatch is whole-document")
        XCTAssertTrue(mismatch?.title.contains("25") == true, "title should mention track rate: \(mismatch?.title ?? "")")
        XCTAssertTrue(mismatch?.title.contains("23.976") == true, "title should mention video rate: \(mismatch?.title ?? "")")
    }

    func testFrameRateMismatchSilentWhenRatesMatch() {
        let t = [Track(name: "T", language: LanguageCode("en"),
                       subtitles: [sub(at: .fps24, 1, 3, ["Bonjour."])])]
        let issues = ConformanceValidator.validate(t, formatID: .ttml_netflix,
                                                  expectedFrameRate: .fps24)
        XCTAssertNil(issues.first { $0.kind == .frameRateMismatch },
                     "no warning when track and video share the rate")
    }

    func testFrameRateMismatchSilentWhenNoVideoLoaded() {
        // No expectedFrameRate passed (nil) → no mismatch check.
        let t = [Track(name: "T", language: LanguageCode("en"),
                       subtitles: [sub(at: .fps25, 1, 3, ["Bonjour."])])]
        let issues = ConformanceValidator.validate(t, formatID: .ttml_netflix)
        XCTAssertNil(issues.first { $0.kind == .frameRateMismatch },
                     "no warning when no video is loaded (expectedFrameRate nil)")
    }

    func testFrameRateMismatchFiresForEveryFormat() {
        // The mismatch rule is format-agnostic — it warns for TTML, SRT, SCC,
        // DCP, etc., not just the frame-based STL/DCP allow-list formats.
        let t = [Track(name: "T", language: LanguageCode("en"),
                       subtitles: [sub(at: .fps25, 1, 3, ["Bonjour."])])]
        for fmt in [FormatID.ttml_netflix, .srt, .scc, .dcp_smpte, .stl, .webvtt] {
            guard ConformanceValidator.spec(for: fmt) != nil else { continue }
            let issues = ConformanceValidator.validate(t, formatID: fmt,
                                                      expectedFrameRate: .fps24)
            XCTAssertNotNil(issues.first { $0.kind == .frameRateMismatch },
                           "mismatch should fire for \(fmt.rawValue)")
        }
    }

    func testFrameRateMismatchUsesTrackRateNotExportOverride() {
        // The check reads the TRACK's rate, not opts.sourceFrameRate. Even
        // when the export override matches the video, a track at the wrong
        // rate must still warn.
        let t = [Track(name: "T", language: LanguageCode("en"),
                       subtitles: [sub(at: .fps25, 1, 3, ["Bonjour."])])]
        var opts = ExportOptions()
        opts.sourceFrameRate = .fps24   // export at 24 — matches video
        let issues = ConformanceValidator.validate(t, formatID: .ttml_netflix,
                                                  options: opts,
                                                  expectedFrameRate: .fps24)
        XCTAssertNotNil(issues.first { $0.kind == .frameRateMismatch },
                       "mismatch should fire on track rate (25), not export override (24)")
    }

    func testFrameRateMismatchAppearsInPerCueVariant() {
        let t = [Track(name: "T", language: LanguageCode("en"),
                       subtitles: [sub(at: .fps25, 1, 3, ["Bonjour."])])]
        let issues = ConformanceValidator.validatePerCue(t, formatID: .ttml_netflix,
                                                         expectedFrameRate: .fps24)
        let mismatch = issues.first { $0.kind == .frameRateMismatch }
        XCTAssertNotNil(mismatch, "per-cue variant should include the mismatch warning")
        XCTAssertEqual(mismatch?.severity, .warning)
        XCTAssertTrue(mismatch?.cueNumbers.isEmpty == true, "per-cue mismatch is still whole-document")
    }

    func testFrameRateMismatchIsNotAutoFixable() {
        XCTAssertFalse(ConformanceKind.frameRateMismatch.isAutoFixable)
    }

    // MARK: - All supported languages ISO 6937 coverage

    /// Every language AlphaSub ships in (fr/de/nl/es/pt/it) plus the other
    /// major European languages whose cues can flow through an EBU STL export
    /// must have their special characters representable in ISO 6937 — either
    /// directly (G2 single-byte or diacritic composition) or via the
    /// typography normalization table. This test catches any character the
    /// G2 table + normalization still misses.
    func testAllEuropeanLanguagesRepresentableInISO6937() {
        let languages: [(name: String, chars: String)] = [
            // AlphaSub's 6 shipped languages
            ("French",      "à â ç é è ê ë î ï ô ù û œ Œ Æ æ « » ¿ ¡ — – … ‘ ’ “ ” „ ‚ €"),
            ("German",      "ä ö ü ß Ä Ö Ü „ “ ‚ ‘ — – … € § ¶"),
            ("Dutch",       "é ë è ö ü ç Ĳ ĳ „ “ … €"),
            ("Spanish",     "á é í ó ú ñ ¿ ¡ « » — … €"),
            ("Portuguese",  "á â ã à ç é ê í ó ô õ ú « » — … €"),
            ("Italian",     "à è é ì ò ù « » — … €"),
            // Other major European languages that EBU STL can carry
            ("Czech",       "á č é ě í ó ř š ť ú ů ý ž Á Č É Ě Í Ó Ř Š Ť Ú Ů Ý Ž — …"),
            ("Polish",      "ą ć ę ł ń ó ś ź ż Ą Ć Ę Ł Ń Ó Ś Ź Ż — …"),
            ("Hungarian",   "á é í ó ö ő ú ü ű Á É Í Ó Ö Ő Ú Ü Ű — …"),
            ("Turkish",     "ç ğ ı İ ö ş ü Ç Ğ İ Ö Ş Ü — …"),
            ("Romanian",    "ă â î ș ț Ă Â Î Ș Ț — …"),
            ("Swedish",     "å ä ö Å Ä Ö — … €"),
            ("Danish",      "å æ ø Å Æ Ø — … €"),
            ("Norwegian",   "å æ ø Å Æ Ø — … €"),
            ("Finnish",     "å ä ö Å Ä Ö — …"),
            ("Icelandic",   "á é ð í ó ú þ ý æ ö Á É Ð Í Ó Ú Þ Ý Æ Ö — …"),
            ("Welsh",       "â ê î ô û ŵ ŷ Â Ê Î Ô Û Ŵ Ŷ — …"),
            ("Irish",       "á é í ó ú Á É Í Ó Ú — …"),
        ]
        for (name, chars) in languages {
            let unrep = EBUSTL.unrepresentable(in: chars)
            XCTAssertTrue(unrep.isEmpty,
                          "\(name): characters not representable in ISO 6937 after normalization: \(unrep.map { "'\($0)' U+\(String(format: "%04X", $0.unicodeScalars.first!.value))" }.joined(separator: ", "))")
        }
    }

    // MARK: - DCP cinema norms (issues #31 CPL 52, #33 min 15 frames)

    func testDCPSMPTELineTooLongAt52() {
        // 52 chars is fine; 53 trips the warning.
        let ok = String(repeating: "a", count: 52)
        let tooLong = String(repeating: "a", count: 53)
        XCTAssertFalse(titles(ConformanceValidator.validate(track([sub(1, 3, [ok])]), formatID: .dcp_smpte))
            .contains { $0.contains("Line too long") })
        XCTAssertTrue(titles(ConformanceValidator.validate(track([sub(1, 3, [tooLong])]), formatID: .dcp_smpte))
            .contains { $0.contains("Line too long") })
    }

    func testDCPSMPTEMinDuration15Frames() {
        // At 24 fps: 14 frames is too short, 15 frames is acceptable.
        let short = Subtitle(startTime: Timecode(totalFrames: 24, frameRate: fr),
                             endTime: Timecode(totalFrames: 24 + 14, frameRate: fr),
                             textBlocks: [TextBlock(plainText: "Hi.")])
        let okay = Subtitle(startTime: Timecode(totalFrames: 24, frameRate: fr),
                            endTime: Timecode(totalFrames: 24 + 15, frameRate: fr),
                            textBlocks: [TextBlock(plainText: "Hi.")])
        let shortIssues = ConformanceValidator.validate([Track(name: "T", language: "en", subtitles: [short])], formatID: .dcp_smpte)
        XCTAssertTrue(titles(shortIssues).contains { $0.contains("Cue too short") && $0.contains("15 frames") })
        let okIssues = ConformanceValidator.validate([Track(name: "T", language: "en", subtitles: [okay])], formatID: .dcp_smpte)
        XCTAssertFalse(titles(okIssues).contains { $0.contains("Cue too short") })
    }

    func testDCPInterOpSharesCinemaNorms() {
        let tooLong = String(repeating: "a", count: 53)
        XCTAssertTrue(titles(ConformanceValidator.validate(track([sub(1, 3, [tooLong])]), formatID: .dcp_interop))
            .contains { $0.contains("Line too long") })
    }

    func testDCPShortDurationIsAutoFixedToFifteenFrames() {
        // A 14-frame cue at 24 fps must be extendable to 15 frames — the fix
        // uses the frame-based minimum, not the (nil) seconds-based one.
        let short = Subtitle(startTime: Timecode(totalFrames: 24, frameRate: fr),
                             endTime: Timecode(totalFrames: 24 + 14, frameRate: fr),
                             textBlocks: [TextBlock(plainText: "Non.")])
        let input = [Track(name: "T", language: "en", subtitles: [short])]
        let (fixed, count) = ConformanceValidator.applyFixes(input, formatID: .dcp_smpte)
        XCTAssertEqual(count, 1, "the too-short DCP cue should be fixed")
        let dur = fixed[0].subtitles[0].endTime.totalFrames - fixed[0].subtitles[0].startTime.totalFrames
        XCTAssertGreaterThanOrEqual(dur, 15, "cue should reach the 15-frame minimum")
        // And the result no longer trips the conformance warning.
        XCTAssertFalse(titles(ConformanceValidator.validate(fixed, formatID: .dcp_smpte))
            .contains { $0.contains("Cue too short") })
    }

    // MARK: Resolve TTML — styling the file leaves out

    private func styled(_ start: Double, _ lines: [[TextSegment]]) -> Subtitle {
        Subtitle(
            startTime: Timecode(totalFrames: Int64(start * 24), frameRate: fr),
            endTime:   Timecode(totalFrames: Int64((start + 2) * 24), frameRate: fr),
            textBlocks: lines.map { TextBlock(segments: $0) }
        )
    }

    /// Resolve keeps one style per subtitle from a TTML, so the export writes
    /// a partly styled cue as plain text. That used to happen without a word;
    /// the check names the cues before the file is written.
    func testResolveTTMLWarnsAboutTheCuesWhoseStylingItLeavesOut() {
        let grey = TextColor(r: 0xf2, g: 0xf2, b: 0xf2)
        let red = TextColor(r: 0xff, g: 0, b: 0)
        let t = track([
            styled(1, [[TextSegment(text: "plain")]]),
            styled(4, [[TextSegment(text: "one "), TextSegment(text: "italic", style: .italic), TextSegment(text: " word")]]),
            styled(7, [[TextSegment(text: "italic line", style: .italic)], [TextSegment(text: "plain line")]]),
            styled(10, [[TextSegment(text: "JOHN:", color: red), TextSegment(text: " hello")]]),
            styled(13, [[TextSegment(text: "bold all through", style: .bold)]]),
            // Carried whole on the <p>: nothing to report.
            styled(16, [[TextSegment(text: "all italic", style: .italic, color: grey)],
                        [TextSegment(text: "both lines", style: .italic, color: grey)]]),
            styled(19, [[TextSegment(text: "two", style: .italic), TextSegment(text: " "),
                         TextSegment(text: "italic runs", style: .italic)]]),
        ])

        let issues = ConformanceValidator.validate(t, formatID: .ttml_davinci)
        let issue = issues.first { $0.kind == .styleNotCarried }
        XCTAssertEqual(issue?.cueNumbers, [2, 3, 4, 5])
        XCTAssertEqual(issue?.severity, .warning)
        XCTAssertEqual(issue?.fix.contains("SRT"), true, "the way to keep the styling is named")
        XCTAssertFalse(ConformanceKind.styleNotCarried.isAutoFixable)

        let perCue = ConformanceValidator.validatePerCue(t, formatID: .ttml_davinci)
            .filter { $0.kind == .styleNotCarried }
        XCTAssertEqual(perCue.map(\.cueNumbers), [[2], [3], [4], [5]])
    }

    /// The warning is about what Resolve's reader does, not about TTML: the
    /// other TTML exports write spans and keep the styling.
    func testOnlyTheResolveTTMLCarriesTheStylingWarning() {
        let t = track([styled(1, [[TextSegment(text: "one "), TextSegment(text: "italic", style: .italic)]])])
        for format in [FormatID.ttml, .ttml_netflix, .ttml_itunes, .ttml_amazon, .webvtt] {
            XCTAssertNil(ConformanceValidator.validate(t, formatID: format).first { $0.kind == .styleNotCarried },
                         "\(format.rawValue)")
            XCTAssertNil(ConformanceValidator.validatePerCue(t, formatID: format).first { $0.kind == .styleNotCarried },
                         "\(format.rawValue)")
        }
    }

    /// The check and the export read one decision, so a cue is reported
    /// exactly when its styling is missing from the file.
    func testTheWarningNamesExactlyTheCuesTheExportSimplifies() throws {
        let grey = TextColor(r: 0xf2, g: 0xf2, b: 0xf2)
        let cues = [
            styled(1, [[TextSegment(text: "one "), TextSegment(text: "italic", style: .italic)]]),
            styled(4, [[TextSegment(text: "whole", style: .italic, color: grey)]]),
        ]
        var o = ExportOptions(); o.sourceFrameRate = fr
        let xml = String(data: try DaVinciTTMLExporter.export(track(cues), options: o), encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("tts:color=\"#ffffff\" tts:fontSize=\"55px\">one italic</p>"), xml)
        XCTAssertTrue(xml.contains("tts:color=\"#f2f2f2\" tts:fontSize=\"55px\" tts:fontStyle=\"italic\">whole</p>"), xml)
        XCTAssertEqual(ConformanceValidator.validate(track(cues), formatID: .ttml_davinci)
                        .first { $0.kind == .styleNotCarried }?.cueNumbers, [1])
    }
}
