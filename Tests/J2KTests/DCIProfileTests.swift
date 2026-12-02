import XCTest
@testable import AlphaSubJ2K

/// The geometry and budget arithmetic a package is judged on. Every number
/// here comes from DCI/SMPTE rather than from the implementation, so a change
/// to the implementation cannot quietly redefine what "2K Scope" means.
final class DCIProfileTests: XCTestCase {

    func testContainerSizes() {
        XCTAssertEqual(DCIContainer.k2.size.width, 2048)
        XCTAssertEqual(DCIContainer.k2.size.height, 1080)
        XCTAssertEqual(DCIContainer.k4.size.width, 4096)
        XCTAssertEqual(DCIContainer.k4.size.height, 2160)
    }

    func testAspectSizes() {
        XCTAssertEqual(DCIAspect.flat.size(in: .k2).width, 1998)
        XCTAssertEqual(DCIAspect.flat.size(in: .k2).height, 1080)
        XCTAssertEqual(DCIAspect.scope.size(in: .k2).width, 2048)
        XCTAssertEqual(DCIAspect.scope.size(in: .k2).height, 858)
        XCTAssertEqual(DCIAspect.full.size(in: .k2).width, 2048)

        // Every 4K essence is exactly twice its 2K counterpart on each axis.
        for aspect in DCIAspect.allCases {
            let two = aspect.size(in: .k2)
            let four = aspect.size(in: .k4)
            XCTAssertEqual(four.width, two.width * 2, "\(aspect) width")
            XCTAssertEqual(four.height, two.height * 2, "\(aspect) height")
        }
    }

    /// A 16:9 master belongs in Flat, not Full — 1.78 is nearer 1.85 than
    /// 1.90, and this is the choice a projectionist would make.
    func testAspectSelectionFromRatio() {
        XCTAssertEqual(DCIAspect.closest(toRatio: 16.0 / 9.0), .flat)
        XCTAssertEqual(DCIAspect.closest(toRatio: 1.85), .flat)
        XCTAssertEqual(DCIAspect.closest(toRatio: 2.39), .scope)
        XCTAssertEqual(DCIAspect.closest(toRatio: 2.35), .scope)
        XCTAssertEqual(DCIAspect.closest(toRatio: 1.90), .full)
    }

    func testContainerSelectionFromSize() {
        XCTAssertEqual(DCIContainer.fitting(width: 1920, height: 1080), .k2)
        XCTAssertEqual(DCIContainer.fitting(width: 2048, height: 858), .k2)
        XCTAssertEqual(DCIContainer.fitting(width: 3840, height: 2160), .k4)
        XCTAssertEqual(DCIContainer.fitting(width: 4096, height: 1716), .k4)
    }

    /// 250 Mb/s spread over the frames of one second.
    func testFrameBudgetFallsWithRate() {
        XCTAssertEqual(DCIFrameRate.fps24.maximumFrameBytes, 1_302_083)
        XCTAssertEqual(DCIFrameRate.fps25.maximumFrameBytes, 1_250_000)
        XCTAssertEqual(DCIFrameRate.fps48.maximumFrameBytes, 651_041)
        XCTAssertEqual(DCIFrameRate.fps60.maximumFrameBytes, 520_833)
    }

    /// 23.976 is the rate most likely to arrive and the one a DCP may not
    /// declare. It must come back as a CONFORM, not as a match.
    func testNearestRateFlagsAConform() {
        let ntsc = DCIFrameRate.nearest(to: 23.976)
        XCTAssertEqual(ntsc.rate, .fps24)
        XCTAssertFalse(ntsc.exact, "23.976 is not a DCI rate and must not be reported as one")

        let pal = DCIFrameRate.nearest(to: 25.0)
        XCTAssertEqual(pal.rate, .fps25)
        XCTAssertTrue(pal.exact)

        XCTAssertEqual(DCIFrameRate.nearest(to: 29.97).rate, .fps30)
        XCTAssertFalse(DCIFrameRate.nearest(to: 29.97).exact)
    }

    func testFourKRejectsHighFrameRates() {
        XCTAssertTrue(DCIFrameRate.fps48.isAllowed(in: .k2))
        XCTAssertFalse(DCIFrameRate.fps48.isAllowed(in: .k4))
        XCTAssertTrue(DCIFrameRate.fps30.isAllowed(in: .k4))

        let bad = DCIProfile(container: .k4, aspect: .flat, frameRate: .fps60)
        XCTAssertFalse(bad.conformanceProblems.isEmpty)
        let good = DCIProfile(container: .k4, aspect: .flat, frameRate: .fps24)
        XCTAssertTrue(good.conformanceProblems.isEmpty)
    }

    func testUncompressedFrameSize() {
        // 2048 x 858 x 3 components x 2 bytes for 12 bits.
        let scope = DCIProfile(container: .k2, aspect: .scope, frameRate: .fps24)
        XCTAssertEqual(scope.uncompressedFrameBytes, 2048 * 858 * 3 * 2)
    }

    func testNonTwelveBitIsFlagged() {
        let eight = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24, bitDepth: 8)
        XCTAssertFalse(eight.conformanceProblems.isEmpty)
    }
}
