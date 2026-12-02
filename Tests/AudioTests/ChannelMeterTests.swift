import XCTest
@testable import AlphaSubAudio

final class ChannelMeterTests: XCTestCase {

    func testAttackIsInstantaneous() {
        // A meter that ramps up misses the transient you are watching for.
        var meter = ChannelMeter()
        meter.update(peak: 0.5, deltaTime: 0.01)   // −6.02 dBFS
        XCTAssertEqual(meter.levelDB, -6.02, accuracy: 0.05)
    }

    func testBarFallsAtTheConfiguredRate() {
        var meter = ChannelMeter()
        meter.decayDBPerSecond = 20
        meter.update(peak: 1.0, deltaTime: 0.01)    // 0 dBFS
        XCTAssertEqual(meter.levelDB, 0, accuracy: 0.01)

        meter.update(peak: 0, deltaTime: 0.5)       // half a second of silence
        XCTAssertEqual(meter.levelDB, -10, accuracy: 0.01, "20 dB/s for 0.5 s is 10 dB")
    }

    func testDecayFollowsTimeNotBufferCount() {
        // Tying decay to buffers is why meters change behaviour when the device
        // buffer size changes. One 0.4 s step must equal forty 0.01 s steps.
        var coarse = ChannelMeter(), fine = ChannelMeter()
        coarse.update(peak: 1.0, deltaTime: 0.01)
        fine.update(peak: 1.0, deltaTime: 0.01)

        coarse.update(peak: 0, deltaTime: 0.4)
        for _ in 0..<40 { fine.update(peak: 0, deltaTime: 0.01) }

        XCTAssertEqual(coarse.levelDB, fine.levelDB, accuracy: 0.001)
    }

    func testLevelNeverFallsBelowTheFloor() {
        var meter = ChannelMeter()
        meter.update(peak: 1.0, deltaTime: 0.01)
        meter.update(peak: 0, deltaTime: 60)
        XCTAssertEqual(meter.levelDB, ChannelMeter.floorDB, accuracy: 0.001)
        XCTAssertEqual(meter.normalizedLevel, 0, accuracy: 0.001)
    }

    // MARK: - Peak hold

    func testPeakIsHeldWhileTheBarFalls() {
        var meter = ChannelMeter()
        meter.peakHoldSeconds = 2.0
        meter.update(peak: 1.0, deltaTime: 0.01)
        meter.update(peak: 0.01, deltaTime: 1.0)    // a second later, much quieter

        XCTAssertEqual(meter.peakDB, 0, accuracy: 0.01, "the peak must still be held")
        XCTAssertLessThan(meter.levelDB, -15, "while the bar has fallen away")
    }

    func testPeakReleasesAfterTheHoldExpires() {
        var meter = ChannelMeter()
        meter.peakHoldSeconds = 1.0
        meter.peakDecayDBPerSecond = 12
        meter.update(peak: 1.0, deltaTime: 0.01)
        meter.update(peak: 0.001, deltaTime: 1.5)   // past the hold
        meter.update(peak: 0.001, deltaTime: 0.5)
        XCTAssertLessThan(meter.peakDB, 0, "the marker must start falling once held long enough")
    }

    func testANewHigherPeakRestartsTheHold() {
        var meter = ChannelMeter()
        meter.peakHoldSeconds = 2.0
        meter.update(peak: 0.5, deltaTime: 0.01)
        meter.update(peak: 0.01, deltaTime: 1.9)
        meter.update(peak: 1.0, deltaTime: 0.01)    // louder again
        XCTAssertEqual(meter.peakAge, 0, accuracy: 1e-9)
        XCTAssertEqual(meter.peakDB, 0, accuracy: 0.01)
    }

    // MARK: - Clipping

