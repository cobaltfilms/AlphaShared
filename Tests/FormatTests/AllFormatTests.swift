import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

final class EBUSTLFormatTests: XCTestCase {

    func testCanImportValidSTL() throws {
        let stlFiles = try FileManager.default.contentsOfDirectory(at: PrivateFixtures.requireSample("stl"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "stl" }

        for fileURL in stlFiles {
            let data = try Data(contentsOf: fileURL)
            XCTAssertTrue(EBUSTLImporter.canImport(data), "Should detect STL: \(fileURL.lastPathComponent)")
        }
    }

    func testCannotImportNonSTL() {
        let nonSTL = "1\n00:00:01,000 --> 00:00:04,000\nHello\n\n".data(using: .utf8)!
        XCTAssertFalse(EBUSTLImporter.canImport(nonSTL))
    }

    func testImportSTLSample() throws {
        let stlFiles = try FileManager.default.contentsOfDirectory(at: PrivateFixtures.requireSample("stl"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "stl" }

        for fileURL in stlFiles {
            let data = try Data(contentsOf: fileURL)
            let tracks = try EBUSTLImporter.import(data)
            XCTAssertEqual(tracks.count, 1, "Should return 1 track for \(fileURL.lastPathComponent)")
        }
    }
}

final class WebVTTFormatTests: XCTestCase {

    func testParseSimpleVTT() throws {
        let vtt = """
        WEBVTT

        1
        00:00:01.000 --> 00:00:04.000
        Hello world

        2
        00:00:05.000 --> 00:00:08.500
        Second subtitle

        """

        let data = vtt.data(using: .utf8)!
        let tracks = try WebVTTImporter.import(data)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].subtitles.count, 2)
        XCTAssertEqual(tracks[0].subtitles[0].plainText, "Hello world")
        XCTAssertEqual(tracks[0].subtitles[1].plainText, "Second subtitle")
    }

    func testParseVTTWithCueIDs() throws {
        let vtt = """
        WEBVTT

        intro-1
        00:00:01.000 --> 00:00:04.000
        Hello world

        """

        let data = vtt.data(using: .utf8)!
        let tracks = try WebVTTImporter.import(data)
        XCTAssertEqual(tracks[0].subtitles.count, 1)
        XCTAssertEqual(tracks[0].subtitles[0].plainText, "Hello world")
    }

    func testParseVTTWithItalic() throws {
        let vtt = """
        WEBVTT

        1
        00:00:01.000 --> 00:00:04.000
        <i>When the storm came, my sister,</i>

        """

        let data = vtt.data(using: .utf8)!
        let tracks = try WebVTTImporter.import(data)
        let sub = tracks[0].subtitles[0]
        XCTAssertTrue(sub.textBlocks[0].segments[0].style.contains(TextStyle.italic))
    }

    func testParseVTTWithBoldItalic() throws {
        let vtt = """
        WEBVTT

        1
        00:00:01.000 --> 00:00:04.000
        <b>Bold</b> and <i>italic</i> text

        """

        let data = vtt.data(using: .utf8)!
        let tracks = try WebVTTImporter.import(data)
        let segments = tracks[0].subtitles[0].textBlocks[0].segments
        XCTAssertEqual(segments.count, 4)
        XCTAssertTrue(segments[0].style.contains(TextStyle.bold))
        XCTAssertEqual(segments[0].text, "Bold")
        XCTAssertTrue(segments[2].style.contains(TextStyle.italic))
        XCTAssertEqual(segments[2].text, "italic")
    }

    func testCanImportVTT() {
        let vtt = "WEBVTT\n\n1\n00:00:01.000 --> 00:00:04.000\nHello\n".data(using: .utf8)!
        XCTAssertTrue(WebVTTImporter.canImport(vtt))
    }

    func testCannotImportNonVTT() {
        let srt = "1\n00:00:01,000 --> 00:00:04,000\nHello\n".data(using: .utf8)!
        XCTAssertFalse(WebVTTImporter.canImport(srt))
    }

    func testRoundTripVTT() throws {
        let vtt = """
        WEBVTT

        1
        00:00:01.000 --> 00:00:04.000
        Hello <b>bold</b> world

        2
        00:00:05.000 --> 00:00:08.500
        <i>Second line</i>

        """

        let data = vtt.data(using: .utf8)!
        let tracks = try WebVTTImporter.import(data)

        let exportedData = try WebVTTExporter.export(tracks, options: ExportOptions(includeBOM: false, extra: [:]))
        let roundTripped = try WebVTTImporter.import(exportedData)

        XCTAssertEqual(tracks[0].subtitles.count, roundTripped[0].subtitles.count)
        for (orig, rt) in zip(tracks[0].subtitles, roundTripped[0].subtitles) {
            XCTAssertEqual(orig.plainText, rt.plainText)
        }
    }

