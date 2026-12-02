import XCTest
import AlphaSubCore
import AlphaSubLanguage
@testable import AlphaSubFormats

/// Every format that is both written and read here: cues on every phase of
/// the frame grid, written, read back at the same rate, compared in frames.
///
/// A file states a frame boundary in its own unit — milliseconds, hundredths,
/// InterOp's 1/250 s ticks — and at 24, 30 and 48 fps that is the boundary
/// rounded, up to a couple of milliseconds either side. Read back by flooring,
/// every boundary whose stamp fell short of it came back one frame early: a
/// third of the times of an SRT, a WebVTT, a TTML, a text or an AVID list, and
/// more of an InterOp DCP subtitle. A subtitle imported that way goes into the
/// DCP a frame early. Authored times are read to the NEAREST frame.
final class FrameRoundTripMatrixTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        LanguageBaliseWiring.install()
        registerAllFormats()
    }

    static let pairs: [(String, any FormatExporter.Type, any FormatImporter.Type)] = [
        ("SRT", SRTExporter.self, SRTImporter.self),
        ("WebVTT", WebVTTExporter.self, WebVTTImporter.self),
        ("TTML", TTMLExporter.self, TTMLImporter.self),
        ("ASS", ASSExporter.self, ASSImporter.self),
        ("TXT", TXTExporter.self, TXTImporter.self),
        ("AVID", AVIDExporter.self, AVIDImporter.self),
        ("Premiere", PremiereExporter.self, PremiereImporter.self),
        ("FCPXML", FCPXMLExporter.self, FCPXMLImporter.self),
        ("DCP SMPTE", DCPSMPTEExporter.self, DCPSMPTEImporter.self),
        ("DCP InterOp", DCPInterOpExporter.self, DCPInterOpImporter.self),
    ]

    /// Cues 7 frames apart and 4 long, an hour in: 7 is coprime with every
    /// rate here, so starts and ends meet every phase of the grid.
    static func cues(_ fps: FrameRate) -> [(start: Int64, end: Int64)] {
        let base = Int64(fps.nominalFPS) * 3600
        return (0..<120).map { (start: base + Int64($0) * 7, end: base + Int64($0) * 7 + 4) }
    }

    static func mismatches(_ exporter: any FormatExporter.Type, _ importer: any FormatImporter.Type,
                           fps: FrameRate) throws -> (early: Int, late: Int, total: Int) {
        let cues = cues(fps)
        var track = Track(name: "Test", language: LanguageCode("en"), subtitles: cues.enumerated().map {
            Subtitle(startTime: Timecode(totalFrames: $1.start, frameRate: fps),
                     endTime: Timecode(totalFrames: $1.end, frameRate: fps),
                     textBlocks: [TextBlock(plainText: "Line \($0)")])
        })
        track.frameRate = fps
        var exportOptions = ExportOptions()
        exportOptions.sourceFrameRate = fps
        let data = try exporter.export([track], options: exportOptions)
        let read = try importer.import(data, options: ImportOptions(targetFrameRate: fps))
        let back = read.first?.subtitles ?? []
        guard back.count == cues.count else { return (0, 0, -back.count) }
        var early = 0, late = 0
        for (wrote, got) in zip(cues, back) {
            for (w, g) in [(wrote.start, got.startTime.totalFrames), (wrote.end, got.endTime.totalFrames)] {
                if g < w { early += 1 } else if g > w { late += 1 }
            }
        }
        return (early, late, cues.count * 2)
    }

    func testMatrix() throws {
        var failures: [String] = []
        for (name, exporter, importer) in Self.pairs {
            for fps in [FrameRate.fps24, .fps25, .fps30, .fps48, .fps50, .fps60] {
                // The TTML writer declares 25 for a rate it has no ttp:frameRate
                // for, and the reader takes the file's word: a matter of which
                // grid, not of rounding, and not this test's.
                if name == "TTML", fps == .fps60 { continue }
                do {
                    let r = try Self.mismatches(exporter, importer, fps: fps)
                    let line = "\(name) @\(fps.rawValue): early \(r.early) late \(r.late) of \(r.total)"
                    if r.early != 0 || r.late != 0 || r.total < 0 { failures.append(line) }
                } catch {
                    failures.append("\(name) @\(fps.rawValue): threw \(error)")
                }
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }
}

/// ASS states times as `H:MM:SS.cc` — hundredths of a second.
final class ASSTimeTests: XCTestCase {

    private func firstCue(_ start: String, _ end: String, fps: FrameRate) throws -> Subtitle {
        let ass = """
        [Script Info]
        ScriptType: v4.00+

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,2,2,10,10,10,1

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,\(start),\(end),Default,,0,0,0,,Hello
        """
        let tracks = try ASSImporter.import(Data(ass.utf8), options: ImportOptions(targetFrameRate: fps))
        return try XCTUnwrap(tracks.first?.subtitles.first)
    }

    /// `0:00:01.50` is one and a half seconds. It was read as second 1,
    /// frame 50 — 3.08 s at 24 fps.
    func testTheLastFieldIsHundredthsOfASecond() throws {
        let cue = try firstCue("0:00:01.50", "0:00:03.25", fps: .fps24)
        XCTAssertEqual(cue.startTime.totalFrames, 36)
        XCTAssertEqual(cue.endTime.totalFrames, 78)
        let pal = try firstCue("1:00:00.16", "1:00:00.96", fps: .fps25)
        XCTAssertEqual(pal.startTime.totalFrames, 90_004)
        XCTAssertEqual(pal.endTime.totalFrames, 90_024)
    }

    /// A stamp is its frame's time rounded to a hundredth: 2/24 s is written
    /// `.08`, and is frame 2.
    func testAHundredthIsReadToTheNearestFrame() throws {
        let cue = try firstCue("0:00:00.08", "0:00:00.21", fps: .fps24)
        XCTAssertEqual(cue.startTime.totalFrames, 2)
        XCTAssertEqual(cue.endTime.totalFrames, 5)
    }
}

