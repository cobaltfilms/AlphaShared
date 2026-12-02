import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead

/// The numbers a CPL states are range-checked before arithmetic uses them
/// (security review 2026-12-02, L-1). `<EditRate>0 1</EditRate>` divided a
/// reel offset by zero and the infinite result trapped `Int64(_:)`; an
/// IntrinsicDuration of Int.min overflowed `intrinsic - entry`; two reels of
/// Int.max overflowed the reel offsets.
final class CraftedCPLNumbersTests: XCTestCase {

    private func cpl(rate: String = "24 1", intrinsic: String = "240", entry: String = "0",
                     duration: String? = "240", reels: Int = 1) throws -> XMLDocument {
        let durationElement = duration.map { "<Duration>\($0)</Duration>" } ?? ""
        let reel = """
            <Reel><Id>urn:uuid:\(UUID().uuidString.lowercased())</Id><AssetList>
            <MainPicture><Id>urn:uuid:\(UUID().uuidString.lowercased())</Id><EditRate>\(rate)</EditRate>
            <IntrinsicDuration>\(intrinsic)</IntrinsicDuration><EntryPoint>\(entry)</EntryPoint>\(durationElement)
            <FrameRate>24 1</FrameRate><ScreenAspectRatio>1998 1080</ScreenAspectRatio></MainPicture>
            </AssetList></Reel>
            """
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <CompositionPlaylist xmlns="http://www.smpte-ra.org/schemas/429-7/2006/CPL">
            <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id><ContentTitleText>ExampleFilm</ContentTitleText>
            <ContentKind>feature</ContentKind><Issuer>DEMO</Issuer>
            <ReelList>\(String(repeating: reel, count: reels))</ReelList></CompositionPlaylist>
            """
        return try XMLDocument(xmlString: xml)
    }

    func testAValidCPLStillParses() throws {
        let composition = try DCPPackageReader.parseCPL(cpl(rate: "25 1", intrinsic: "500", entry: "10", duration: nil, reels: 2))
        XCTAssertEqual(composition.editRateNum, 25)
        XCTAssertEqual(composition.reels.first?.picture?.duration, 490)
        XCTAssertEqual(composition.reelOffsets, [0, 490])
    }

    func testAnEditRateOfZeroOrNonsenseIsRefused() {
        for rate in ["0 1", "-24 1", "0", "24 0", "2000000 1", "24 2000000"] {
            // "24 0" was already read as 24/1 (an unusable denominator is ignored).
            if rate == "24 0" { continue }
            XCTAssertThrowsError(try DCPPackageReader.parseCPL(cpl(rate: rate)), rate)
        }
    }

    func testDurationsOutOfRangeAreRefused() {
        let tooBig = String(Int(Int32.max) + 1)
        for (intrinsic, entry, duration) in [("-9223372036854775808", "1", nil as String?),
                                             ("240", "-1", "240"),
                                             ("9223372036854775807", "0", "9223372036854775807"),
                                             (tooBig, "0", "240")] {
            XCTAssertThrowsError(try DCPPackageReader.parseCPL(cpl(intrinsic: intrinsic, entry: entry, duration: duration)),
                                 "\(intrinsic) \(entry) \(duration ?? "-")")
        }
    }

    /// A composition can also come from a saved project, which the parser
    /// never saw: its reel offsets saturate rather than trap.
    func testReelOffsetsSaturate() {
        var composition = DCPComposition(uuid: UUID(), standard: .smpte, title: "ExampleFilm",
                                         contentKind: "feature", issuer: "DEMO")
        for _ in 0..<3 {
            var reel = DCPReel(uuid: UUID())
            reel.picture = DCPAssetRef(kind: .picture, editRateNum: 24, intrinsicDuration: .max, duration: .max)
            composition.reels.append(reel)
        }
        XCTAssertEqual(composition.reelOffsets, [0, .max, .max])
    }
}