    func testExportVTT() throws {
        let track = Track(
            name: "Test Track",
            language: "en",
            subtitles: [
                Subtitle(
                    startTime: Timecode.fromSeconds(1.0, frameRate: .fps25),
                    endTime: Timecode.fromSeconds(4.0, frameRate: .fps25),
                    textBlocks: [TextBlock(segments: [TextSegment(text: "Hello world", style: [])])]
                )
            ],
            formatOrigin: "webvtt"
        )

        let data = try WebVTTExporter.export([track])
        let str = String(data: data, encoding: .utf8)!
        XCTAssertTrue(str.hasPrefix("WEBVTT"))
        XCTAssertTrue(str.contains("00:00:01.000"))
        XCTAssertTrue(str.contains("Hello world"))
    }
}

final class TTMLFormatTests: XCTestCase {

    func testParseSimpleTTML() throws {
        let ttml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tt xmlns="http://www.w3.org/ns/ttml"
            xmlns:ttp="http://www.w3.org/ns/ttml#parameter"
            ttp:frameRate="25" xml:lang="en">
          <body>
            <div>
              <p begin="00:00:01.000" end="00:00:04.000">Hello world</p>
              <p begin="00:00:05.000" end="00:00:08.500">Second subtitle</p>
            </div>
          </body>
        </tt>
        """

        let data = ttml.data(using: .utf8)!
        let tracks = try TTMLImporter.import(data)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].subtitles.count, 2)
        XCTAssertEqual(tracks[0].subtitles[0].plainText, "Hello world")
    }

    func testCanImportTTML() {
        let ttml = "<?xml version=\"1.0\"?><tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div><p begin=\"0s\" end=\"5s\">Test</p></div></body></tt>".data(using: .utf8)!
        XCTAssertTrue(TTMLImporter.canImport(ttml))
    }

    func testCannotImportNonTTML() {
        let srt = "1\n00:00:01,000 --> 00:00:04,000\nHello\n".data(using: .utf8)!
        XCTAssertFalse(TTMLImporter.canImport(srt))
    }

    func testTTMLWithItalic() throws {
        let ttml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:tts="http://www.w3.org/ns/ttml#styling">
          <body>
            <div>
              <p begin="00:00:01.000" end="00:00:04.000">
                <span tts:fontStyle="italic">When the storm came, my sister,</span>
              </p>
            </div>
          </body>
        </tt>
        """

        let data = ttml.data(using: .utf8)!
        let tracks = try TTMLImporter.import(data)
        XCTAssertEqual(tracks[0].subtitles.count, 1)
    }

