import XCTest
import AlphaSubCore
import AlphaSubDCPRead

/// "This composition has no sound of its own" is an outcome a host acts on
/// (it plays the picture in silence), not a failure: it is told by type, and
/// worded as before.
final class NoSoundOutcomeTests: XCTestCase {

    override func setUpWithError() throws {
        try XCTSkipIf(FFTool.ffmpeg == nil, "ffmpeg not installed: the extractor stops before looking")
    }

    private func picture() -> DCPAssetRef {
        DCPAssetRef(kind: .picture, editRateNum: 24, intrinsicDuration: 48, duration: 48)
    }

    private func outcome(_ composition: DCPComposition) -> DCPMediaExtractor.ExtractError? {
        do {
            _ = try DCPMediaExtractor().extractDiscreteAudio(composition: composition, channelLimit: 6)
            XCTFail("nothing to extract"); return nil
        } catch let e as DCPMediaExtractor.ExtractError { return e } catch {
            XCTFail("\(error)"); return nil
        }
    }

    func testNoSoundSlotIsNoSoundTrack() throws {
        let e = try XCTUnwrap(outcome(DCPComposition(standard: .smpte, title: "picture only",
                                                    reels: [DCPReel(picture: picture())])))
        guard case .noSoundTrack = e else { return XCTFail("\(e)") }
        XCTAssertTrue(e.isNoSoundOfItsOwn)
        XCTAssertEqual(e.localizedDescription, "DCP media extraction failed. This composition has no sound track.")
    }

    func testASoundReferencedButNotInThePackageIsNotInThisPackage() throws {
        let sound = DCPAssetRef(kind: .sound, editRateNum: 24, intrinsicDuration: 48, duration: 48)
        let e = try XCTUnwrap(outcome(DCPComposition(standard: .smpte, title: "vf",
                                                    reels: [DCPReel(picture: picture(), sound: sound)])))
        guard case .soundNotInThisPackage = e else { return XCTFail("\(e)") }
        XCTAssertTrue(e.isNoSoundOfItsOwn)
        XCTAssertTrue(e.localizedDescription.hasPrefix("DCP media extraction failed. The sound track is not in this package"))
    }

    /// A sound file that is there but unreadable is a failure, not "no sound".
    func testAnUnreadableSoundIsAFailure() throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("no-such-sound-\(UUID().uuidString).mxf")
        let sound = DCPAssetRef(kind: .sound, editRateNum: 24, intrinsicDuration: 48, duration: 48,
                                filePath: missing.path)
        let composition = DCPComposition(standard: .smpte, title: "broken",
                                         reels: [DCPReel(picture: picture(), sound: sound)])
        do {
            _ = try DCPMediaExtractor().extractDiscreteAudio(composition: composition, channelLimit: 6)
            XCTFail("an unreadable file is not silence")
        } catch let e as DCPMediaExtractor.ExtractError {
            XCTAssertFalse(e.isNoSoundOfItsOwn, "\(e)")
        } catch {
            // Any other error is a failure too.
        }
    }

    func testOnlyTheTwoAreNoSound() {
        XCTAssertFalse(DCPMediaExtractor.ExtractError.failed("x").isNoSoundOfItsOwn)
        XCTAssertFalse(DCPMediaExtractor.ExtractError.cancelled.isNoSoundOfItsOwn)
        XCTAssertFalse(DCPMediaExtractor.ExtractError.ffmpegMissing.isNoSoundOfItsOwn)
        XCTAssertFalse(DCPMediaExtractor.ExtractError.noAsset("sound").isNoSoundOfItsOwn)
    }
}
