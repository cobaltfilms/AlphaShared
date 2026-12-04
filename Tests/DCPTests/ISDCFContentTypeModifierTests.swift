import XCTest
@testable import AlphaSubDCPNaming

// MARK: - The DCNC content-type modifiers
//
// `FTR-2-25` is a feature, version 2, at 25 fps. ISDCF DCNC 9.6 fixes the order
// of that field's modifiers:
//
//     Type[-Version][-Temp][-Pre][-RedBand][-TheatreChain]
//         [-Dimension][-MasteringLuminance][-FrameRate][-DVis][-EC]
//
// The parser used to read the type and throw the whole tail away — it looked
// only for a bare `2D`/`3D` — so re-exporting an `FTR-2` package renamed it
// `FTR` and wrote ST 429-16 `<VersionNumber>1</VersionNumber>`. Two cuts of one
// feature both declaring version 1 is how a booth plays the wrong one.
//
// Order matters because two of the slots are bare integers: Version is a single
// digit, FrameRate is one or more. Taking whichever came first as the frame rate
// would read `FTR-2-25` as a 2 fps package.

final class ISDCFContentTypeModifierTests: XCTestCase {

    private func parse(_ contentTypeField: String) -> ISDCFNameParser {
        ISDCFNameParser.parse(
            "Film_\(contentTypeField)_S-239_EN-XX_INT_51_2K_STU_20260812_FAC_SMPTE_OV")
    }

    // MARK: Parsing

    /// The reported name.
    func testVersionAndFrameRateAreBothRead() {
        let p = parse("FTR-2-25")
        XCTAssertEqual(p.contentType, "FTR")
        XCTAssertEqual(p.versionNumber, 2)
        XCTAssertEqual(p.frameRate, 25)
    }

    func testAVersionOnItsOwn() {
        let p = parse("FTR-2")
        XCTAssertEqual(p.versionNumber, 2)
        XCTAssertNil(p.frameRate)
    }

    func testNoModifiersAtAll() {
        let p = parse("FTR")
        XCTAssertNil(p.versionNumber)
        XCTAssertNil(p.frameRate)
        XCTAssertNil(p.dimension)
    }

    /// Dimension sits between Version and FrameRate, and all three coexist.
    func testVersionDimensionAndFrameRateTogether() {
        let p = parse("FTR-2-3D-48")
        XCTAssertEqual(p.versionNumber, 2)
        XCTAssertEqual(p.dimension, "3D")
        XCTAssertEqual(p.frameRate, 48)
    }

    /// The dimension-only case the old parser handled must keep working.
    func testDimensionWithoutAVersion() {
        let p = parse("SHR-2D")
        XCTAssertEqual(p.contentType, "SHR")
        XCTAssertNil(p.versionNumber)
        XCTAssertEqual(p.dimension, "2D")
    }

    /// Slots we do not model are skipped, not misread as the fields that follow.
    func testUnmodelledModifiersAreSkipped() {
        let p = parse("FTR-2-Temp-3D-14fl-25")
        XCTAssertEqual(p.versionNumber, 2)
        XCTAssertEqual(p.dimension, "3D")
        XCTAssertEqual(p.frameRate, 25, "the mastering luminance must not be taken for the rate")
    }

    /// `RTG-F` / `RTG-T` are two-token type names; the second token is part of
    /// the type, not a version.
    func testTheRatingTypesSecondTokenIsNotAVersion() {
        let p = parse("RTG-F-2-25")
        XCTAssertEqual(p.contentType, "RTG")
        XCTAssertEqual(p.versionNumber, 2)
        XCTAssertEqual(p.frameRate, 25)
    }

    /// Matches ClairMeta's DCNC grammar, which tries Version before
    /// TheatreChain — a lone digit is a version.
    func testALoneDigitIsAVersionNotATheatreChain() {
        XCTAssertEqual(parse("FTR-5").versionNumber, 5)
    }

    // MARK: Building

    private func built(version: Int?, frameRate: Int?, dimension: String = "") -> String {
        var b = ISDCFNameBuilder(title: "Film")
        b.contentType = "FTR"
        b.dimension = dimension
        b.versionNumber = version
        b.frameRate = frameRate
        return b.build().split(separator: "_")[1].description
    }

