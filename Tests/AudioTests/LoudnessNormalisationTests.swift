import XCTest
@testable import AlphaSubAudio

final class LoudnessNormalisationTests: XCTestCase {

    func testGainIsTheDistanceToTheTarget() {
        let plan = LoudnessNormalisation.plan(measuredLeqM: 79, target: 85, peakDBFS: -10)
        XCTAssertEqual(plan.gainDB, 6.0, accuracy: 1e-9)
    }

    func testLoweringAProgrammeGivesNegativeGain() {
        let plan = LoudnessNormalisation.plan(measuredLeqM: 88, target: 82, peakDBFS: -3)
        XCTAssertEqual(plan.gainDB, -6.0, accuracy: 1e-9)
        XCTAssertFalse(plan.clips, "coming down can never clip")
    }

    // The case the type exists for: a correct gain that ruins the deliverable.
    func testRaisingAHotProgrammeIsReportedAsClipping() {
        let plan = LoudnessNormalisation.plan(measuredLeqM: 79, target: 85, peakDBFS: -2)
        XCTAssertEqual(plan.gainDB, 6.0, accuracy: 1e-9)
        XCTAssertEqual(plan.resultingPeakDBFS, 4.0, accuracy: 1e-9)
        XCTAssertTrue(plan.clips)
        XCTAssertEqual(plan.overshootDB, 4.0, accuracy: 1e-9)
        XCTAssertEqual(plan.maximumSafeGainDB, 2.0, accuracy: 1e-9,
                       "the operator needs to know what they CAN take")
    }

    func testAPlanThatFitsExactlyDoesNotCountAsClipping() {
        let plan = LoudnessNormalisation.plan(measuredLeqM: 79, target: 85, peakDBFS: -6)
        XCTAssertEqual(plan.resultingPeakDBFS, 0.0, accuracy: 1e-9)
        XCTAssertFalse(plan.clips, "landing exactly on full scale is not over it")
        XCTAssertEqual(plan.overshootDB, 0.0, accuracy: 1e-9)
    }

    func testLinearGainMatchesTheDecibelFigure() {
        XCTAssertEqual(LoudnessNormalisation.plan(measuredLeqM: 79, target: 85, peakDBFS: -20)
            .linearGain, 1.99526, accuracy: 1e-4)
        XCTAssertEqual(LoudnessNormalisation.plan(measuredLeqM: 85, target: 85, peakDBFS: -20)
            .linearGain, 1.0, accuracy: 1e-9)
    }

    func testLUFSTargetsUseTheSameArithmetic() {
        let plan = LoudnessNormalisation.plan(measuredLUFS: -18, targetLUFS: -23, peakDBFS: -1)
        XCTAssertEqual(plan.gainDB, -5.0, accuracy: 1e-9)
        XCTAssertEqual(plan.resultingPeakDBFS, -6.0, accuracy: 1e-9)
    }

    func testApplyingGainScalesTheSamples() {
        var samples: [Float] = [0.1, -0.2, 0.4]
        LoudnessNormalisation.applyGain(6.0206, to: &samples)   // ×2
        XCTAssertEqual(samples[0], 0.2, accuracy: 1e-4)
        XCTAssertEqual(samples[1], -0.4, accuracy: 1e-4)
        XCTAssertEqual(samples[2], 0.8, accuracy: 1e-4)
    }

    func testApplyingGainDoesNotSecretlyLimit() {
        // If the operator was warned and went ahead, the overs must remain
        // visible rather than being quietly squashed here.
        var samples: [Float] = [0.9]
        LoudnessNormalisation.applyGain(6.0206, to: &samples)
        XCTAssertEqual(samples[0], 1.8, accuracy: 1e-3)
    }

    func testZeroGainLeavesSamplesUntouched() {
        var samples: [Float] = [0.123, -0.456]
        let original = samples
        LoudnessNormalisation.applyGain(0, to: &samples)
        XCTAssertEqual(samples, original)
    }
}
