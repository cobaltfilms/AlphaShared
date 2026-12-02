import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead

/// Identifying immersive audio, and being honest about what that does and does
/// not mean. There is no Atmos or IAB package on this machine, so the probes
/// themselves skip — but the CLASSIFIER runs against real MXFs, which is the
/// half that used to be a string sniff.
final class DCPImmersiveAudioTests: XCTestCase {

    private let dcpURL = PrivateFixtures.fixture("reels-smpte-ov")

    private func realComposition() throws -> DCPComposition {
        registerAllFormats()
        try XCTSkipIf(!FileManager.default.fileExists(atPath: dcpURL.path),
                      "real DCP not present on this machine")
        return try DCPPackageReader.read(packageURL: dcpURL).composition
    }

    // MARK: Classifying real essence

    /// The classifier reads the CONTAINER. The sentence asdcp-info prints is
    /// human-readable text no standard fixes, and it says nothing at all about
    /// an IAB track — which is why sniffing it for "atmos" was working by
    /// accident.
    func testItNamesTheEssenceOfRealTrackFiles() throws {
        let composition = try realComposition()
        var checkedPicture = false
        var checkedSound = false

        for reel in composition.reels {
            if let path = reel.picture?.filePath {
                XCTAssertEqual(DCPImmersiveAudio.essenceKind(of: URL(fileURLWithPath: path)),
                               .picture, "picture MXF")
                XCTAssertNil(DCPImmersiveAudio.kind(of: URL(fileURLWithPath: path)))
                checkedPicture = true
            }
            if let path = reel.sound?.filePath {
                XCTAssertEqual(DCPImmersiveAudio.essenceKind(of: URL(fileURLWithPath: path)),
                               .sound, "sound MXF")
                XCTAssertNil(DCPImmersiveAudio.kind(of: URL(fileURLWithPath: path)),
                             "a PCM bed is not immersive audio, however many channels it has")
                checkedSound = true
            }
        }
        XCTAssertTrue(checkedPicture && checkedSound, "expected both essence types in the sample")
    }

