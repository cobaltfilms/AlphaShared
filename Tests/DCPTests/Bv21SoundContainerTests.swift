import XCTest
import AlphaSubCore
@testable import AlphaSubDCPWrite

// MARK: - RDD 52 §10.3.1 Table 3: the 16-slot sound container
//
// Table 3 is a fixed slot map, not a free pool. A conformant Bv2.1 sound
// track file has 16 channels whatever the mix uses, with the unused slots
// silent — easyDCP's own passing package is 16 channels carrying a 5.1 mix
// and seven labels.
//
// That is why relabelling a 6-channel file could never work: the CONTAINER
// was the wrong width, and easyDCP said so as "Multi Channel Audio
// Labeling/Layout not conform to RDD-52" however the labels were written.

final class Bv21SoundContainerTests: XCTestCase {

    /// The exact string a validated easyDCP Bv2.1 package carries.
    func testAFiveOneMixInTheTableThreeContainer() {
        XCTAssertEqual(
            DCPPackageWriter.padSoundConfiguration("51/L,R,C,LFE,Ls,Rs", toChannels: 16),
            "51/L,R,C,LFE,Ls,Rs,-,-,-,-,-,-,-,-,-,-")
    }

    func testSevenOneKeepsItsEightSlots() {
        XCTAssertEqual(
            DCPPackageWriter.padSoundConfiguration("71/L,R,C,LFE,Lss,Rss,Lrs,Rrs", toChannels: 16),
            "71/L,R,C,LFE,Lss,Rss,Lrs,Rrs,-,-,-,-,-,-,-,-")
    }

    /// A configuration already as wide as the container is left alone rather
    /// than padded to something longer than the file.
    func testAFullConfigurationIsUntouched() {
        let full = "51/L,R,C,LFE,Ls,Rs,-,-,-,-,-,-,-,-,-,-"
        XCTAssertEqual(DCPPackageWriter.padSoundConfiguration(full, toChannels: 16), full)
    }

    /// Padding only applies to Bv2.1. A plain SMPTE 422 package keeps the
    /// six-slot form it has always written, so nothing already shipped changes.
    func testNarrowerContainersAreNotPadded() {
        XCTAssertEqual(
            DCPPackageWriter.padSoundConfiguration("51/L,R,C,LFE,Ls,Rs", toChannels: 6),
            "51/L,R,C,LFE,Ls,Rs")
    }

    /// Malformed input is returned unchanged: emitting a half-parsed
    /// configuration would be worse than emitting the original.
    func testSomethingUnparseableIsLeftAlone() {
        XCTAssertEqual(DCPPackageWriter.padSoundConfiguration("nonsense", toChannels: 16),
                       "nonsense")
    }

    func testMonoPadsFromOneSlot() {
        XCTAssertEqual(DCPPackageWriter.padSoundConfiguration("10/C", toChannels: 16),
                       "10/C," + Array(repeating: "-", count: 15).joined(separator: ","))
    }
}
