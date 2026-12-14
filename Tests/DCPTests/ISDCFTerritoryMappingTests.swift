import XCTest
@testable import AlphaSubDCPNaming
@testable import AlphaSubDCPWrite

// MARK: - A territory has two spellings
//
// The ISDCF territory registry gives each territory a code for the DCNC name
// and a tag for the CPL's ReleaseTerritory, and they are not always the same:
// the United Kingdom is `UK` in the name and `GB` in the CPL, International is
// `INT` and `001`. The naming list offered `GB`, which is the CPL's spelling.

final class ISDCFTerritoryMappingTests: XCTestCase {

    private typealias Meta = DCPPackageWriter.CompositionMetadata

    func testTheNamingListOffersUKNotGB() {
        let codes = ISDCFNameBuilder.commonTerritories.map(\.code)
        XCTAssertTrue(codes.contains("UK"))
        XCTAssertFalse(codes.contains("GB"), "GB is the CPL's spelling, not the name's")
        XCTAssertEqual(ISDCFNameBuilder.commonTerritories.first { $0.code == "UK" }?.name,
                       "United Kingdom")
    }

    func testNameCodeToCPLTag() {
        let cases: [(String?, String?)] = [
            ("INT", "001"), ("int", "001"), (" Int ", "001"),
            ("UK", "GB"), ("uk", "GB"),
            ("NAM", "003"), ("LAS", "419"), ("ANT", "AN"), ("CS", "RS"), ("CUW", "CW"),
            // Everything else as written.
            ("BE", "BE"), ("be", "be"), ("GB", "GB"), ("001", "001"),
            ("Somewhere", "Somewhere"),
            // Scoped registry pairs are not mapped (the writer emits no scope).
            ("DU", "DU"), ("UKI", "UKI"),
            (nil, nil), ("", nil), ("   ", nil),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(Meta.cplReleaseTerritory(isdcfName: input), expected,
                           "\(input ?? "nil")")
        }
    }

    func testCPLTagToNameCode() {
        let cases: [(String?, String?)] = [
            ("001", "INT"), ("GB", "UK"), ("gb", "UK"),
            ("003", "NAM"), ("419", "LAS"), ("AN", "ANT"), ("RS", "CS"), ("CW", "CUW"),
            ("BE", "BE"), ("be", "be"), ("UK", "UK"), ("INT", "INT"),
            ("Somewhere", "Somewhere"),
            (nil, nil), ("", nil), ("  ", nil),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(Meta.isdcfNameTerritory(cplReleaseTerritory: input), expected,
                           "\(input ?? "nil")")
        }
    }

    func testTheTwoDirectionsAreInverse() {
        for pair in Meta.isdcfTerritoryPairs {
            XCTAssertEqual(Meta.cplReleaseTerritory(isdcfName: pair.name), pair.cpl)
            XCTAssertEqual(Meta.isdcfNameTerritory(cplReleaseTerritory: pair.cpl), pair.name)
        }
        XCTAssertEqual(Set(Meta.isdcfTerritoryPairs.map(\.name)).count,
                       Meta.isdcfTerritoryPairs.count)
        XCTAssertEqual(Set(Meta.isdcfTerritoryPairs.map(\.cpl)).count,
                       Meta.isdcfTerritoryPairs.count)
    }

    /// `releaseTerritory(isdcf:)` is what writers call today. It must keep
    /// writing what it wrote — `UK` stays `UK` — so a re-export of a package
    /// that was accepted does not change; moving to the registry mapping is
    /// a caller's decision.
    func testTheWritersMappingIsUnchanged() {
        let cases: [(String?, String?)] = [
            ("INT", "001"), ("int", "001"),
            ("UK", "UK"), ("GB", "GB"),
            ("BE", "BE"), ("be", "be"),
            ("Somewhere free", "Somewhere free"),
            ("", nil), ("   ", nil), (nil, nil),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(Meta.releaseTerritory(isdcf: input), expected, "\(input ?? "nil")")
        }
    }
}
