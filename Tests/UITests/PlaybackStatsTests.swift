import XCTest
@testable import AlphaSubUI

final class PlaybackStatsTests: XCTestCase {

    private func sample(presented: Int? = nil, dropped: Int = 0,
                        output: Int? = nil, outputDropped: Int = 0,
                        buffered: Int? = nil, expected: Double = 25) -> PlaybackStatsSample {
        PlaybackStatsSample(presentedFrames: presented, droppedFrames: dropped,
                            outputFrames: output, outputDroppedFrames: outputDropped,
                            bufferedFrames: buffered, expectedFPS: expected)
    }

    /// A rate needs an interval. Reporting one from a single reading is how a
    /// stalled player comes to claim full speed.
    func testFirstSampleHasNoRates() {
        let meter = PlaybackStatsMeter()
        let stats = meter.update(sample(presented: 100), at: 10)
        XCTAssertNil(stats.pictureFPS)
        XCTAssertNil(stats.speed)
        XCTAssertNil(stats.outputFPS)
    }

    func testRateIsCountedOverTheInterval() {
        let meter = PlaybackStatsMeter()
        _ = meter.update(sample(presented: 0, output: 0), at: 0)
        let stats = meter.update(sample(presented: 25, output: 24), at: 1)
        XCTAssertEqual(stats.pictureFPS ?? 0, 25, accuracy: 0.001)
        XCTAssertEqual(stats.outputFPS ?? 0, 24, accuracy: 0.001)
    }

    func testHalfSecondIntervalDoublesTheRate() {
        let meter = PlaybackStatsMeter()
        _ = meter.update(sample(presented: 0), at: 0)
        let stats = meter.update(sample(presented: 12), at: 0.5)
        XCTAssertEqual(stats.pictureFPS ?? 0, 24, accuracy: 0.001)
    }

    func testSpeedComparesAgainstTheMaterialsRate() {
        let meter = PlaybackStatsMeter()
        _ = meter.update(sample(presented: 0, expected: 24), at: 0)
        let stats = meter.update(sample(presented: 12, expected: 24), at: 1)
        XCTAssertEqual(stats.speed ?? 0, 0.5, accuracy: 0.001)
        XCTAssertTrue(stats.isBehind)
    }

    func testRealtimeIsNotBehind() {
        let meter = PlaybackStatsMeter()
        _ = meter.update(sample(presented: 0, expected: 24), at: 0)
        let stats = meter.update(sample(presented: 24, expected: 24), at: 1)
        XCTAssertFalse(stats.isBehind)
    }

    func testUnknownMaterialRateGivesNoSpeed() {
        let meter = PlaybackStatsMeter()
        _ = meter.update(sample(presented: 0, expected: 0), at: 0)
        let stats = meter.update(sample(presented: 24, expected: 0), at: 1)
        XCTAssertNil(stats.speed)
        XCTAssertFalse(stats.isBehind)
    }

    func testDropsAreReportedAsBothTotalAndRecent() {
        let meter = PlaybackStatsMeter()
        _ = meter.update(sample(dropped: 5, outputDropped: 2), at: 0)
        let stats = meter.update(sample(dropped: 9, outputDropped: 3), at: 1)
        XCTAssertEqual(stats.droppedTotal, 9)
        XCTAssertEqual(stats.droppedRecently, 4)
        XCTAssertEqual(stats.outputDroppedTotal, 3)
        XCTAssertEqual(stats.outputDroppedRecently, 1)
    }

    /// A new source restarts the counters. Reporting the difference would be a
    /// large negative rate, which renders as nonsense at exactly the moment
    /// someone is watching to see whether the new source plays.
    func testCountersGoingBackwardsRestartTheInterval() {
        let meter = PlaybackStatsMeter()
        _ = meter.update(sample(presented: 1000), at: 0)
        let restart = meter.update(sample(presented: 3), at: 1)
        XCTAssertNil(restart.pictureFPS)

        let next = meter.update(sample(presented: 28), at: 2)
        XCTAssertEqual(next.pictureFPS ?? 0, 25, accuracy: 0.001)
    }

    func testZeroLengthIntervalReportsNoRateRatherThanInfinity() {
        let meter = PlaybackStatsMeter()
        _ = meter.update(sample(presented: 0), at: 5)
        let stats = meter.update(sample(presented: 10), at: 5)
        XCTAssertNil(stats.pictureFPS)
    }

    func testResetForgetsTheInterval() {
        let meter = PlaybackStatsMeter()
        _ = meter.update(sample(presented: 0), at: 0)
        meter.reset()
        XCTAssertNil(meter.update(sample(presented: 25), at: 1).pictureFPS)
    }

    /// AVFoundation paces itself and publishes no presented-frame total, so
    /// there is no rate to report. 0.0 fps would read as a stall in a player
    /// that is running perfectly.
    func testAPicturePathThatCountsNothingReportsNoRate() {
        let meter = PlaybackStatsMeter()
        _ = meter.update(sample(presented: nil, output: 0), at: 0)
        let stats = meter.update(sample(presented: nil, output: 25), at: 1)
        XCTAssertNil(stats.pictureFPS)
        XCTAssertNil(stats.speed)
        XCTAssertEqual(stats.outputFPS ?? 0, 25, accuracy: 0.001)
    }

    /// Output starting mid-interval has no interval of its own yet.
    func testOutputStartingMidIntervalWaitsForItsFirstFullInterval() {
        let meter = PlaybackStatsMeter()
        _ = meter.update(sample(output: nil), at: 0)
        XCTAssertNil(meter.update(sample(output: 0), at: 1).outputFPS)
        XCTAssertEqual(meter.update(sample(output: 25), at: 2).outputFPS ?? 0, 25, accuracy: 0.001)
    }

    func testBufferedDepthIsPassedThroughUnchanged() {
        let meter = PlaybackStatsMeter()
        let stats = meter.update(sample(buffered: 4), at: 0)
        XCTAssertEqual(stats.bufferedFrames, 4)
        XCTAssertNil(meter.update(sample(buffered: nil), at: 1).bufferedFrames)
    }
}
