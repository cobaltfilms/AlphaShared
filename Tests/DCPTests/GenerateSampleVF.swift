import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite
import AlphaSubDCPNaming

/// One-off generator (dev machine only): writes a sample French VF into
/// ALPHASHARED_FIXTURES, next to the real OV, for manual verification in DCP
/// player software. Runs only with REGEN_DCP=1, since it writes outside a
/// temporary folder; skips when the OV is absent or the VF already exists.
final class GenerateSampleVF: XCTestCase {
    func testWriteSampleVF() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["REGEN_DCP"] != "1",
                      "set REGEN_DCP=1 to write the sample VF into ALPHASHARED_FIXTURES")
        let ovURL = PrivateFixtures.fixture("short-iop-ov")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: ovURL.path), "OV absent")
        registerAllFormats()
        let ov = try DCPPackageReader.read(packageURL: ovURL)

        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            Subtitle(startTime: Timecode.fromSeconds(5, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(9, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Une mer tranquille")]),
            Subtitle(startTime: Timecode.fromSeconds(15, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(19, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Sous-titre d'essai AlphaSub")]),
            Subtitle(startTime: Timecode.fromSeconds(60, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(64, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Fin du test — bonne projection !")]),
        ]

        let reels = ReelMapper.splitIntoReels(track: track,
            reelDurations: ov.composition.reels.map(\.durationEditUnits),
            editRate: ov.composition.editRate)
        var name = ISDCFNameBuilder(title: "AQuietSea")
        name.contentType = "SHR"; name.aspect = "S"
        name.audioLanguage = "EN"; name.subtitleLanguage = "FR"
        name.territory = "BE"; name.standard = .interop; name.packageType = "VF"
        let destination = PrivateFixtures.fixturesRoot
        try XCTSkipIf(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent(name.build()).path),
            "sample VF already generated")
        let request = DCPPackageWriter.Request(
            packageName: name.build(), contentKind: "short",
            sourceComposition: ov.composition, reels: reels, frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: destination)
        print("SAMPLE-VF: \(result.packageURL.path)")
        for w in result.warnings { print("SAMPLE-VF-WARN: \(w)") }
    }
}