    func testTheBuilderEmitsVersionThenDimensionThenRate() {
        XCTAssertEqual(built(version: 2, frameRate: 25), "FTR-2-25")
        XCTAssertEqual(built(version: 2, frameRate: 48, dimension: "3D"), "FTR-2-3D-48")
    }

    /// `nil` omits the modifier; the builder otherwise emits what it is told.
    ///
    /// It deliberately does NOT suppress version 1: DCNC accepts an explicit
    /// `-1`, and houses do ship `SHR-1` (the naming helper's own help text cites
    /// it). Whether an absent modifier or a written `1` is preferable is a
    /// policy question, and it belongs to the caller — the authoring panel maps
    /// its stepper's 1 to nil so existing names stay byte-identical.
    func testNilOmitsTheModifierAndOneIsStillExpressible() {
        XCTAssertEqual(built(version: nil, frameRate: nil), "FTR")
        XCTAssertEqual(built(version: 1, frameRate: nil), "FTR-1")
    }

    /// DCNC's version modifier is a single digit, so a two-digit version cannot
    /// be stated and must not be emitted as one.
    func testAVersionBeyondNineIsNotEmitted() {
        XCTAssertEqual(built(version: 12, frameRate: nil), "FTR")
    }

    func testTheRateIsOmittedWhenAbsent() {
        XCTAssertEqual(built(version: 3, frameRate: nil), "FTR-3")
    }

    // MARK: Round trip

    func testAFullNameSurvivesParseAndRebuild() {
        let original = "ExampleFilm_FTR-2-25_S_IT-EN_INT_51_2K_XYZ_20260812_CBT_SMPTE_VF"
        let p = ISDCFNameParser.parse(original)
        XCTAssertEqual(p.versionNumber, 2)
        XCTAssertEqual(p.frameRate, 25)

        var b = ISDCFNameBuilder(title: p.title ?? "")
        b.contentType = p.contentType ?? "FTR"
        b.versionNumber = p.versionNumber
        b.frameRate = p.frameRate
        XCTAssertEqual(b.build().split(separator: "_")[1].description, "FTR-2-25",
                       "the content-type field must survive a round trip intact")
    }
}

// MARK: - The projector-aspect field
//
// `<container>[-<image ratio×100>]`. The letter is the projector container
// (F = 1.85 flat, S = 2.39 scope, C = 1.90 full) and the number is the ratio of
// the IMAGE inside it — DCNC allows any 1–3 digits, so F-200, S-200 and S-266
// are all legal and no fixed list can hold them. The helper's control is
// therefore free text, which is also why a typo needs catching.
//
// The two halves are independent on purpose: F-133 is 1.33 content pillarboxed
// in the flat container. So the number must never be compared against the CPL's
// ScreenAspectRatio, which describes the container.

final class ISDCFAspectFieldTests: XCTestCase {

    // MARK: Grammar

    func testTheCommonFieldsAreValid() {
        for field in ["F", "S", "C", "F-185", "S-239", "C-190",
                      "F-133", "F-166", "F-200", "S-200", "S-266", "C-100", "S-1"] {
            XCTAssertTrue(ISDCFNameBuilder.isValidAspectField(field), field)
        }
    }

    func testMalformedFieldsAreRejected() {
        for field in ["", "X-185", "FS-185", "F-", "F-1234", "F-18A",
                      "-185", "F-185-2", "185"] {
            XCTAssertFalse(ISDCFNameBuilder.isValidAspectField(field), field)
        }
    }

    /// Every quick-pick the helper offers must itself be a legal field —
    /// otherwise the list is a source of malformed names.
    func testEveryRegistryEntryIsValid() {
        for entry in ISDCFNameBuilder.aspectRatios {
            XCTAssertTrue(ISDCFNameBuilder.isValidAspectField(entry.code), entry.code)
        }
    }

    /// The ratios the operator asked to be able to type are all offered.
    func testTheRequestedRatiosAreOffered() {
        let codes = Set(ISDCFNameBuilder.aspectRatios.map(\.code))
        for code in ["F-133", "F-166", "F-200", "S-200", "S-266"] {
            XCTAssertTrue(codes.contains(code), "\(code) should be a quick-pick")
        }
    }