    func testAFileThatIsNotAnMXFIsUnknownRatherThanAGuess() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("not-an-mxf-\(UUID().uuidString).mxf")
        try Data("this is not essence".utf8).write(to: scratch)
        defer { try? FileManager.default.removeItem(at: scratch) }
        XCTAssertEqual(DCPImmersiveAudio.essenceKind(of: scratch), .unknown)
        XCTAssertNil(DCPImmersiveAudio.kind(of: scratch))
    }

    /// Asking a PCM track file for its Atmos metadata has to FAIL, with a
    /// sentence — not return zeroes that read like a valid empty track.
    func testProbingTheWrongEssenceFailsLoudly() throws {
        let composition = try realComposition()
        guard let path = composition.reels.compactMap({ $0.sound?.filePath }).first else {
            throw XCTSkip("no sound track in the sample")
        }
        XCTAssertThrowsError(try DCPImmersiveAudio.probeAtmos(at: URL(fileURLWithPath: path))) { error in
            guard case DCPImmersiveAudio.ProbeError.failed(let message) = error else {
                return XCTFail("expected a probe failure, got \(error)")
            }
            XCTAssertFalse(message.isEmpty, "the failure has to say something")
        }
    }

    /// A REAL ST 2067-201 IAB track file, out of the ASC StEM2 IMF package.
    ///
    /// This is what was missing for the whole of 1.1.0's development: the
    /// reader was built, linked and proved to exist by failing cleanly on a
    /// PCM file, and nothing had ever read actual IAB essence with it. Values
    /// asserted here were read off the file first.
    func testItReadsARealIABTrackFile() throws {
        let url = PrivateFixtures.fixture("StEM2_IMF_24_ENG-IAB.mxf")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: url.path),
                      "StEM2 IMF IAB track not present on this machine")

        XCTAssertEqual(DCPImmersiveAudio.essenceKind(of: url), .iab)
        XCTAssertEqual(DCPImmersiveAudio.kind(of: url), .iab)

        let info = try DCPImmersiveAudio.probeIAB(at: url)
        XCTAssertEqual(info.editRateNum, 24)
        XCTAssertEqual(info.editRateDen, 1)
        XCTAssertFalse(info.isEncrypted)
        // 25115 frames — the same length as the Dolby Atmos track in the DCP
        // deliverable of the same programme, which is the cross-check worth
        // having: one piece of content, three essence types, one duration.
        XCTAssertEqual(info.frameCount, 25115)
        XCTAssertEqual(info.durationSeconds, 25115.0 / 24.0, accuracy: 0.001)
    }

    /// The IAB reader lives in asdcplib's AS-02 archive, which the vendored
    /// library did not carry for a while: the header resolved, the call
    /// compiled, and the LINK failed with undefined symbols and nothing to say
    /// that a whole archive was missing. Calling it at all is the test —
    /// a build with libas02 left out does not fail here, it fails to link.
    func testTheIABReaderIsActuallyLinked() throws {
        let composition = try realComposition()
        guard let path = composition.reels.compactMap({ $0.sound?.filePath }).first else {
            throw XCTSkip("no sound track in the sample")
        }
        // A PCM file is not an IAB track, so this must FAIL — cleanly, with a
        // sentence, rather than not existing.
        XCTAssertThrowsError(try DCPImmersiveAudio.probeIAB(at: URL(fileURLWithPath: path))) { error in
            guard case DCPImmersiveAudio.ProbeError.failed(let message) = error else {
                return XCTFail("expected a probe failure, got \(error)")
            }
            XCTAssertFalse(message.isEmpty)
        }
    }

    func testIABDurationIsDerivedFromTheDeclaredRate() {
        let info = DCPImmersiveAudio.IABInfo(editRateNum: 24, editRateDen: 1,
                                             frameCount: 2400, isEncrypted: false)
        XCTAssertEqual(info.durationSeconds, 100, accuracy: 0.001)
        let rateless = DCPImmersiveAudio.IABInfo(editRateNum: 0, editRateDen: 0,
                                                 frameCount: 100, isEncrypted: false)
        XCTAssertEqual(rateless.durationSeconds, 0)
    }

    // MARK: What a composition is checked against

    private func atmos(editRateNum: Int = 24, duration: Int) -> DCPImmersiveAudio.AtmosInfo {
        DCPImmersiveAudio.AtmosInfo(editRateNum: editRateNum, editRateDen: 1,
                                    durationFrames: duration,
                                    maximumChannelCount: 10, maximumObjectCount: 118,
                                    firstFrame: 0, coderVersion: 1,
                                    projectID: nil, isEncrypted: false)
    }

    /// The two faults a projector finds: a rate that disagrees with the
    /// picture, and a track that runs out before the reel does. Both make a
    /// package that validates structurally and plays wrong.
    func testItCatchesARateOrDurationThatDoesNotFitTheReel() {
        XCTAssertTrue(DCPImmersiveAudio.mismatches(atmos: atmos(duration: 1000),
                                                   reelDurationFrames: 1000,
                                                   compositionEditRate: 24).isEmpty)

        let wrongRate = DCPImmersiveAudio.mismatches(atmos: atmos(editRateNum: 25, duration: 1000),
                                                     reelDurationFrames: 1000,
                                                     compositionEditRate: 24)
        XCTAssertEqual(wrongRate.count, 1)

        let short = DCPImmersiveAudio.mismatches(atmos: atmos(duration: 900),
                                                 reelDurationFrames: 1000,
                                                 compositionEditRate: 24)
        XCTAssertEqual(short.count, 1)

        // A track LONGER than the reel is not a fault: the reel window decides
        // what plays, exactly as it does for the PCM bed.
        XCTAssertTrue(DCPImmersiveAudio.mismatches(atmos: atmos(duration: 1200),
                                                   reelDurationFrames: 1000,
                                                   compositionEditRate: 24).isEmpty)
    }

    /// Nothing is claimed when there is nothing to compare against, rather
    /// than a warning fired at every composition that has not been measured.
    func testItStaysQuietWithoutSomethingToCompare() {
        XCTAssertTrue(DCPImmersiveAudio.mismatches(atmos: atmos(duration: 0),
                                                   reelDurationFrames: 0,
                                                   compositionEditRate: 0).isEmpty)
    }

    func testDurationIsDerivedFromTheDeclaredRate() {
        XCTAssertEqual(atmos(duration: 2400).durationSeconds, 100, accuracy: 0.001)
        XCTAssertEqual(atmos(editRateNum: 25, duration: 2500).durationSeconds, 100, accuracy: 0.001)
        // A container declaring no rate must not divide by zero and claim an
        // infinite film.
        let rateless = DCPImmersiveAudio.AtmosInfo(editRateNum: 0, editRateDen: 0,
                                                   durationFrames: 100,
                                                   maximumChannelCount: nil, maximumObjectCount: nil,
                                                   firstFrame: 0, coderVersion: nil,
                                                   projectID: nil, isEncrypted: false)
        XCTAssertEqual(rateless.durationSeconds, 0)
    }
}
