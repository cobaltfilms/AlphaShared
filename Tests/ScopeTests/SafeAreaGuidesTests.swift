import XCTest
import CoreGraphics
@testable import AlphaSubScopes

final class SafeAreaGuidesTests: XCTestCase {

    private let scope = CGRect(x: 0, y: 0, width: 2048, height: 858)

    /// RP 218: action safe is 93% of each axis, title safe 90%, both centred.
    func testSafeRectsMatchRP218() {
        guard let action = SafeAreaGuides.rect(for: .actionSafe, in: scope) else {
            return XCTFail("no action-safe rect")
        }
        XCTAssertEqual(action.width, 2048 * 0.93, accuracy: 0.5)
        XCTAssertEqual(action.height, 858 * 0.93, accuracy: 0.5)
        XCTAssertEqual(action.midX, scope.midX, accuracy: 0.001)
        XCTAssertEqual(action.midY, scope.midY, accuracy: 0.001)

        guard let title = SafeAreaGuides.rect(for: .titleSafe, in: scope) else {
            return XCTFail("no title-safe rect")
        }
        XCTAssertEqual(title.width, 2048 * 0.90, accuracy: 0.5)
        XCTAssertTrue(action.contains(title), "title safe sits inside action safe")
    }

    func testTheGuidesWithNoRectSaySo() {
        XCTAssertNil(SafeAreaGuides.rect(for: .centre, in: scope))
        XCTAssertNil(SafeAreaGuides.rect(for: .frame, in: scope))
    }

    /// The guides are fractions of the PICTURE. On a Scope frame they must sit
    /// inside 858 lines, not inside the 1080-line container — a title placed
    /// "safely" against the container would be in the letterbox bar.
    func testGuidesFollowTheEssenceNotTheContainer() {
        guard let onScope = SafeAreaGuides.rect(for: .titleSafe, in: scope),
              let onFull = SafeAreaGuides.rect(for: .titleSafe,
                                               in: CGRect(x: 0, y: 0, width: 2048, height: 1080))
        else { return XCTFail("no rects") }
        XCTAssertLessThan(onScope.height, onFull.height)
        XCTAssertEqual(onScope.width, onFull.width, accuracy: 0.5)
    }

    /// A Scope mask on a Full container letterboxes; a Flat mask on a Scope
    /// frame pillarboxes. Both keep the centre.
    func testMaskRectLetterboxesAndPillarboxes() {
        let full = CGRect(x: 0, y: 0, width: 2048, height: 1080)
        let scopeMask = SafeAreaGuides.maskRect(ratio: 2048.0 / 858.0, in: full)
        XCTAssertEqual(scopeMask.width, 2048, accuracy: 0.5)
        XCTAssertEqual(scopeMask.height, 858, accuracy: 1)
        XCTAssertEqual(scopeMask.midY, full.midY, accuracy: 0.001)

        let flatMask = SafeAreaGuides.maskRect(ratio: 1998.0 / 1080.0, in: scope)
        XCTAssertEqual(flatMask.height, 858, accuracy: 0.5)
        XCTAssertLessThan(flatMask.width, scope.width)
        XCTAssertEqual(flatMask.midX, scope.midX, accuracy: 0.001)
    }

    func testAMatchingMaskChangesNothing() {
        let mask = SafeAreaGuides.maskRect(ratio: scope.width / scope.height, in: scope)
        XCTAssertEqual(mask.width, scope.width, accuracy: 0.5)
        XCTAssertEqual(mask.height, scope.height, accuracy: 0.5)
    }
}
