import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead

/// A CPL states its edit rate on every asset, and the Bin, the reel timeline
/// and the exporter all read it from there. When the element was absent the
/// parser substituted 24/1 silently, so an unreadable rate and a genuine
/// 24 fps package looked identical — the same defect the MXF probe had.
final class CPLEditRateTests: XCTestCase {

    private func ref(_ kind: DCPAssetKind, num: Int, den: Int) -> DCPAssetRef {
        DCPAssetRef(uuid: UUID(), kind: kind,
                    editRateNum: num, editRateDen: den,
                    intrinsicDuration: 100, entryPoint: 0, duration: 100)
    }

    private var undeclared: (num: Int, den: Int) { DCPPackageReader.undeclaredEditRate }

    func testAnAssetWithNoDeclaredRateTakesTheOneItsSiblingsDeclared() {
        var reel = DCPReel(uuid: UUID())
        reel.picture  = ref(.picture,  num: undeclared.num, den: undeclared.den)
        reel.sound    = ref(.sound,    num: 25, den: 1)
        reel.subtitle = ref(.subtitle, num: undeclared.num, den: undeclared.den)

        var reels = [reel]
        DCPPackageReader.adoptDeclaredEditRate(&reels)

        XCTAssertEqual(reels[0].picture?.editRateNum, 25)
        XCTAssertEqual(reels[0].subtitle?.editRateNum, 25)
        XCTAssertEqual(reels[0].sound?.editRateNum, 25)
        XCTAssertEqual(reels[0].picture?.editRateDen, 1)
    }

    /// Reel 2's assets take reel 1's rate — a CPL runs one rate throughout.
    func testTheRateCarriesAcrossReels() {
        var first = DCPReel(uuid: UUID())
        first.picture = ref(.picture, num: 25, den: 1)
        var second = DCPReel(uuid: UUID())
        second.picture = ref(.picture, num: undeclared.num, den: undeclared.den)

        var reels = [first, second]
        DCPPackageReader.adoptDeclaredEditRate(&reels)
        XCTAssertEqual(reels[1].picture?.editRateNum, 25)
    }

    /// Fractional rates survive: 23.976 is 24000/1001, and adopting only the
    /// numerator would turn it into 24000 fps.
    func testFractionalRatesAreAdoptedWhole() {
        var reel = DCPReel(uuid: UUID())
        reel.picture = ref(.picture, num: 24000, den: 1001)
        reel.sound   = ref(.sound,   num: undeclared.num, den: undeclared.den)

        var reels = [reel]
        DCPPackageReader.adoptDeclaredEditRate(&reels)
        XCTAssertEqual(reels[0].sound?.editRateNum, 24000)
        XCTAssertEqual(reels[0].sound?.editRateDen, 1001)
    }

    /// When nothing in the package declared a rate the CPL is invalid against
    /// its own schema. 24/1 is then as good a guess as any — but no ref may
    /// escape still holding the sentinel, or a 0/0 rate divides downstream.
    func testNoRateAnywhereFallsBackWithoutLeakingTheSentinel() {
        var reel = DCPReel(uuid: UUID())
        reel.picture = ref(.picture, num: undeclared.num, den: undeclared.den)
        reel.sound   = ref(.sound,   num: undeclared.num, den: undeclared.den)

        var reels = [reel]
        DCPPackageReader.adoptDeclaredEditRate(&reels)
        XCTAssertEqual(reels[0].picture?.editRateNum, 24)
        XCTAssertEqual(reels[0].picture?.editRateDen, 1)
        XCTAssertEqual(reels[0].sound?.editRateDen, 1)
        for r in reels.flatMap({ [$0.picture, $0.sound, $0.subtitle] }).compactMap({ $0 }) {
            XCTAssertGreaterThan(r.editRateDen, 0, "a 0 denominator divides downstream")
        }
    }

    /// A package that declares its rate is left exactly as parsed.
    func testDeclaredRatesAreNotRewritten() {
        var reel = DCPReel(uuid: UUID())
        reel.picture = ref(.picture, num: 25, den: 1)
        reel.sound   = ref(.sound,   num: 48000, den: 1)

        var reels = [reel]
        DCPPackageReader.adoptDeclaredEditRate(&reels)
        XCTAssertEqual(reels[0].picture?.editRateNum, 25)
        XCTAssertEqual(reels[0].sound?.editRateNum, 48000)
    }
}
