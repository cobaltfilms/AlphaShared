import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

final class SRTFormatTests: XCTestCase {

    // MARK: - Basic Parsing

    func testParseSimpleSRT() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:04,000
        Hello world

        2
        00:00:05,000 --> 00:00:08,500
        Second subtitle line

        """

        let data = srt.data(using: .utf8)!
        let tracks = try SRTImporter.import(data)

        XCTAssertEqual(tracks.count, 1)
        let track = tracks[0]
        XCTAssertEqual(track.subtitles.count, 2)

        let sub1 = track.subtitles[0]
        XCTAssertEqual(sub1.plainText, "Hello world")
        XCTAssertEqual(sub1.startTime.seconds, 1.0, accuracy: 0.001)

        let sub2 = track.subtitles[1]
        XCTAssertEqual(sub2.plainText, "Second subtitle line")
        XCTAssertEqual(sub2.endTime.seconds, 8.5, accuracy: 0.02)
    }

    /// Regression: SSA/ASS override tags (e.g. `{\an2}` numpad alignment, `{\i1}`
    /// inline italics) must be consumed — never left as literal text — and their
    /// positioning/styling reflected on the cue. Many subtitle files prefix every
    /// line with `{\an2}` (bottom-centre, the default).
    func testParseSRTStripsASSOverrideTags() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:04,000
        {\\an2}It's kind of you
        to come pick me up.

        2
        00:00:05,000 --> 00:00:08,500
        {\\an8}{\\i1}Top italic line{\\i0}

        3
        00:00:09,000 --> 00:00:10,000
        {\\an1}Bottom left.

        """

        let tracks = try SRTImporter.import(srt.data(using: .utf8)!)
        let subs = tracks[0].subtitles
        XCTAssertEqual(subs.count, 3)

        // {\an2} stripped, text intact across both lines, bottom-centre default.
        XCTAssertEqual(subs[0].plainText, "It's kind of you\nto come pick me up.")
        XCTAssertFalse(subs[0].plainText.contains("{"))
        XCTAssertEqual(subs[0].verticalPosition, .safeArea(.bottom))
        XCTAssertEqual(subs[0].alignment, .center)

        // {\an8} → top-centre; {\i1}…{\i0} → the run is italic, tags gone.
        XCTAssertEqual(subs[1].plainText, "Top italic line")
        XCTAssertEqual(subs[1].verticalPosition, .safeArea(.top))
        XCTAssertTrue(subs[1].textBlocks.first?.segments.first?.style.contains(.italic) ?? false)

