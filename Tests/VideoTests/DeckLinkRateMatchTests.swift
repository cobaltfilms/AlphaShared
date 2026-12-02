import XCTest
import CoreGraphics
@testable import AlphaSubVideo

/// The rule that would have caught the 2026-08-11 "DeckLink lag": a 25 fps
/// composition against a card in another mode.
final class DeckLinkRateMatchTests: XCTestCase {

    private func mode(_ id: Int64, _ w: Int, _ h: Int, _ fps: Double,
                      interlaced: Bool = false) -> DeckLinkOutputMode {
        DeckLinkOutputMode(id: id, width: w, height: h, fps: fps,
                           interlaced: interlaced, name: "m\(id)")
    }

    // MARK: matches

    func testNTSCRatesAreNotEqualToTheirIntegerNeighbours() {
        XCTAssertFalse(DeckLinkRateMatch.matches(modeFPS: 24, sourceFPS: 23.976))
        XCTAssertFalse(DeckLinkRateMatch.matches(modeFPS: 30, sourceFPS: 29.97))
        XCTAssertFalse(DeckLinkRateMatch.matches(modeFPS: 60, sourceFPS: 59.94))
    }

    func testRationalNTSCRateMatchesItsRoundedForm() {
        // The SDK reports 24000/1001; a track carries 23.976.
        XCTAssertTrue(DeckLinkRateMatch.matches(modeFPS: 24000.0 / 1001.0, sourceFPS: 23.976))
    }

    func testZeroOrNegativeRatesNeverMatch() {
        XCTAssertFalse(DeckLinkRateMatch.matches(modeFPS: 0, sourceFPS: 25))
        XCTAssertFalse(DeckLinkRateMatch.matches(modeFPS: 25, sourceFPS: 0))
    }

    // MARK: mismatch

    func testMismatchNamesBothRates() {
        let m = DeckLinkRateMatch.mismatch(mode: mode(1, 1920, 1080, 24), sourceFPS: 25)
        XCTAssertEqual(m?.sourceFPS, 25)
        XCTAssertEqual(m?.outputFPS, 24)
    }

    func testNoMismatchWhenRatesAgree() {
        XCTAssertNil(DeckLinkRateMatch.mismatch(mode: mode(1, 1920, 1080, 25), sourceFPS: 25))
    }

    /// An integer multiple is still a fault: nothing in the pipeline duplicates
    /// frames, so 25 into 50p starves the card just as 25 into 24 floods it.
    func testIntegerMultipleIsStillAMismatch() {
        XCTAssertNotNil(DeckLinkRateMatch.mismatch(mode: mode(1, 1920, 1080, 50), sourceFPS: 25))
    }

    func testUnknownSourceRateReportsNothing() {
        XCTAssertNil(DeckLinkRateMatch.mismatch(mode: mode(1, 1920, 1080, 24), sourceFPS: nil))
        XCTAssertNil(DeckLinkRateMatch.mismatch(mode: nil, sourceFPS: 25))
    }

    func testMismatchFlagsWhetherTheDeviceCouldDoBetter() {
        let modes = [mode(1, 1920, 1080, 24), mode(2, 1920, 1080, 30)]
        let hopeless = DeckLinkRateMatch.mismatch(mode: modes[0], sourceFPS: 25, available: modes)
        XCTAssertEqual(hopeless?.noExactModeAvailable, true)

        let fixable = DeckLinkRateMatch.mismatch(mode: modes[0], sourceFPS: 30, available: modes)
        XCTAssertEqual(fixable?.noExactModeAvailable, false)
    }

    // MARK: preferredMode

    func testRateBeatsRaster() {
        // 2048×1080 at the wrong rate vs 1280×720 at the right one, source 2K25.
        let modes = [mode(1, 2048, 1080, 24), mode(2, 1280, 720, 25)]
        let picked = DeckLinkRateMatch.preferredMode(from: modes, sourceFPS: 25,
                                                     sourceSize: CGSize(width: 2048, height: 1080))
        XCTAssertEqual(picked?.id, 2)
    }

    func testAmongCorrectRatesTheNearestRasterWins() {
        let modes = [mode(1, 1280, 720, 25), mode(2, 1920, 1080, 25)]
        let picked = DeckLinkRateMatch.preferredMode(from: modes, sourceFPS: 25,
                                                     sourceSize: CGSize(width: 1998, height: 1080))
        XCTAssertEqual(picked?.id, 2)
    }

    func testProgressiveBreaksATie() {
        let modes = [mode(1, 1920, 1080, 25, interlaced: true), mode(2, 1920, 1080, 25)]
        let picked = DeckLinkRateMatch.preferredMode(from: modes, sourceFPS: 25)
        XCTAssertEqual(picked?.id, 2)
    }

    func testStillPicksSomethingWhenNoRateFits() {
        let modes = [mode(1, 1920, 1080, 30), mode(2, 1920, 1080, 24)]
        let picked = DeckLinkRateMatch.preferredMode(from: modes, sourceFPS: 25)
        XCTAssertEqual(picked?.id, 2, "24 is nearer 25 than 30 is")
    }

    func testEmptyDeviceOffersNothing() {
        XCTAssertNil(DeckLinkRateMatch.preferredMode(from: [], sourceFPS: 25))
    }

    // MARK: format

    func testFormatWritesRatesTheWayAnOperatorDoes() {
        XCTAssertEqual(DeckLinkRateMatch.format(fps: 25), "25")
        XCTAssertEqual(DeckLinkRateMatch.format(fps: 24000.0 / 1001.0), "23.98")
    }
}