    // MARK: Parsing

    private func parse(_ aspectField: String) -> ISDCFNameParser {
        ISDCFNameParser.parse(
            "Film_FTR_\(aspectField)_EN-XX_INT_51_2K_STU_20260812_FAC_SMPTE_OV")
    }

    func testAnUnusualRatioIsRead() {
        let p = parse("S-266")
        XCTAssertEqual(p.aspect, "S-266")
        XCTAssertEqual(p.imageAspectRatio, 266)
    }

    func testAContainerWithNoRatio() {
        let p = parse("S")
        XCTAssertEqual(p.aspect, "S")
        XCTAssertNil(p.imageAspectRatio)
    }

    /// The old length test accepted `F-1234` as an aspect and then stopped
    /// looking, so one typo cost every field after it. The grammar decides now,
    /// and the rest of the name still parses.
    func testAMalformedAspectDoesNotSwallowTheRestOfTheName() {
        let p = ISDCFNameParser.parse(
            "Film_FTR_F-1234_EN-XX_INT_51_2K_STU_20260812_FAC_SMPTE_OV")
        XCTAssertNotEqual(p.aspect, "F-1234")
        XCTAssertEqual(p.audioConfig, "51", "the audio field must still be found")
        XCTAssertEqual(p.resolution, "2K")
        XCTAssertEqual(p.packageType, "OV")
    }

    // MARK: Building

    private func aspectField(container: String, ratio: String) -> String {
        var b = ISDCFNameBuilder(title: "Film")
        b.contentType = "FTR"
        b.aspect = container
        b.aspectRatio = ratio
        return b.build().split(separator: "_")[2].description
    }

    func testAnUnusualRatioIsEmitted() {
        XCTAssertEqual(aspectField(container: "S", ratio: "266"), "S-266")
        XCTAssertEqual(aspectField(container: "F", ratio: "200"), "F-200")
    }

    func testAnEmptyRatioLeavesTheBareContainer() {
        XCTAssertEqual(aspectField(container: "S", ratio: ""), "S")
    }

    /// A typo must not reach the package: non-digits are dropped and the ratio is
    /// capped at the three digits the convention allows.
    func testATypedRatioIsSanitised() {
        XCTAssertEqual(aspectField(container: "F", ratio: "18A5"), "F-185")
        XCTAssertEqual(aspectField(container: "S", ratio: "2660"), "S-266")
        XCTAssertEqual(aspectField(container: "F", ratio: "abc"), "F")
    }

    /// The combined form typed straight into the field still works — that is what
    /// the helper's control binds to.
    func testACombinedFieldPassesThrough() {
        var b = ISDCFNameBuilder(title: "Film")
        b.contentType = "FTR"
        b.aspect = "S-266"
        b.aspectRatio = ""
        XCTAssertEqual(b.build().split(separator: "_")[2].description, "S-266")
    }

    func testRoundTrip() {
        for field in ["F-133", "F-166", "F-200", "S-200", "S-266", "C-190", "S"] {
            let p = parse(field)
            XCTAssertEqual(p.aspect, field, "\(field) must survive a parse")
        }
    }

    // MARK: Custom modifiers keep their case (AlphaDCP #6)

    func testCustomModifiersKeepTheOperatorsCase() {
        var b = ISDCFNameBuilder(title: "Film")
        b.contentType = "SHR"
        b.customModifiers = "AltCut"
        XCTAssertTrue(b.build().hasPrefix("Film_SHR-AltCut_"), b.build())
        b.customModifiers = "ALTCUT"
        XCTAssertTrue(b.build().hasPrefix("Film_SHR-ALTCUT_"), b.build())
        b.customModifiers = "alt cut_2"
        XCTAssertTrue(b.build().hasPrefix("Film_SHR-alt-cut-2_"), b.build())
        b.customModifiers = "é/x"
        XCTAssertTrue(b.build().hasPrefix("Film_SHR-x_"), "outside ASCII letters, digits and hyphens is dropped: \(b.build())")
    }
}
