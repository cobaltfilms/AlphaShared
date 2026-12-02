import XCTest
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

// MARK: - The PKL AnnotationText in a multi-CPL package
//
// ClairMeta rejects a package where the PKL AnnotationText is not a prefix of
// every CPL's ContentTitleText ("Multi CPLs package shall use a common
// denominator of all CPL titles as the PKL AnnotationText"). The writer used
// to emit `request.packageName` — the folder name — which fails as soon as
// the folder is named with the ISDCF "XX" language wildcard while the CPLs
// carry concrete language tags:
//
//   PKL:  ExampleFilm_FTR-25_S_FR-XX_INT_71_2K_2K_20260812_ALS_SMPTE_OV
//   CPL:  ExampleFilm_FTR-25_S_FR-EN_INT_71_2K_2K_20260812_ALS_SMPTE_OV
//
// The answer is what the CPL titles have in common, which passes the check by
// construction — ended where a name can end, so that it does not read as a
// truncated one.

final class PKLAnnotationTests: XCTestCase {

    private func request(packageName: String = "Package",
                         cplNames: [String]) -> DCPPackageWriter.Request {
        DCPPackageWriter.Request(
            packageName: packageName,
            versions: cplNames.map {
                DCPPackageWriter.SubtitleVersion(cplName: $0, reels: [])
            },
            frameRate: .fps24)
    }

    /// A single CPL is the one case RDD 52 §9.1 constrains to an exact match:
    /// the PKL annotation IS the CPL's ContentTitleText, whatever the folder
    /// happens to be called.
    func testSingleCPLMatchesTheCPLTitleExactly() {
        let r = request(packageName: "Film_DCP",
                        cplNames: ["Film_FTR_S_FR-EN_INT_51_2K_20260812_ALS_SMPTE_OV"])
        XCTAssertEqual(DCPPackageWriter.pklAnnotation(r),
                       "Film_FTR_S_FR-EN_INT_51_2K_20260812_ALS_SMPTE_OV")
    }

    /// The regression: a folder named with the XX wildcard next to CPLs with
    /// concrete subtitle languages.
    func testMultiCPLAnnotationIsTheCommonDenominator() {
        let r = request(
            packageName: "ExampleFilm_FTR-25_S_FR-XX_INT_71_2K_2K_20260812_ALS_SMPTE_OV",
            cplNames: [
                "ExampleFilm_FTR-25_S_FR-EN_INT_71_2K_2K_20260812_ALS_SMPTE_OV",
                "ExampleFilm_FTR-25_S_FR-DE_INT_71_2K_2K_20260812_ALS_SMPTE_OV",
                "ExampleFilm_FTR-25_S_FR-IT_INT_71_2K_2K_20260812_ALS_SMPTE_OV",
            ])
        let annotation = DCPPackageWriter.pklAnnotation(r)
        XCTAssertEqual(annotation, "ExampleFilm_FTR-25_S_FR")
        for title in r.versions.map(\.cplName) {
            XCTAssertTrue(title.hasPrefix(annotation ?? ""),
                          "ClairMeta's common-denominator check fails on \(title)")
        }
    }

    /// Reported from a QC report, where the annotation was quoted in a
    /// warning as `AQuietSea_SHR_S-220_EN-`: the longest common prefix of
    /// an EN-XX and an EN-EN title stops on the hyphen between the two
    /// languages, and a name that ends on a hyphen looks cut off.
    func testTheAnnotationDoesNotEndOnASeparator() {
        let r = request(cplNames: [
            "AQuietSea_SHR_S-220_EN-XX_BE_51_2K_ALS_20261111_CBT_IOP_OV",
            "AQuietSea_SHR_S-220_EN-EN_BE_51_2K_ALS_20261111_CBT_IOP_OV",
        ])
        XCTAssertEqual(DCPPackageWriter.pklAnnotation(r), "AQuietSea_SHR_S-220_EN")
    }

    /// EN-FR and EN-FI part after the F: the common prefix would end in the
    /// middle of a language code. It goes back to the separator before it.
    func testTheAnnotationDoesNotEndInsideAWord() {
        XCTAssertEqual(DCPPackageWriter.commonDenominator(of: [
            "Film_FTR_S_EN-FR_INT_51_2K_OV", "Film_FTR_S_EN-FI_INT_51_2K_OV",
        ]), "Film_FTR_S_EN")
        XCTAssertEqual(DCPPackageWriter.commonDenominator(of: [
            "Film_FTR-1_F_FR-XX_51_2K_OV", "Film_FTR-2_F_FR-XX_51_2K_OV",
        ]), "Film_FTR")
    }

    /// Where the common part is itself a whole name, it is kept whole.
    func testAWholeFieldInCommonIsKept() {
        XCTAssertEqual(DCPPackageWriter.commonDenominator(of: ["Film_OV", "Film_OV_v2"]), "Film_OV")
        XCTAssertEqual(DCPPackageWriter.commonDenominator(of: ["Film_FR_OV", "Film_NL_OV"]), "Film")
        XCTAssertEqual(DCPPackageWriter.commonDenominator(of: ["Film OV", "Film VF"]), "Film")
    }

