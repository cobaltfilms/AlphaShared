import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// Regression: a subtitle track carrying a timecodeOffset (left by a resync /
/// timebase shift) must still author a DCP whose <StartTime> is 00:00:00:00 and
/// whose TimeIn equals the cue's absolute timecode — otherwise a DCP player
/// subtracts StartTime from TimeIn and rebases every cue to zero (out of sync).
final class DCPSubtitleTimingTests: XCTestCase {
    private var out: URL!
    override func setUpWithError() throws {
        registerAllFormats()
        out = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-timing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    }
    override func tearDown() { if let out { try? FileManager.default.removeItem(at: out) } }

    func testTimecodeOffsetDoesNotRebaseDCP() throws {
        let fr = FrameRate.fps24
        var track = Track(name: "NL", language: "nl"); track.frameRate = fr
        let inTC = Timecode(totalFrames: Int64((1*60+44)*24 + 4), frameRate: fr)  // 00:01:44:04
        let outTC = Timecode(totalFrames: Int64((1*60+45)*24 + 6), frameRate: fr)
        track.subtitles = [Subtitle(startTime: inTC, endTime: outTC,
                                    textBlocks: [TextBlock(plainText: "Zie je het?")])]
        track.timecodeOffset = inTC   // the resync artifact that caused the bug

        let request = DCPPackageWriter.Request(
            packageName: "Timing_OV", standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "Timing_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: track)])],
            frameRate: fr)
        let result = try DCPPackageWriter.write(request, into: out)
        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let subMXFName = try XCTUnwrap(files.first { $0.hasSuffix("_sub.mxf") })
        let recovered = try MXFKLVReader.extractSubtitleXML(from: result.packageURL.appendingPathComponent(subMXFName))
        let xml = String(data: recovered, encoding: .utf8)!

        // StartTime must be zero; TimeIn must be the absolute cue timecode.
        let start = xml.range(of: "<StartTime>").map { String(xml[$0.upperBound...].prefix(11)) }
        XCTAssertEqual(start, "00:00:00:00", "DCP StartTime must be the composition origin")
        XCTAssertTrue(xml.contains("TimeIn=\"00:01:44:04\""),
                      "TimeIn must equal the editor's absolute timecode, got:\n\(xml.prefix(600))")
        // And it must NOT be rebased to zero.
        XCTAssertFalse(xml.contains("TimeIn=\"00:00:00:00\""),
                       "first cue must not be rebased to zero")
    }
}