    func testTTMLWithBrTag() throws {
        let ttml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:tts="http://www.w3.org/ns/ttml#styling">
          <body>
            <div>
              <p begin="01:02:10.041" end="01:02:18.375">Ville côtière de Saint-Aubé<br/>Norvège</p>
              <p begin="01:00:55.000" end="01:00:57.000">Premier tour,<br/>second tour.</p>
            </div>
          </body>
        </tt>
        """

        let data = ttml.data(using: .utf8)!
        let tracks = try TTMLImporter.import(data)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].subtitles.count, 2)
        let first = tracks[0].subtitles[0]
        XCTAssertEqual(first.textBlocks.count, 2, "Should have two text blocks for the two lines")
        XCTAssertEqual(first.textBlocks[0].plainText, "Ville côtière de Saint-Aubé")
        XCTAssertEqual(first.textBlocks[1].plainText, "Norvège")

        let second = tracks[0].subtitles[1]
        XCTAssertEqual(second.textBlocks.count, 2)
        XCTAssertEqual(second.textBlocks[0].plainText, "Premier tour,")
        XCTAssertEqual(second.textBlocks[1].plainText, "second tour.")
    }

    func testExportTTML() throws {
        let track = Track(
            name: "Test Track",
            language: "en",
            subtitles: [
                Subtitle(
                    startTime: Timecode.fromSeconds(1.0, frameRate: .fps25),
                    endTime: Timecode.fromSeconds(4.0, frameRate: .fps25),
                    textBlocks: [TextBlock(segments: [TextSegment(text: "Hello world", style: [])])]
                )
            ],
            formatOrigin: "ttml"
        )

        let data = try TTMLExporter.export([track])
        let str = String(data: data, encoding: .utf8)!
        XCTAssertTrue(str.contains("http://www.w3.org/ns/ttml"))
        XCTAssertTrue(str.contains("00:00:01.000"))
        XCTAssertTrue(str.contains("Hello world"))
    }
}

final class DCPSMPTEFormatTests: XCTestCase {

    func testCanImportDCPSMPTE() {
        let xml = "<?xml version=\"1.0\"?><SubtitleReel xmlns=\"http://www.smpte-ra.org/schemas/428-7/2014/DCST\"><SubtitleList></SubtitleList></SubtitleReel>".data(using: .utf8)!
        XCTAssertTrue(DCPSMPTEImporter.canImport(xml))
    }

    func testCannotImportNonDCP() {
        let srt = "1\n00:00:01,000 --> 00:00:04,000\nHello\n".data(using: .utf8)!
        XCTAssertFalse(DCPSMPTEImporter.canImport(srt))
    }

    func testImportDCPSMPTESample() throws {
        let xmlFiles = try FileManager.default.contentsOfDirectory(at: PrivateFixtures.requireSample("dcp_xml"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "xml" }

        for fileURL in xmlFiles {
            let data = try Data(contentsOf: fileURL)
            if DCPSMPTEImporter.canImport(data) {
                let tracks = try DCPSMPTEImporter.import(data)
                XCTAssertEqual(tracks.count, 1)
                XCTAssertFalse(tracks[0].subtitles.isEmpty, "Should parse subtitles from \(fileURL.lastPathComponent)")

                let track = tracks[0]
                XCTAssertFalse(track.metadata["dcp_font_id"]?.isEmpty ?? true, "Should extract font ID from \(fileURL.lastPathComponent)")
            }
        }
    }

    func testExportDCPSMPTE() throws {
        let track = Track(
            name: "Test Film",
            language: "en",
            subtitles: [
                Subtitle(
                    startTime: Timecode(h: 0, m: 0, s: 13, f: 20, frameRate: .fps25),
                    endTime: Timecode(h: 0, m: 0, s: 16, f: 5, frameRate: .fps25),
                    textBlocks: [TextBlock(segments: [TextSegment(text: "Hello cinema", style: [])])],
                    verticalPosition: .safeArea(.bottom)
                )
            ],
            formatOrigin: "dcp_smpte"
        )

        let data = try DCPSMPTEExporter.export([track])
        let str = String(data: data, encoding: .utf8)!
        XCTAssertTrue(str.contains("SubtitleReel"))
        XCTAssertTrue(str.contains("00:00:13:20"))
        XCTAssertTrue(str.contains("Hello cinema"))
        XCTAssertTrue(str.contains("Vposition"))
    }
}

final class DCPInterOpFormatTests: XCTestCase {

    func testCanImportInterOp() {
        let xml = "<?xml version=\"1.0\"?><DCSubtitle Version=\"1.1\"><SubtitleList></SubtitleList></DCSubtitle>".data(using: .utf8)!
        XCTAssertTrue(DCPInterOpImporter.canImport(xml))
    }

    func testCannotImportSMPTEAsInterOp() {
        let xml = "<?xml version=\"1.0\"?><SubtitleReel xmlns=\"http://www.smpte-ra.org/schemas/428-7/2014/DCST\"><SubtitleList></SubtitleList></SubtitleReel>".data(using: .utf8)!
        XCTAssertFalse(DCPInterOpImporter.canImport(xml))
    }

    func testExportInterOp() throws {
        let track = Track(
            name: "Test Film",
            language: "en",
            subtitles: [
                Subtitle(
                    startTime: Timecode.fromSeconds(1.0, frameRate: .fps24),
                    endTime: Timecode.fromSeconds(4.0, frameRate: .fps24),
                    textBlocks: [TextBlock(segments: [TextSegment(text: "Hello DLP", style: [])])],
                    verticalPosition: .safeArea(.bottom)
                )
            ],
            formatOrigin: "dcp_interop"
        )

        let data = try DCPInterOpExporter.export([track])
        let str = String(data: data, encoding: .utf8)!
        XCTAssertTrue(str.contains("DCSubtitle"))
        XCTAssertTrue(str.contains("Version=\"1.1\""))
        XCTAssertTrue(str.contains("Hello DLP"))
        XCTAssertTrue(str.contains("VPosition"))
    }
}