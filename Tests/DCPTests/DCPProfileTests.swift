import XCTest
@testable import AlphaSubDCPNaming

// MARK: - What the profile is called, and what it is stored as
//
// The plain-SMPTE profile was labelled "SMPTE 422" in the UI while its own
// comment described it as ST 429-2. There is no SMPTE 422 in digital cinema —
// the DCP suite is ST 429 — so the label was simply wrong, and it was on
// screen in a mastering tool, next to a standard number a lab reads.
//
// The raw value could not follow it: `smpte422` is written into every saved
// project, and renaming it would make existing documents fail to decode.

final class DCPProfileTests: XCTestCase {

    /// Both SMPTE profiles are named by the documents a validation report
    /// cites: the schema is ST 429-2, and "Bv2.1" is the application profile
    /// RDD 52 defines rather than a standard of its own.
    func testPlainSMPTEIsLabelledByItsActualStandard() {
        XCTAssertEqual(DCPProfile.smpte422.displayName, "SMPTE ST 429-2")
    }

    func testTheOtherTwoAreUnchanged() {
        XCTAssertEqual(DCPProfile.interop.displayName, "InterOp")
        XCTAssertEqual(DCPProfile.smpteBv21.displayName, "SMPTE RDD 52 (Bv2.1)")
    }

    /// The stored value must NOT change with the label — a saved project that
    /// says `smpte422` has to keep opening.
    func testTheStoredValueIsUnchanged() throws {
        XCTAssertEqual(DCPProfile.smpte422.rawValue, "smpte422")
        let decoded = try JSONDecoder().decode(DCPProfile.self,
                                               from: Data("\"smpte422\"".utf8))
        XCTAssertEqual(decoded, .smpte422)
    }

    /// Both SMPTE profiles still resolve to the SMPTE schema — the thing ~180
    /// branches in this codebase actually test.
    func testBothSMPTEProfilesUseTheSMPTESchema() {
        XCTAssertEqual(DCPProfile.smpte422.standard, .smpte)
        XCTAssertEqual(DCPProfile.smpteBv21.standard, .smpte)
        XCTAssertEqual(DCPProfile.interop.standard, .interop)
    }

    /// No label may claim a standard number that does not exist.
    func testNoProfileMentionsSMPTE422() {
        for profile in DCPProfile.allCases {
            XCTAssertFalse(profile.displayName.contains("422"), profile.displayName)
            XCTAssertFalse(profile.summary.contains("422"), profile.summary)
        }
    }
}
