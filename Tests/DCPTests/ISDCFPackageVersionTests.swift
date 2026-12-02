import XCTest
@testable import AlphaSubDCPNaming

// MARK: - Numbering a version file
//
// A feature commonly ships several VFs against one OV — a subtitled one, a
// dubbed one, a re-grade — and without a number in the name they all arrive
// under the same folder name. DCNC puts the number in the package-type field:
// `…_SMPTE_VF-2`.
//
// The per-track VF export already claimed to produce "VF-1, VF-2 …" in its help
// text, but built the folder as `"\(isdcfName) VF-\(n)"` — appending to a name
// that already ended in `_VF`, with a space, giving `…_SMPTE_VF VF-1`.

final class ISDCFPackageVersionTests: XCTestCase {

    private func builder() -> ISDCFNameBuilder {
        var b = ISDCFNameBuilder(title: "AQuietSea")
        b.contentType = "FTR"
        b.standard = .smpte
        b.packageType = "VF"
        return b
    }

    func testABareVersionFileIsUnchanged() {
        XCTAssertTrue(builder().build().hasSuffix("_VF"),
                      "no package version means the field stays a bare VF")
    }

    func testAVersionFileCarriesItsNumber() {
        var b = builder()
        b.packageVersion = 2
        XCTAssertTrue(b.build().hasSuffix("_VF-2"), b.build())
    }

    /// There is only ever one original version, so a number left over from
    /// editing a VF must not be written into an OV's name.
    func testAnOriginalVersionNeverCarriesANumber() {
        var b = builder()
        b.packageType = "OV"
        b.packageVersion = 3
        XCTAssertTrue(b.build().hasSuffix("_OV"), b.build())
    }

    func testOutOfRangeNumbersAreDropped() {
        var b = builder()
        for v in [0, 10, -1] {
            b.packageVersion = v
            XCTAssertTrue(b.build().hasSuffix("_VF"),
                          "DCNC allows a single digit; \(v) must be omitted")
        }
    }

    // MARK: Round trip

    func testTheNumberSurvivesAReExport() {
        var b = builder()
        b.packageVersion = 4
        let parsed = ISDCFNameParser.parse(b.build())
        XCTAssertEqual(parsed.packageType, "VF")
        XCTAssertEqual(parsed.packageVersion, 4)
    }

    /// A name without one parses as no number rather than as version 1, so a
    /// re-export does not invent a `VF-1` the original never had.
    func testABareVFParsesAsNoNumber() {
        let parsed = ISDCFNameParser.parse(builder().build())
        XCTAssertEqual(parsed.packageType, "VF")
        XCTAssertNil(parsed.packageVersion)
    }

    /// The package version and the CONTENT version are different facts: FTR-2
    /// says the content changed, VF-2 says the same content was packaged again.
    func testTheContentVersionAndThePackageVersionAreIndependent() {
        var b = builder()
        b.versionNumber = 2
        b.packageVersion = 3
        let name = b.build()
        XCTAssertTrue(name.contains("_FTR-2_"), name)
        XCTAssertTrue(name.hasSuffix("_VF-3"), name)

        let parsed = ISDCFNameParser.parse(name)
        XCTAssertEqual(parsed.versionNumber, 2)
        XCTAssertEqual(parsed.packageVersion, 3)
    }
}
