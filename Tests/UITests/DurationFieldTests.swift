import XCTest
@testable import AlphaSubUI

/// The MIN / MAX settings-bar fields can be read in seconds or in frames (#59)
/// while the thresholds themselves stay in seconds. These cover the conversion
/// both ways and, more importantly, the clamps — which have a different grain
/// in each unit and are the part that quietly misbehaves.
final class DurationFieldTests: XCTestCase {

    private let fps = 25.0

    // MARK: - Display / parse

    func testSecondsPassThroughUnchanged() {
        XCTAssertEqual(DurationField.display(seconds: 1.4, unit: .seconds, fps: fps), 1.4, accuracy: 1e-9)
        XCTAssertEqual(DurationField.seconds(display: 1.4, unit: .seconds, fps: fps), 1.4, accuracy: 1e-9)
        XCTAssertEqual(DurationField.label(display: 1.4, unit: .seconds), "1.40s")
    }

    func testFramesConvertAgainstTheRate() {
        XCTAssertEqual(DurationField.display(seconds: 1.0, unit: .frames, fps: 25), 25, accuracy: 1e-9)
        XCTAssertEqual(DurationField.display(seconds: 1.0, unit: .frames, fps: 24), 24, accuracy: 1e-9)
        XCTAssertEqual(DurationField.seconds(display: 15, unit: .frames, fps: 24), 0.625, accuracy: 1e-9)
        XCTAssertEqual(DurationField.label(display: 15, unit: .frames), "15f")
    }

    /// A DCP minimum of 15 frames at 24 fps must survive the trip through
    /// seconds storage and back — that number is a spec value, not a hint.
    func testFrameCountRoundTripsThroughSecondsStorage() {
        for fps in [23.976, 24.0, 25.0, 29.97, 30.0, 48.0, 50.0, 60.0] {
            for frames in [1.0, 15.0, 42.0, 300.0] {
                let stored = DurationField.seconds(display: frames, unit: .frames, fps: fps)
                let shown = DurationField.display(seconds: stored, unit: .frames, fps: fps)
                XCTAssertEqual(shown, frames, "\(frames)f at \(fps) fps")
            }
        }
    }

    func testFrameRateOfZeroDoesNotDivideByZero() {
        let stored = DurationField.seconds(display: 25, unit: .frames, fps: 0)
        XCTAssertEqual(stored, 1.0, accuracy: 1e-9, "a zero rate falls back to 25 fps")
        XCTAssertTrue(stored.isFinite)
    }

    func testParseStripsTheUnitSuffix() {
        XCTAssertEqual(DurationField.parse("15f", unit: .frames), 15)
        XCTAssertEqual(DurationField.parse(" 15 ", unit: .frames), 15)
        XCTAssertEqual(DurationField.parse("15.6", unit: .frames), 16, "frames are whole")
        XCTAssertEqual(DurationField.parse("1.40s", unit: .seconds)!, 1.4, accuracy: 1e-9)
        XCTAssertNil(DurationField.parse("", unit: .frames))
        XCTAssertNil(DurationField.parse("abc", unit: .frames))
        XCTAssertNil(DurationField.parse("-3", unit: .frames))
    }

    // MARK: - Clamps

    func testSecondsFloorIsATenth() {
        var s = SubtitleDisplaySettings()
        DurationField.commitMinimum(0.0, unit: .seconds, fps: fps, into: &s)
        XCTAssertEqual(s.minDurationSeconds, 0.1, accuracy: 1e-9)
    }

    /// The seconds floor of 0.1 s is 2.5 frames at 25 fps. Applying it while the
    /// field reads frames would refuse a legitimate 1- or 2-frame minimum, so
    /// the frames grain floors at one frame instead.
    func testFramesFloorIsOneFrameNotATenthOfASecond() {
        var s = SubtitleDisplaySettings()
        let oneFrame = DurationField.seconds(display: 1, unit: .frames, fps: fps)
        DurationField.commitMinimum(oneFrame, unit: .frames, fps: fps, into: &s)
        XCTAssertEqual(DurationField.display(seconds: s.minDurationSeconds, unit: .frames, fps: fps), 1)

        DurationField.commitMinimum(0, unit: .frames, fps: fps, into: &s)
        XCTAssertEqual(DurationField.display(seconds: s.minDurationSeconds, unit: .frames, fps: fps), 1)
    }

