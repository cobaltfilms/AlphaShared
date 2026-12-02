import XCTest
@testable import AlphaSubDCPNaming

// MARK: - What a DCNC aspect field says about the picture
//
// F-166 and S-200 are not decorations on a filename: the container letter is a
// DCI raster and the ratio is the image inside it, so the name already states
// the CPL's stored and active areas. Typing them again from a spec sheet is
// where a transcription error reaches a projector.

final class AspectFieldGeometryTests: XCTestCase {

    private func areas(_ field: String, _ resolution: String = "2K")
        -> (stored: (width: Int, height: Int), active: (width: Int, height: Int))? {
        ISDCFNameBuilder.pictureAreas(aspectField: field, resolution: resolution)
    }

    // MARK: The two the user asked for

    /// 1.66 is 5:3, and TALLER than the 1.85 flat container, so the image
    /// keeps the full height and narrows to 1800 — the area a delivered F-166
    /// package declares (Paul, 2026-11-10: a delivered feature states
    /// 1800×1080, where 1080 × 1.66 had given 1792).
    func testFlatContainerWithA166Image() throws {
        let a = try XCTUnwrap(areas("F-166"))
        XCTAssertEqual(a.stored.width, 1998)
        XCTAssertEqual(a.stored.height, 1080)
        XCTAssertEqual(a.active.width, 1800)
        XCTAssertEqual(a.active.height, 1080)
    }

    /// 1.78 is 16:9 and 1.33 is 4:3: the exact ratios, not the rounded field.
    func testTheAbbreviatedRatiosAreTheExactOnes() throws {
        XCTAssertEqual(try XCTUnwrap(areas("F-178")).active.width, 1920)
        XCTAssertEqual(try XCTUnwrap(areas("F-133")).active.width, 1440)
        XCTAssertEqual(try XCTUnwrap(areas("F-178", "4K")).active.width, 3840)
        XCTAssertEqual(try XCTUnwrap(areas("C-178")).active.width, 1920)
    }

    /// 2.00 is NARROWER than the 2.387 scope container, so the height governs
    /// again: 858 × 2.00 = 1716.
    func testScopeContainerWithA200Image() throws {
        let a = try XCTUnwrap(areas("S-200"))
        XCTAssertEqual(a.stored.width, 2048)
        XCTAssertEqual(a.stored.height, 858)
        XCTAssertEqual(a.active.width, 1716)
        XCTAssertEqual(a.active.height, 858)
    }

    // MARK: The containers themselves

    func testAContainerWithNoRatioIsItsOwnActiveArea() throws {
        let flat = try XCTUnwrap(areas("F"))
        XCTAssertEqual(flat.stored.width, 1998)
        XCTAssertEqual(flat.active.width, 1998)
        XCTAssertEqual(flat.active.height, 1080)

        let scope = try XCTUnwrap(areas("S"))
        XCTAssertEqual(scope.active.width, 2048)
        XCTAssertEqual(scope.active.height, 858)
    }

    func testTheFullContainer() throws {
        let full = try XCTUnwrap(areas("C"))
        XCTAssertEqual(full.stored.width, 2048)
        XCTAssertEqual(full.stored.height, 1080)
    }

    func testFourKDoublesTheRaster() throws {
        let a = try XCTUnwrap(areas("F-185", "4K"))
        XCTAssertEqual(a.stored.width, 3996)
        XCTAssertEqual(a.stored.height, 2160)
        XCTAssertEqual(a.active.width, 3996, "1.85 in a 1.85 container fills it")
        XCTAssertEqual(a.active.height, 2160)
    }

    // MARK: Ratios wider than their container

    /// 2.00 inside a FLAT container is wider than 1.85, so the width governs
    /// and the image is letterboxed: 1998 / 2.00 = 999 → 998, kept even.
    func testAnImageWiderThanItsContainerIsLetterboxed() throws {
        let a = try XCTUnwrap(areas("F-200"))
        XCTAssertEqual(a.active.width, 1998)
        XCTAssertEqual(a.active.height, 998)
        XCTAssertEqual(a.active.height % 2, 0, "JPEG 2000 subsampling wants even dimensions")
    }

    func testAcademyInAFlatContainer() throws {
        let a = try XCTUnwrap(areas("F-137"))
        XCTAssertEqual(a.active.height, 1080)
        XCTAssertEqual(a.active.width, 1480, "1080 × 1.37 = 1479.6 → 1480, the nearest even")
    }

    /// S-239 names the scope container itself (2048 / 858 = 2.387): dividing
    /// by 2.39 would declare an 856-line image no scope master has.
    func testARatioThatIsTheContainerFillsIt() throws {
        let scope = try XCTUnwrap(areas("S-239"))
        XCTAssertEqual(scope.active.width, 2048)
        XCTAssertEqual(scope.active.height, 858)
        let full = try XCTUnwrap(areas("C-190"))
        XCTAssertEqual(full.active.width, 2048)
        XCTAssertEqual(full.active.height, 1080)
    }

    /// The stored raster is the track file's own when it is known — a 4K
    /// package named without its 4K field still gets a 4K active area.
    func testTheActiveAreaFitsAKnownStoredRaster() throws {
        let a = try XCTUnwrap(ISDCFNameBuilder.activeArea(aspectField: "F-137",
                                                          within: (3996, 2160)))
        XCTAssertEqual(a.width, 2960)
        XCTAssertEqual(a.height, 2160)
        XCTAssertNil(ISDCFNameBuilder.activeArea(aspectField: "X-137", within: (1998, 1080)))
    }

    // MARK: Every dimension stays inside its container

    func testTheActiveAreaNeverExceedsTheStoredRaster() {
        for field in ["F", "S", "C", "F-133", "F-137", "F-166", "F-178", "F-185",
                      "F-200", "S-200", "S-235", "S-239", "S-266", "C-100", "C-190"] {
            for resolution in ["2K", "4K"] {
                guard let a = areas(field, resolution) else {
                    XCTFail("\(field) is a valid field and produced nothing")
                    continue
                }
                XCTAssertLessThanOrEqual(a.active.width, a.stored.width, "\(field) \(resolution)")
                XCTAssertLessThanOrEqual(a.active.height, a.stored.height, "\(field) \(resolution)")
                XCTAssertEqual(a.active.width % 2, 0, "\(field) \(resolution)")
                XCTAssertEqual(a.active.height % 2, 0, "\(field) \(resolution)")
            }
        }
    }

    // MARK: Refusals

    func testAFieldThatIsNotAnAspectYieldsNothing() {
        XCTAssertNil(areas("X-185"))
        XCTAssertNil(areas("S-2660"))
        XCTAssertNil(areas(""))
    }
}
