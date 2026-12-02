import XCTest
import CoreGraphics
import AlphaSubCore
@testable import AlphaSubVideo

final class DeckLinkDisplayModeTests: XCTestCase {

    func testFrameDurationForNTSCRatesUses1001Numerator() {
        XCTAssertEqual(DeckLinkModeMapper.frameDuration(for: .fps23_976).value, 1001)
        XCTAssertEqual(DeckLinkModeMapper.frameDuration(for: .fps23_976).scale, 24000)
        XCTAssertEqual(DeckLinkModeMapper.frameDuration(for: .fps29_97_ndf).value, 1001)
        XCTAssertEqual(DeckLinkModeMapper.frameDuration(for: .fps29_97_df).scale, 30000)
        XCTAssertEqual(DeckLinkModeMapper.frameDuration(for: .fps59_94_ndf).value, 1001)
        XCTAssertEqual(DeckLinkModeMapper.frameDuration(for: .fps59_94_df).scale, 60000)
        XCTAssertEqual(DeckLinkModeMapper.frameDuration(for: .fps47_952).value, 1001)
    }

    func testFrameDurationForIntegerRatesUsesUnitNumerator() {
        XCTAssertEqual(DeckLinkModeMapper.frameDuration(for: .fps24).value, 1)
        XCTAssertEqual(DeckLinkModeMapper.frameDuration(for: .fps25).scale, 25)
        XCTAssertEqual(DeckLinkModeMapper.frameDuration(for: .fps30).scale, 30)
        XCTAssertEqual(DeckLinkModeMapper.frameDuration(for: .fps50).scale, 50)
        XCTAssertEqual(DeckLinkModeMapper.frameDuration(for: .fps60).scale, 60)
    }

    func testComputedFPSMatchesFrameRateValue() {
        for fr in FrameRate.allCases {
            let mode = DeckLinkModeMapper.mode(naturalSize: CGSize(width: 1920, height: 1080), frameRate: fr)
            XCTAssertEqual(mode.fps, fr.value, accuracy: 0.001, "fps mismatch for \(fr)")
        }
    }

    func testModeRoundsAndCarriesPixelSize() {
        let mode = DeckLinkModeMapper.mode(naturalSize: CGSize(width: 1920.4, height: 1079.6), frameRate: .fps25)
        XCTAssertEqual(mode.width, 1920)
        XCTAssertEqual(mode.height, 1080)
        XCTAssertFalse(mode.isInterlaced)
    }

    func testModeNeverDegenerate() {
        let mode = DeckLinkModeMapper.mode(naturalSize: .zero, frameRate: .fps24)
        XCTAssertGreaterThanOrEqual(mode.width, 2)
        XCTAssertGreaterThanOrEqual(mode.height, 2)
    }

    func testLabelFormatsBroadcastFPS() {
        let mode = DeckLinkModeMapper.mode(naturalSize: CGSize(width: 1920, height: 1080), frameRate: .fps23_976)
        XCTAssertEqual(mode.label, "1080p 23.98")
    }
}
