import XCTest
@testable import AlphaSubCore

/// Issue #54: an SRT round-tripped through Resolve comes back with millisecond
/// stamps that are up to 1 ms short of the frame they mean (01,239 for a frame
/// that truly lands on 01,240). Flooring turned that 1 ms into a whole lost
/// frame; the file's own stamps also give away the rate it was authored at.
final class FrameRateSignatureTests: XCTestCase {

    // MARK: Rounding on the way in

    func testMillisecondParseSnapsToNearestFrame() throws {
        // 1.239 s at 25 fps is 30.975 frames. Flooring gives frame 30 (1.200 s)
        // — a whole frame early. The stamp means frame 31.
        let tc = try Timecode.parse("00:00:01,239", frameRate: .fps25)
        XCTAssertEqual(tc.totalFrames, 31)
        XCTAssertEqual(tc.smpteString, "00:00:01:06")
    }

    func testExactMillisecondStampIsUnchanged() throws {
        let tc = try Timecode.parse("00:00:01,240", frameRate: .fps25)
        XCTAssertEqual(tc.totalFrames, 31)
    }

    func testSmpteParseIsUnaffected() throws {
        let tc = try Timecode.parse("00:00:01:06", frameRate: .fps25)
        XCTAssertEqual(tc.totalFrames, 31)
    }

    func testFromSecondsStillFloorsByDefault() {
        // Playback semantics: "which frame is on screen at 1.239 s" is frame 30.
        XCTAssertEqual(Timecode.fromSeconds(1.239, frameRate: .fps25).totalFrames, 30)
        XCTAssertEqual(Timecode.fromSeconds(1.239, frameRate: .fps25, rounding: .nearest).totalFrames, 31)
    }

    func testConversionDoesNotDriftAFrameEarly() {
        // Frame 31 @25 (1.24 s) is 29.76 frames @24 — frame 30, not 29.
        let tc = Timecode(totalFrames: 31, frameRate: .fps25)
        XCTAssertEqual(tc.converted(to: .fps24).totalFrames, 30)
    }

    func testRoundTripThroughAnotherRateReturnsTheSameFrame() {
        // The full issue-#54 path: an SRT parsed at the guessed 25 fps default,
        // then converted to the rate the user picks. Neither hop may lose a frame.
        for frames in Int64(0)...600 {
            let original = Timecode(totalFrames: frames, frameRate: .fps25)
            let there = original.converted(to: .fps50)
            XCTAssertEqual(there.converted(to: .fps25).totalFrames, frames,
                           "frame \(frames) drifted through 25→50→25")
        }
    }

    // MARK: Signature detection

    /// Build the ms stamps a writer at `rate` would emit for the given frames,
    /// truncated to whole milliseconds the way Resolve does it.
    private func stamps(frames: [Int], rate: FrameRate) -> [Int] {
        frames.map { Int((Double($0) / rate.value) * 1000.0) }
    }

    func testDetects25fps() {
        let frames = Array(stride(from: 25, through: 25 * 120, by: 37))
        XCTAssertEqual(FrameRateSignature.detect(milliseconds: stamps(frames: frames, rate: .fps25)),
                       .fps25)
    }

    func testDetects24fps() {
        let frames = Array(stride(from: 24, through: 24 * 120, by: 37))
        XCTAssertEqual(FrameRateSignature.detect(milliseconds: stamps(frames: frames, rate: .fps24)),
                       .fps24)
    }

    func testDetects23_976fps() {
        // The fractional rate drifts off any fixed millisecond pattern, so it
        // is only separable from 24 fps over a long span — hence stamps out to
        // two minutes rather than a handful of early cues.
        let frames = Array(stride(from: 24, through: 24 * 120, by: 37))
        XCTAssertEqual(FrameRateSignature.detect(milliseconds: stamps(frames: frames, rate: .fps23_976)),
                       .fps23_976)
    }

    func testDetects30fps() {
        let frames = Array(stride(from: 30, through: 30 * 120, by: 41))
        XCTAssertEqual(FrameRateSignature.detect(milliseconds: stamps(frames: frames, rate: .fps30)),
                       .fps30)
    }

    func testPrefersTheCoarsestGridThatFits() {
        // Every 25 fps stamp also sits on the 50 fps grid; the rate that
        // explains the file with the fewest frames is the honest answer.
        let frames = Array(stride(from: 25, through: 25 * 120, by: 37))
        XCTAssertEqual(FrameRateSignature.detect(milliseconds: stamps(frames: frames, rate: .fps25)),
                       .fps25)
    }

    /// A 25 fps SRT, optionally with the 1 ms shortfall Resolve writes.
    private func srt25(shortBy: Int) -> String {
        let frames = [31, 75, 102, 163, 210, 288, 341, 1554, 1601, 1688, 1755, 1820]
        return frames.enumerated().map { i, f in
            let ms = f * 40 - shortBy
            let (h, m, s, r) = (ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
            let stamp = String(format: "%02d:%02d:%02d,%03d", h, m, s, r)
            let outMs = ms + 2000
            let (oh, om, os, or) = (outMs / 3_600_000, (outMs / 60_000) % 60, (outMs / 1000) % 60, outMs % 1000)
            let outStamp = String(format: "%02d:%02d:%02d,%03d", oh, om, os, or)
            return "\(i + 1)\n\(stamp) --> \(outStamp)\nLine \(i + 1)\n"
        }.joined(separator: "\n")
    }

    func testDetectsFromRawSRTText() {
        XCTAssertEqual(FrameRateSignature.detect(inText: srt25(shortBy: 0)), .fps25)
    }

    func testToleratesResolveStyleOneMillisecondShortfall() {
        XCTAssertEqual(FrameRateSignature.detect(inText: srt25(shortBy: 1)), .fps25)
    }

    func testRefusesToGuessFromTooFewStamps() {
        XCTAssertNil(FrameRateSignature.detect(milliseconds: [0, 40, 80, 120]))
    }

    func testRefusesToGuessFromWholeSecondsOnly() {
        // Round seconds sit on every grid and say nothing about the rate.
        let wholeSeconds = (1...40).map { $0 * 1000 }
        XCTAssertNil(FrameRateSignature.detect(milliseconds: wholeSeconds))
    }

    func testRefusesToGuessWhenNoGridFits() {
        // Hand-typed stamps that sit between frames at every candidate rate:
        // 7 ms is not a frame boundary at 24, 25, 30, 48, 50 or 60 fps.
        let offGrid = [7, 40, 80, 123, 507, 1500, 2503, 3500, 4501, 5500, 6500, 7500]
        XCTAssertNil(FrameRateSignature.detect(milliseconds: offGrid))
    }
}