    func testRaisingMinimumPushesMaximumUp() {
        var s = SubtitleDisplaySettings(minDurationSeconds: 1.0, maxDurationSeconds: 2.0)
        DurationField.commitMinimum(5.0, unit: .seconds, fps: fps, into: &s)
        XCTAssertEqual(s.minDurationSeconds, 5.0, accuracy: 1e-9)
        XCTAssertEqual(s.maxDurationSeconds, 5.5, accuracy: 1e-9)
    }

    func testMaximumIsHeldAboveMinimum() {
        var s = SubtitleDisplaySettings(minDurationSeconds: 2.0, maxDurationSeconds: 6.0)
        DurationField.commitMaximum(1.0, unit: .seconds, fps: fps, into: &s)
        XCTAssertEqual(s.maxDurationSeconds, 2.5, accuracy: 1e-9)

        DurationField.commitMaximum(DurationField.seconds(display: 10, unit: .frames, fps: fps),
                                    unit: .frames, fps: fps, into: &s)
        XCTAssertEqual(DurationField.display(seconds: s.maxDurationSeconds, unit: .frames, fps: fps),
                       DurationField.display(seconds: s.minDurationSeconds, unit: .frames, fps: fps) + 1,
                       "in frames MAX only has to clear MIN by one frame")
    }

    func testEditingMarksThePresetCustomButSwitchingUnitsDoesNot() {
        var s = SubtitleDisplaySettings(presetID: "netflix")
        s.durationUnit = .frames
        XCTAssertEqual(s.presetID, "netflix")

        DurationField.commitMinimum(2.0, unit: .frames, fps: fps, into: &s)
        XCTAssertEqual(s.presetID, "custom")
    }

    // MARK: - Nudging

    func testNudgeInFramesWalksWholeFrames() {
        var s = SubtitleDisplaySettings(minDurationSeconds: 1.0, maxDurationSeconds: 12.0)
        DurationField.nudgeMinimum(up: true, unit: .frames, fps: fps, into: &s)
        XCTAssertEqual(DurationField.display(seconds: s.minDurationSeconds, unit: .frames, fps: fps), 26)
        DurationField.nudgeMinimum(up: false, unit: .frames, fps: fps, into: &s)
        XCTAssertEqual(DurationField.display(seconds: s.minDurationSeconds, unit: .frames, fps: fps), 25)
    }

    func testNudgeInSecondsKeepsTheOldSteps() {
        var s = SubtitleDisplaySettings(minDurationSeconds: 1.0, maxDurationSeconds: 12.0)
        DurationField.nudgeMinimum(up: true, unit: .seconds, fps: fps, into: &s)
        XCTAssertEqual(s.minDurationSeconds, 1.5, accuracy: 1e-9)
        DurationField.nudgeMaximum(up: true, unit: .seconds, fps: fps, into: &s)
        XCTAssertEqual(s.maxDurationSeconds, 13.0, accuracy: 1e-9)
    }

    func testNudgingMinimumDownStopsAtTheFloor() {
        var s = SubtitleDisplaySettings(minDurationSeconds: 1.0, maxDurationSeconds: 12.0)
        for _ in 0..<40 {
            DurationField.nudgeMinimum(up: false, unit: .frames, fps: fps, into: &s)
        }
        XCTAssertEqual(DurationField.display(seconds: s.minDurationSeconds, unit: .frames, fps: fps), 1)
    }

    // MARK: - Persistence

    func testUnitDefaultsToSecondsAndRoundTrips() throws {
        XCTAssertEqual(SubtitleDisplaySettings().durationUnit, .seconds)

        var s = SubtitleDisplaySettings()
        s.durationUnit = .frames
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(SubtitleDisplaySettings.self, from: data).durationUnit, .frames)
    }

    /// Settings blobs written before 1.6.6 have no `durationUnit` key.
    func testLegacyBlobDecodesAsSeconds() throws {
        let legacy = Data(#"{"minDurationSeconds":1.0,"maxDurationSeconds":12.0}"#.utf8)
        let s = try JSONDecoder().decode(SubtitleDisplaySettings.self, from: legacy)
        XCTAssertEqual(s.durationUnit, .seconds)
    }
}
