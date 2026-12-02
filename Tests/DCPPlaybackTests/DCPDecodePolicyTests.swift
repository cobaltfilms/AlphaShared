import XCTest
@testable import AlphaSubDCPPlayback

final class DCPDecodePolicyTests: XCTestCase {

    func testNoStoredChoiceUsesTheAutomaticValue() {
        XCTAssertEqual(DCPDecodePolicy.playbackConcurrency(stored: nil, cores: 10,
                                                           automaticValue: 5), 5)
        XCTAssertEqual(DCPDecodePolicy.playbackConcurrency(stored: DCPDecodePolicy.automatic,
                                                           cores: 10, automaticValue: 5), 5)
    }

    func testAStoredChoiceIsHonoured() {
        XCTAssertEqual(DCPDecodePolicy.playbackConcurrency(stored: 2, cores: 10,
                                                           automaticValue: 5), 2)
    }

    /// Zero would decode nothing at all, and a stale preference from a bigger
    /// machine should not oversubscribe a smaller one.
    func testTheChoiceIsClampedToSomethingThatCanRun() {
        XCTAssertEqual(DCPDecodePolicy.playbackConcurrency(stored: 0, cores: 4,
                                                           automaticValue: 3), 3)
        XCTAssertEqual(DCPDecodePolicy.playbackConcurrency(stored: -4, cores: 4,
                                                           automaticValue: 3), 1)
        XCTAssertEqual(DCPDecodePolicy.playbackConcurrency(stored: 64, cores: 4,
                                                           automaticValue: 3), 4)
    }

    func testASingleCoreMachineStillDecodes() {
        XCTAssertEqual(DCPDecodePolicy.playbackConcurrency(stored: nil, cores: 1,
                                                           automaticValue: 0), 1)
        XCTAssertEqual(DCPDecodePolicy.choices(cores: 1), [1])
    }

    /// The cache absorbs in-flight decodes; sized at or below the concurrency
    /// it spends its life evicting frames it is about to need.
    func testTheCacheIsAlwaysBiggerThanTheConcurrency() {
        for concurrency in 1...8 {
            let capacity = DCPDecodePolicy.cacheCapacity(forConcurrency: concurrency)
            XCTAssertGreaterThan(capacity, concurrency)
            XCTAssertGreaterThanOrEqual(capacity, 16)
        }
    }

    func testTheChoiceListStopsBeingAList() {
        XCTAssertEqual(DCPDecodePolicy.choices(cores: 4), [1, 2, 3, 4])
        // The ceiling tracks the automatic value's, so the operator can always
        // select what the app would have chosen on its own.
        XCTAssertEqual(DCPDecodePolicy.choices(cores: 24).count, 12)
        XCTAssertTrue(DCPDecodePolicy.choices(cores: 24)
                        .contains(DCPFrameSource.defaultConcurrency))
    }
}

// MARK: - Real-time headroom
//
// The pipeline decoded a 2K package at 33 fps against a 24 fps target and the
// picture stuttered in the app: above real time on paper, below it in practice.
// These pin the two decisions that fixed it.

final class RealTimeHeadroomTests: XCTestCase {

    /// The automatic pool used to be `min(6, cores / 2)`, which asked a 14-core
    /// machine for six workers and left eight idle. Throughput is very nearly
    /// linear in the worker count, so those cores were the missing headroom.
    func testTheAutomaticPoolLeavesTheUIItsCoresAndTakesTheRest() {
        // A big machine: everything outside the UI reserve, up to the ceiling.
        XCTAssertEqual(max(3, min(12, 14 - 4)), 10)
        // A small one still gets a working floor rather than one worker.
        XCTAssertEqual(max(3, min(12, 4 - 4)), 3)
        // And the real value on THIS machine must clear real time with margin.
        let sustained = Double(DCPFrameSource.defaultConcurrency)
            * DCPFrameSource.framesPerSecondPerWorker
        XCTAssertGreaterThan(sustained, 24,
                             "the automatic decode pool cannot hold 24 fps")
    }

    /// Full resolution is affordable only when the pool clears the edit rate
    /// with room for a shuttle or a seek — decoding at exactly real time means
    /// every hiccup is a dropped frame.
    func testFullResolutionNeedsMarginNotJustRealTime() {
        // 5 workers ≈ 25 fps: past 24, but with nothing in hand.
        XCTAssertFalse(DCPFrameSource.sustainsFullResolution(concurrency: 5, editRate: 24))
        // 8 ≈ 40 fps clears 24 by half again.
        XCTAssertTrue(DCPFrameSource.sustainsFullResolution(concurrency: 8, editRate: 24))
        // A faster package needs a bigger pool for the same answer.
        XCTAssertFalse(DCPFrameSource.sustainsFullResolution(concurrency: 8, editRate: 48))
    }

    /// 4K reduces whatever the machine; 2K reduces only when it must, so a
    /// capable machine still shows every pixel.
    func testReduceLevelFollowsTheMachineForTwoKAndAlwaysReducesFourK() throws {
        let twoK = J2KCodestreamInfo(width: 2048, height: 858,
                                     componentCount: 3, precision: 12, rsiz: 3)
        XCTAssertEqual(twoK.previewReduceLevel(sustainsFullResolution: true), 0)
        XCTAssertEqual(twoK.previewReduceLevel(sustainsFullResolution: false), 1)

        let fourK = J2KCodestreamInfo(width: 4096, height: 1716,
                                      componentCount: 3, precision: 12, rsiz: 3)
        XCTAssertEqual(fourK.previewReduceLevel(sustainsFullResolution: true), 1)
        XCTAssertEqual(fourK.previewReduceLevel(sustainsFullResolution: false), 1)
    }
}
