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

    func testTheNamingListOffersUKAndAStoredGBFindsIt() {
        let codes = ISDCFNameBuilder.commonTerritories.map(\.code)
        XCTAssertTrue(codes.contains("UK"))
        XCTAssertFalse(codes.contains("GB"), "GB is the CPL's spelling, not the name's")
        XCTAssertEqual(ISDCFNameBuilder.commonTerritories.first { $0.code == "UK" }?.name,
                       "United Kingdom")
        // Projects saved before the change store GB: it finds the UK row.
        XCTAssertEqual(ISDCFNameBuilder.territoryRow(matching: "GB")?.code, "UK")
        XCTAssertEqual(ISDCFNameBuilder.territoryRow(matching: "gb")?.code, "UK")
        XCTAssertEqual(ISDCFNameBuilder.territoryRow(matching: "001")?.code, "INT")
        XCTAssertEqual(ISDCFNameBuilder.territoryRow(matching: "BE")?.code, "BE")
        XCTAssertNil(ISDCFNameBuilder.territoryRow(matching: "Somewhere"))
    }

    /// No stored value builds a name with the CPL spelling: GB is written UK
    /// in the name and reaches the CPL as GB, the registry's rule.
    func testAStoredGBBuildsAUKName() {
        var b = ISDCFNameBuilder(title: "AQuietSea")
        for stored in ["GB", "gb", "UK"] {
            b.territory = stored
            XCTAssertEqual(b.segments().first { $0.field == .territoryRating }?.value, "UK", stored)
        }
        for stored in ["GB", "UK", "uk"] {
            XCTAssertEqual(Meta.releaseTerritory(isdcf: stored), "GB", stored)
        }
        b.territory = "001"
        XCTAssertEqual(b.segments().first { $0.field == .territoryRating }?.value, "INT")
        b.territory = "BE"; b.rating = "AL"
        XCTAssertEqual(b.segments().first { $0.field == .territoryRating }?.value, "BE-AL")
    }

    func testThePairsHaveOneHome() {
        XCTAssertEqual(Meta.isdcfTerritoryPairs.map(\.name), ISDCFNameBuilder.territoryPairs.map(\.name))
        XCTAssertEqual(Meta.isdcfTerritoryPairs.map(\.cpl), ISDCFNameBuilder.territoryPairs.map(\.cpl))
    }

    /// Whichever row is picked, the CPL gets a valid tag.
    func testEveryRowReachesTheCPLInItsCPLSpelling() {
        for row in ISDCFNameBuilder.commonTerritories {
            let tag = Meta.releaseTerritory(isdcf: row.code)
            XCTAssertNotEqual(tag, "UK", row.code)
            XCTAssertNotEqual(tag, "INT", row.code)
        }
        XCTAssertEqual(Meta.releaseTerritory(isdcf: "UK"), "GB")
        XCTAssertEqual(Meta.releaseTerritory(isdcf: "GB"), "GB")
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
            ("DU", "DU"), ("UKI", "UKI"), ("CIS", "CIS"), ("ZK", "ZK"), ("XC", "XC"),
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

    /// `releaseTerritory(isdcf:)` is what writers call. It now applies the
    /// registry table, so every input that used to reach the CPL as written
    /// still does, except the name-only codes no validator accepted.
    func testTheWritersMappingForEveryPreviousInput() {
        let cases: [(String?, String?, changed: Bool)] = [
            ("INT", "001", false), ("int", "001", false),
            ("UK", "GB", true), ("uk", "GB", true),
            ("NAM", "003", true), ("LAS", "419", true), ("ANT", "AN", true),
            ("CS", "RS", true), ("CUW", "CW", true),
            ("GB", "GB", false), ("001", "001", false),
            ("BE", "BE", false), ("be", "be", false),
            ("DU", "DU", false), ("XC", "XC", false),
            ("Somewhere free", "Somewhere free", false),
            ("", nil, false), ("   ", nil, false), (nil, nil, false),
        ]
        for (input, expected, _) in cases {
            XCTAssertEqual(Meta.releaseTerritory(isdcf: input), expected, "\(input ?? "nil")")
            XCTAssertEqual(Meta.releaseTerritory(isdcf: input),
                           Meta.cplReleaseTerritory(isdcfName: input))
        }
    }
}
