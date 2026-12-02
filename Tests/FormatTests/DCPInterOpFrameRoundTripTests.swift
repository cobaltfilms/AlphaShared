import XCTest
import AlphaSubCore
import AlphaSubLanguage
@testable import AlphaSubFormats

/// An InterOp subtitle file states times in ticks of 1/250 s, which no cinema
/// frame rate but 25 and 50 divides. A frame boundary is therefore written as
/// the NEAREST tick — up to 2 ms before the frame it means — and has to be
/// read back as the nearest frame. Read by flooring, every boundary whose
/// tick fell before it came back one frame early: at 24 fps, more than half
/// the cues of a package.
final class DCPInterOpFrameRoundTripTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        LanguageBaliseWiring.install()
    }

    private func roundTrip(_ frames: [(start: Int64, end: Int64)], fps: FrameRate) throws -> [(Int64, Int64)] {
        let track = Track(name: "Test", language: LanguageCode("en"), subtitles: frames.map {
            Subtitle(startTime: Timecode(totalFrames: $0.start, frameRate: fps),
                     endTime: Timecode(totalFrames: $0.end, frameRate: fps),
                     textBlocks: [TextBlock(plainText: "Line")])
        })
        let data = try DCPInterOpExporter.export([track], options: ExportOptions())
        let read = try DCPInterOpImporter.import(data)
        return read[0].subtitles.map { ($0.startTime.totalFrames, $0.endTime.totalFrames) }
    }

    private func assertEveryFrameSurvives(_ fps: FrameRate, file: StaticString = #filePath, line: UInt = #line) throws {
        // Two seconds of consecutive one-frame-apart starts, an hour in: every
        // phase of the tick grid against the frame grid.
        let base: Int64 = Int64(fps.nominalFPS) * 3600
        let cues = (0..<Int64(fps.nominalFPS) * 2).map { (start: base + $0 * 3, end: base + $0 * 3 + 2) }
        let back = try roundTrip(cues, fps: fps)
        XCTAssertEqual(back.count, cues.count, file: file, line: line)
        for (wrote, read) in zip(cues, back) {
            XCTAssertEqual(read.0, wrote.start, "TimeIn of frame \(wrote.start) at \(fps.value) fps", file: file, line: line)
            XCTAssertEqual(read.1, wrote.end, "TimeOut of frame \(wrote.end) at \(fps.value) fps", file: file, line: line)
        }
    }

    func testEveryFrameSurvivesAt24() throws { try assertEveryFrameSurvives(.fps24) }
    func testEveryFrameSurvivesAt25() throws { try assertEveryFrameSurvives(.fps25) }
    func testEveryFrameSurvivesAt30() throws { try assertEveryFrameSurvives(.fps30) }
    func testEveryFrameSurvivesAt48() throws { try assertEveryFrameSurvives(.fps48) }
}