    func testClipIsStickyBecauseAFlashIsAClipNobodySaw() {
        var meter = ChannelMeter()
        meter.update(peak: 1.0, deltaTime: 0.01)
        XCTAssertTrue(meter.isClipped)

        for _ in 0..<500 { meter.update(peak: 0, deltaTime: 0.01) }
        XCTAssertTrue(meter.isClipped, "five seconds of silence must not clear it")

        meter.resetClip()
        XCTAssertFalse(meter.isClipped)
    }

    func testBelowFullScaleDoesNotClip() {
        var meter = ChannelMeter()
        meter.update(peak: 0.999, deltaTime: 0.01)
        XCTAssertFalse(meter.isClipped)
    }

    func testConsecutiveFullScaleSamplesAreCountedAndReset() {
        var meter = ChannelMeter()
        meter.update(peak: 1.0, deltaTime: 0.01)
        meter.update(peak: 1.0, deltaTime: 0.01)
        XCTAssertEqual(meter.consecutiveFullScaleSamples, 2)
        meter.update(peak: 0.5, deltaTime: 0.01)
        XCTAssertEqual(meter.consecutiveFullScaleSamples, 0)
        XCTAssertTrue(meter.isClipped, "but the sticky clip survives")
    }

    // MARK: - Scale

    func testNormalizationSpansFloorToFullScale() {
        XCTAssertEqual(ChannelMeter.normalize(0), 1.0, accuracy: 1e-9)
        XCTAssertEqual(ChannelMeter.normalize(ChannelMeter.floorDB), 0.0, accuracy: 1e-9)
        XCTAssertEqual(ChannelMeter.normalize(-30), 0.5, accuracy: 1e-9)
        XCTAssertEqual(ChannelMeter.normalize(-100), 0.0, accuracy: 1e-9)
    }

    func testAboveFullScalePinsAtTheTop() {
        // There is no room above 0 dBFS on the scale; the clip flag reports it.
        XCTAssertEqual(ChannelMeter.normalize(6), 1.0, accuracy: 1e-9)
    }

    // MARK: - Bank

    func testIdlingLetsAPausedTransportFallRatherThanFreeze() {
        var bank = MeterBank(channelCount: 2)
        bank.update(peaks: [1.0, 1.0], deltaTime: 0.01)
        bank.idle(deltaTime: 1.0)
        XCTAssertEqual(bank.channels[0].levelDB, -20, accuracy: 0.1)
    }

    func testResizingKeepsTheChannelsThatCarryOver() {
        var bank = MeterBank(channelCount: 6)
        bank.update(peaks: Array(repeating: 1.0, count: 6), deltaTime: 0.01)
        bank.setChannelCount(8)

        XCTAssertEqual(bank.channelCount, 8)
        XCTAssertEqual(bank.channels[0].levelDB, 0, accuracy: 0.01, "existing channel kept its state")
        XCTAssertEqual(bank.channels[7].levelDB, ChannelMeter.floorDB, accuracy: 0.01, "new one starts empty")
    }

    func testShrinkingDropsTheTailWithoutDisturbingTheRest() {
        var bank = MeterBank(channelCount: 8)
        bank.update(peaks: Array(repeating: 0.5, count: 8), deltaTime: 0.01)
        bank.setChannelCount(2)
        XCTAssertEqual(bank.channelCount, 2)
        XCTAssertEqual(bank.channels[0].levelDB, -6.02, accuracy: 0.05)
    }

    func testMissingPeaksReadAsSilenceRatherThanTrapping() {
        // A buffer narrower than the bank must not crash the audio thread.
        var bank = MeterBank(channelCount: 8)
        bank.update(peaks: [0.5, 0.5], deltaTime: 0.01)
        XCTAssertEqual(bank.channels[7].levelDB, ChannelMeter.floorDB, accuracy: 0.01)
    }

    func testBankReportsAndClearsClipsAcrossChannels() {
        var bank = MeterBank(channelCount: 4)
        bank.update(peaks: [0, 0, 1.0, 0], deltaTime: 0.01)
        XCTAssertTrue(bank.hasClip)
        bank.resetClips()
        XCTAssertFalse(bank.hasClip)
    }
}