        // {\an1} → bottom-left.
        XCTAssertEqual(subs[2].plainText, "Bottom left.")
        XCTAssertEqual(subs[2].horizontalPosition, .leftAligned)
        XCTAssertEqual(subs[2].alignment, .left)
    }

    /// Regression: {\anN} position tags are an SSA/ASS extension that DaVinci
    /// Resolve and Premiere render as literal on-screen text. They must be OFF
    /// by default on export, and only emitted when explicitly opted in.
    func testExportPositionTagsAreOptIn() throws {
        // Cues carrying non-default positions (top-centre and bottom-left).
        let srt = """
        1
        00:00:01,000 --> 00:00:04,000
        {\\an8}Top line.

        2
        00:00:05,000 --> 00:00:08,000
        {\\an1}Bottom left.

        """
        let tracks = try SRTImporter.import(srt.data(using: .utf8)!)

        // Default: no position tags in the output.
        let plainData = try SRTExporter.export(tracks, options: ExportOptions(includeBOM: false))
        let plain = String(data: plainData, encoding: .utf8)!
        XCTAssertFalse(plain.contains("{\\an"), "Position tags must be omitted by default:\n\(plain)")
        XCTAssertTrue(plain.contains("Top line."))
        XCTAssertTrue(plain.contains("Bottom left."))

        // Opt in: tags reappear for the non-default positions.
        var opts = ExportOptions(includeBOM: false)
        opts.extra["srt_position_tags"] = "true"
        let taggedData = try SRTExporter.export(tracks, options: opts)
        let tagged = String(data: taggedData, encoding: .utf8)!
        XCTAssertTrue(tagged.contains("{\\an8}Top line."), "Top-centre tag expected:\n\(tagged)")
        XCTAssertTrue(tagged.contains("{\\an1}Bottom left."), "Bottom-left tag expected:\n\(tagged)")
    }

    /// Regression: a missing blank line between cues must not sweep the next
    /// cue's index number into the previous cue's text as an extra line.
    func testParseSRTWithoutBlankSeparators() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:04,000
        Hello world
        2
        00:00:05,000 --> 00:00:08,500
        Second subtitle line
        """

        let data = srt.data(using: .utf8)!
        let tracks = try SRTImporter.import(data)
        let track = tracks[0]

        XCTAssertEqual(track.subtitles.count, 2)
        XCTAssertEqual(track.subtitles[0].plainText, "Hello world")
        XCTAssertEqual(track.subtitles[0].textBlocks.count, 1, "Next index leaked as a 3rd line")
        XCTAssertEqual(track.subtitles[1].plainText, "Second subtitle line")
    }

    /// Two-line cue followed immediately (no blank line) by the next cue.
    func testParseSRTMultilineNoBlankSeparator() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:04,000
        Line one
        Line two
        2
        00:00:05,000 --> 00:00:08,500
        Next
        """

        let tracks = try SRTImporter.import(srt.data(using: .utf8)!)
        let subs = tracks[0].subtitles
        XCTAssertEqual(subs.count, 2)
        XCTAssertEqual(subs[0].textBlocks.count, 2)
        XCTAssertEqual(subs[0].textBlocks.map(\.plainText), ["Line one", "Line two"])
        XCTAssertEqual(subs[1].plainText, "Next")
    }

    /// Regression: two-line text cues with no blank separator
    /// between them must not sweep the next cue's index number into the text.
    func testParseSRTTwoLineTextNoBlankSeparator() throws {
        let srt = """
        1
        01:12:04,250 --> 01:12:08,500
        Well done!
        Today, the boat is 18 years old.
        2
        01:12:19,500 --> 01:12:23,041
        Hi! Where are you?
        Did you find the keys?
        3
        01:12:23,416 --> 01:12:27,541
        The shutters were open this morning,
        was it you who forgot to close them?
        """

        let tracks = try SRTImporter.import(srt.data(using: .utf8)!)
        let subs = tracks[0].subtitles
        XCTAssertEqual(subs.count, 3)
        XCTAssertEqual(subs[0].plainText, "Well done!\nToday, the boat is 18 years old.")
        XCTAssertEqual(subs[1].plainText, "Hi! Where are you?\nDid you find the keys?")
        XCTAssertEqual(subs[2].plainText, "The shutters were open this morning,\nwas it you who forgot to close them?")
    }

    /// Subtitle text that IS a standalone number must not be treated as a cue index.
    func testParseSRTStandaloneNumberAsText() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:04,000
        3

        2
        00:00:05,000 --> 00:00:08,000
        Hello

        3
        00:00:10,000 --> 00:00:12,000
        1984

        4
        00:00:13,000 --> 00:00:15,000
        Chapter
        7
        """

        let data = srt.data(using: .utf8)!
        let tracks = try SRTImporter.import(data)
        let subs = tracks[0].subtitles
        XCTAssertEqual(subs.count, 4)
        XCTAssertEqual(subs[0].plainText, "3")
        XCTAssertEqual(subs[2].plainText, "1984")
        XCTAssertEqual(subs[3].plainText, "Chapter\n7")
    }

    /// Regression: orphan index at end of file (no following timecode) is
    /// silently discarded — it's a dangling cue index, not subtitle text.
    func testParseSRTTrailingOrphanIndex() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:04,000
        Hello world

        2
        00:00:05,000 --> 00:00:08,500
        Second subtitle line

        3
        """

        let data = srt.data(using: .utf8)!
        let tracks = try SRTImporter.import(data)
        let subs = tracks[0].subtitles
        XCTAssertEqual(subs.count, 2)
        XCTAssertEqual(subs[0].plainText, "Hello world")
        XCTAssertEqual(subs[1].plainText, "Second subtitle line")
    }

    /// When a cue index is separated from its timecode by a blank line, the
    /// index forms its own group (no timecode) and is discarded. The timecode
    /// group becomes a valid cue without an index.
    func testParseSRTIndexSeparatedFromTimecodeByBlankLine() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:04,000
        Hello world

        2

        00:00:05,000 --> 00:00:08,500
        Second line
        """

        let data = srt.data(using: .utf8)!
        let tracks = try SRTImporter.import(data)
        let subs = tracks[0].subtitles
        XCTAssertEqual(subs.count, 2)
        XCTAssertEqual(subs[0].plainText, "Hello world")
        XCTAssertEqual(subs[1].plainText, "Second line")
    }

    /// Regression (user-reported): a stray blank line between the NEXT cue's
    /// index and its timecode — with no blank line before the index — must not
    /// sweep that index into the previous cue's text as a third line.
    func testParseSRTBlankBetweenIndexAndTimecode() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:04,000
        Line one
        Line two
        2

        00:00:05,000 --> 00:00:08,000
        Next
        """

        let tracks = try SRTImporter.import(srt.data(using: .utf8)!)
        let subs = tracks[0].subtitles
        XCTAssertEqual(subs.count, 2)
        XCTAssertEqual(subs[0].textBlocks.count, 2, "Next cue's index leaked as a 3rd line")
        XCTAssertEqual(subs[0].plainText, "Line one\nLine two")
        XCTAssertEqual(subs[1].plainText, "Next")
    }

    // MARK: - Italic/Bold Parsing

    func testParseItalicSRT() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:04,000
        <i>When the storm came, my sister,</i>

        """

        let data = srt.data(using: .utf8)!
        let tracks = try SRTImporter.import(data)
        let sub = tracks[0].subtitles[0]

        XCTAssertEqual(sub.textBlocks.count, 1)
        let segment = sub.textBlocks[0].segments[0]
        XCTAssertTrue(segment.style.contains(TextStyle.italic))
        XCTAssertEqual(segment.text, "When the storm came, my sister,")
    }

    func testParseBoldItalicSRT() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:04,000
        <b>Bold</b> and <i>italic</i> text

        """

        let data = srt.data(using: .utf8)!
        let tracks = try SRTImporter.import(data)
        let segments = tracks[0].subtitles[0].textBlocks[0].segments

        XCTAssertEqual(segments.count, 4)
        XCTAssertTrue(segments[0].style.contains(TextStyle.bold))
        XCTAssertEqual(segments[0].text, "Bold")
        XCTAssertTrue(segments[2].style.contains(TextStyle.italic))
        XCTAssertEqual(segments[2].text, "italic")
    }

    // MARK: - Multi-line subtitles

    func testParseMultiLineSRT() throws {
        let srt = """
        1
        00:00:12,240 --> 00:00:16,600
        <i>When the storm came, my sister,</i>
        <i>Héloïse Varnier, asked to sail home</i>

        """

        let data = srt.data(using: .utf8)!
        let tracks = try SRTImporter.import(data)
        let sub = tracks[0].subtitles[0]

        XCTAssertEqual(sub.textBlocks.count, 2)
        XCTAssertTrue(sub.textBlocks[0].segments[0].style.contains(TextStyle.italic))
        XCTAssertTrue(sub.textBlocks[1].segments[0].style.contains(TextStyle.italic))
    }

    // MARK: - Numeric text not mistaken for index

    func testNumericTextNotTreatedAsIndex() throws {
        let srt = """
        1
        00:00:01,000 --> 00:00:04,000
        Room 7
        is downstairs

        2
        00:00:05,000 --> 00:00:08,000
        He was born in 1984

        """
        let data = srt.data(using: .utf8)!
        let tracks = try SRTImporter.import(data)
        XCTAssertEqual(tracks[0].subtitles.count, 2)
        XCTAssertEqual(tracks[0].subtitles[0].plainText, "Room 7\nis downstairs")
        XCTAssertEqual(tracks[0].subtitles[1].plainText, "He was born in 1984")
    }

    // MARK: - Real-world files (private samples)

    func testParseRealSRTSamples() throws {
        // Every SRT in the private samples' srt/ folder (skips without it).
        let srtFiles = try FileManager.default.contentsOfDirectory(at: PrivateFixtures.requireSample("srt"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "srt" }

        XCTAssertFalse(srtFiles.isEmpty, "No SRT samples found in the private samples' srt/ folder")

        for fileURL in srtFiles {
            let data = try Data(contentsOf: fileURL)
            let tracks = try SRTImporter.import(data)
            XCTAssertFalse(tracks.isEmpty, "Failed to import \(fileURL.lastPathComponent)")
            XCTAssertFalse(tracks[0].subtitles.isEmpty, "No subtitles in \(fileURL.lastPathComponent)")

            let subCount = tracks[0].subtitles.count
            print("  ✓ \(fileURL.lastPathComponent): \(subCount) subtitles")
        }
    }

    // MARK: - Round-trip Tests

    func testRoundTrip() throws {
        let original = """
        1
        00:00:01,000 --> 00:00:04,000
        Hello <b>bold</b> world

        2
        00:00:05,000 --> 00:00:08,500
        <i>Second line</i>

        """

        // Import
        let data = original.data(using: .utf8)!
        let tracks = try SRTImporter.import(data)

        // Export
        let exportedData = try SRTExporter.export(tracks, options: ExportOptions(includeBOM: false))
        let exported = String(data: exportedData, encoding: .utf8)!

        // Re-import
        let roundTripped = try SRTImporter.import(exportedData)

        // Compare
        XCTAssertEqual(tracks[0].subtitles.count, roundTripped[0].subtitles.count)
        for (original, rt) in zip(tracks[0].subtitles, roundTripped[0].subtitles) {
            XCTAssertEqual(original.plainText, rt.plainText)
        }
    }

    func testRoundTripWithRealSRTSamples() throws {
        let srtFiles = try FileManager.default.contentsOfDirectory(at: PrivateFixtures.requireSample("srt"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "srt" }

        for fileURL in srtFiles {
            let data = try Data(contentsOf: fileURL)
            let tracks = try SRTImporter.import(data)

            // Export round-trip
            let exportedData = try SRTExporter.export(tracks, options: ExportOptions(includeBOM: false))
            let roundTripped = try SRTImporter.import(exportedData)

            XCTAssertEqual(tracks[0].subtitles.count, roundTripped[0].subtitles.count,
                "Subtitle count mismatch for \(fileURL.lastPathComponent)")
        }
    }

    // MARK: - Encoding Tests

    func testSRTWithBOM() throws {
        let text = "1\n00:00:01,000 --> 00:00:04,000\nHello\n\n"
        var data = Data()
        data.append(contentsOf: [0xEF, 0xBB, 0xBF]) // UTF-8 BOM
        data.append(text.data(using: .utf8)!)

        let tracks = try SRTImporter.import(data)
        XCTAssertEqual(tracks[0].subtitles.first?.plainText, "Hello")
    }

    func testSRTWithCRLF() throws {
        let srt = "1\r\n00:00:01,000 --> 00:00:04,000\r\nHello\r\n\r\n"
        let data = srt.data(using: .utf8)!
        let tracks = try SRTImporter.import(data)
        XCTAssertEqual(tracks[0].subtitles.first?.plainText, "Hello")
    }

    // MARK: - Millisecond stamps

    /// A stamp is a frame boundary written in milliseconds, and writers
    /// truncate: frame 16 of 24 is 666.67 ms, written `,666`. Flooring put it
    /// on frame 15, so a 24 fps file lost a frame on nearly half its stamps.
    func testMillisecondStampsLandOnTheNearestFrame() throws {
        let srt = """
        1
        01:03:11,666 --> 01:03:13,750
        the tide was coming in

        2
        01:03:14,083 --> 01:03:16,541
        and the nets were dry

        3
        01:03:21,958 --> 01:03:24,375
        it's early, it's late,

        """
        let track = try XCTUnwrap(SRTImporter.import(Data(srt.utf8),
                                                     options: ImportOptions(targetFrameRate: .fps24)).first)
        let frames = track.subtitles.map { [$0.startTime.components.3, $0.endTime.components.3] }
        XCTAssertEqual(frames, [[16, 18], [2, 13], [23, 9]])
        XCTAssertEqual(track.subtitles[0].startTime.totalFrames, (3600 + 3 * 60 + 11) * 24 + 16)
    }

    /// The same holds at a 1000/1001 rate, where no stamp is ever exact.
    func testMillisecondStampsLandOnTheNearestFrameAt23976() throws {
        let fr = FrameRate.fps23_976
        // Frames 1000…1003, each written as its truncated millisecond time.
        let stamps = (1000...1003).map { Int(Double($0) * 1001.0 / 24.0) }
        func srtTime(_ ms: Int) -> String {
            String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
        }
        let srt = "1\n\(srtTime(stamps[0])) --> \(srtTime(stamps[1]))\nA\n\n2\n\(srtTime(stamps[2])) --> \(srtTime(stamps[3]))\nB\n\n"
        let track = try XCTUnwrap(SRTImporter.import(Data(srt.utf8),
                                                     options: ImportOptions(targetFrameRate: fr)).first)
        XCTAssertEqual(track.subtitles.flatMap { [$0.startTime.totalFrames, $0.endTime.totalFrames] },
                       [1000, 1001, 1002, 1003])
    }
}
