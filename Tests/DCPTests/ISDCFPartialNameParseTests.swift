import XCTest
@testable import AlphaSubDCPNaming

// MARK: - Parsing a name that is still being typed
//
// The CPL tab strip labels each tab by parsing the composition title, so this
// parser runs on EVERY keystroke while the operator renames a CPL — which means
// it spends most of its time looking at names that are not valid DCNC yet.
//
// It crashed the app. `field.contains("-")` was taken as "there is a rating
// after the dash", but `split` omits empty subsequences, so a half-typed "FR-"
// splits to ["FR"] and indexing [1] trapped. Backspacing a rating was enough:
//
//     Exception Type: EXC_BREAKPOINT (SIGTRAP)
//     … Button.init(action:label:) … ForEachChild.updateValue()
//
// Every case below is a real intermediate state of typing or deleting one of
// these names, so the parser must survive all of them.
final class ISDCFPartialNameParseTests: XCTestCase {

    /// THE CRASH: a territory field whose rating has just been backspaced away.
    func testTrailingDashInTerritoryFieldDoesNotTrap() {
        let name = "SampleFilm_FTR_F-166_FR-XX_FR-_51_2K_CHA_20260828_CBT_SMPTE_OV"
        let parsed = ISDCFNameParser.parse(name)
        XCTAssertEqual(parsed.territory, "FR")
        XCTAssertNil(parsed.rating, "a dash with nothing after it is not a rating")
    }

    /// A complete rating still parses — the fix must not cost the feature.
    func testCompleteRatingStillParses() {
        let name = "SampleFilm_FTR_F-166_FR-XX_FR-12_51_2K_CHA_20260828_CBT_SMPTE_OV"
        let parsed = ISDCFNameParser.parse(name)
        XCTAssertEqual(parsed.territory, "FR")
        XCTAssertEqual(parsed.rating, "12")
    }

    /// Deleting the whole name, one character at a time, from the far end.
    /// Every prefix of a real name is a state the operator passes through.
    func testEveryPrefixOfARealNameParses() {
        let full = "SampleFilm_FTR-2_F-166_FR-EN_FR-12_51_2K_CHA_20260901_CBT_SMPTE_VF-2"
        for end in 0...full.count {
            let partial = String(full.prefix(end))
            _ = ISDCFNameParser.parse(partial)   // must not trap
        }
    }

    /// …and every suffix, which is what selecting from the left and typing
    /// over it produces.
    func testEverySuffixOfARealNameParses() {
        let full = "SampleFilm_FTR-2_F-166_FR-EN_FR-12_51_2K_CHA_20260901_CBT_SMPTE_VF-2"
        for start in 0...full.count {
            let partial = String(full.dropFirst(start))
            _ = ISDCFNameParser.parse(partial)
        }
    }

    /// Degenerate shapes: dashes and separators with nothing around them.
    func testDegenerateFieldsDoNotTrap() {
        for name in ["", "-", "_", "-_-", "____", "A_B_C_D", "A_B_C_-",
                     "x_y_z_FR-", "x_y_z_-12", "F-_S-_C-_-", "SampleFilm_FTR_F-_FR-_-"] {
            _ = ISDCFNameParser.parse(name)
        }
    }
}