    /// Titles that part inside their first word have no boundary to go back
    /// to. What they share still satisfies ClairMeta; the folder name would
    /// not.
    func testTitlesThatPartInTheirFirstWordKeepWhatTheyShare() {
        XCTAssertEqual(DCPPackageWriter.commonDenominator(of: ["FilmA_OV", "FilmB_OV"]), "Film")
        XCTAssertNil(DCPPackageWriter.commonDenominator(of: ["Alpha_OV", "Beta_OV"]))
    }

    /// Whatever is trimmed, the result is a prefix of every title — the one
    /// property ClairMeta's multi-CPL rule tests.
    func testTheDenominatorIsAlwaysAPrefixOfEveryTitle() {
        let sets = [
            ["A_B-C_D", "A_B-E_D"], ["A_B-CD", "A_B-CE"], ["AB", "AC"], ["A-", "A-B"],
            ["Film_FTR_S_EN-FR_OV", "Film_FTR_S_EN-FI_OV", "Film_FTR_S_EN-XX_OV"],
        ]
        for titles in sets {
            let denominator = DCPPackageWriter.commonDenominator(of: titles)
            for title in titles {
                XCTAssertTrue(title.hasPrefix(denominator ?? "\u{0}"), "\(titles) → \(denominator ?? "nil")")
            }
            XCTAssertFalse(denominator?.isEmpty ?? false)
        }
    }

    /// Two titles sharing nothing cannot satisfy the check; keep the folder
    /// name rather than ship an empty annotation easyDCP rejects.
    func testNoCommonPrefixFallsBackToThePackageName() {
        let r = request(packageName: "Package",
                        cplNames: ["Alpha_OV", "Beta_OV"])
        XCTAssertEqual(DCPPackageWriter.pklAnnotation(r), "Package")
    }

    // MARK: - ClairMeta cannot pass a multi-CPL package
    //
    // Having written the common denominator the checker asks for, a four-CPL
    // package still collected four warnings. `dcp_check_cpl.py` reads:
    //
    //     if is_multi_cpl and at and not ct.startswith(at):
    //         error("...common denominator...")
    //     elif at and at != ct:
    //         error("...mismatch...")
    //
    // The `elif` does not re-test `is_multi_cpl`, so satisfying the first rule
    // falls straight into an equality test no multi-CPL package can meet. The
    // finding is demoted to a note that says so, and only when ClairMeta's own
    // rule is demonstrably satisfied.

    private func mismatch(title: String, annotation: String) -> String {
        "CPL ContentTitleText / PKL AnnotationText mismatch : \(title) / \(annotation)"
    }

    /// The delivery that exposed it: annotation IS the common denominator, so
    /// ClairMeta's multi-CPL rule passed and the equality branch fired anyway.
    func testTheCommonDenominatorFindingIsRecognisedAsAFalsePositive() {
        // As written since the annotation ends on a whole field, and as
        // packages already delivered carry it.
        for annotation in ["ExampleFilm_FTR-25_S_FR", "ExampleFilm_FTR-25_S_FR-"] {
            for language in ["XX", "DE", "EN", "IT"] {
                let title = "ExampleFilm_FTR-25_S_FR-\(language)_INT_71_2K_2K_20260814_ALS_SMPTE_OV"
                XCTAssertTrue(
                    DCPValidator.isMultiCPLAnnotationFalsePositive(
                        mismatch(title: title, annotation: annotation)),
                    "\(language) should be recognised as ClairMeta's own defect")
            }
        }
    }

    /// An annotation that is NOT a prefix of the title is a real finding —
    /// ClairMeta's first branch would have raised it, and demoting it would
    /// hide a genuinely malformed PKL.
    func testAnUnrelatedAnnotationIsStillAWarning() {
        XCTAssertFalse(DCPValidator.isMultiCPLAnnotationFalsePositive(
            mismatch(title: "Film_FTR_S_FR-EN_INT_51_2K_20260812_ALS_SMPTE_OV",
                     annotation: "SomethingElse")))
    }

    /// An empty annotation is what easyDCP fails the package for. Never demote
    /// it, whatever ClairMeta calls it.
    func testAnEmptyAnnotationIsStillAWarning() {
        XCTAssertFalse(DCPValidator.isMultiCPLAnnotationFalsePositive(
            mismatch(title: "Film_OV", annotation: "")))
    }

    /// Other checks keep their severity — the demotion is keyed to this one
    /// message, not to "anything mentioning AnnotationText".
    func testUnrelatedFindingsAreUntouched() {
        XCTAssertFalse(DCPValidator.isMultiCPLAnnotationFalsePositive(
            "CPL ContentTitleText / AnnotationText mismatch : Film_OV / Other"))
        XCTAssertFalse(DCPValidator.isMultiCPLAnnotationFalsePositive(
            "Invalid Sound ChannelCount, should be an even number, got 7"))
    }
}
