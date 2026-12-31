import XCTest
import AlphaSubCore
import AlphaSubDCPRead
@testable import AlphaSubVideoExport

/// Export Video decodes a DCP's picture directly, at its own size, and takes
/// the sound from the extracted WAV. A composition that declares no sound
/// track has no WAV to extract — and that used to count as a failure of the
/// direct decode: the job fell back to the 720p viewing proxy without a
/// word, and a ProRes master of a 2K picture came out 1365×720 under a panel
/// that said "No proxy".
///
/// Only that case goes through. A sound that is declared and missing, or a
/// reel whose picture is missing, is refused as before — the decode strings
/// together the pictures it finds and would write a shorter film.
final class DirectDecodeSilentCompositionTests: XCTestCase {

    override func setUpWithError() throws {
        try XCTSkipIf(FFTool.ffmpeg == nil, "ffmpeg not installed: the extractor stops before looking")
    }

    /// A picture on disk as far as the composition says: nothing here opens it.
    private func picture(onDisk: Bool = true) -> DCPAssetRef {
        DCPAssetRef(kind: .picture, editRateNum: 24, intrinsicDuration: 48, duration: 48,
                    filePath: onDisk ? "/nonexistent/picture-\(UUID().uuidString).mxf" : nil)
    }

    private func refusal(_ composition: DCPComposition) async -> DCPMediaExtractor.ExtractError? {
        do {
            let sound = try await VideoExportModel.ensureStereoMixAudio(for: composition, contentKeys: [:])
            XCTAssertNil(sound, "none of these compositions has a sound to hand over")
            return nil
        } catch let e as DCPMediaExtractor.ExtractError {
            return e
        } catch {
            XCTFail("\(error)"); return nil
        }
    }

    func testAPictureOnlyCompositionIsNoFailureOfTheDirectDecode() async throws {
        let composition = DCPComposition(standard: .smpte, title: "picture only",
                                         reels: [DCPReel(picture: picture()), DCPReel(picture: picture())])

        let refused = await refusal(composition)

        XCTAssertNil(refused, "nothing to extract is not a refusal")
        XCTAssertNil(DCPMediaExtractor.cachedAudioURL(for: composition),
                     "nothing to extract, so nothing extracted")
        XCTAssertNil(DCPMediaExtractor.cachedAudioURL(for: composition, bitsPerSample: 24),
                     "nor at the export's own sample size")
    }

    /// A Version File whose sound stays with its Original Version: the sound
    /// exists and is not here, so the direct decode is still refused.
    func testASoundThatIsDeclaredAndNotInThePackageIsStillRefused() async throws {
        let sound = DCPAssetRef(kind: .sound, editRateNum: 24, intrinsicDuration: 48, duration: 48)
        let composition = DCPComposition(standard: .smpte, title: "vf",
                                         reels: [DCPReel(picture: picture(), sound: sound)])

        let refused = await refusal(composition)

        guard case .soundNotInThisPackage = refused else { return XCTFail("\(String(describing: refused))") }
    }

    /// With a reel's picture missing the decode would join the others into a
    /// shorter film: no silent export then.
    func testAPictureOnlyCompositionWithAReelMissingIsStillRefused() async throws {
        let composition = DCPComposition(standard: .smpte, title: "a reel short",
                                         reels: [DCPReel(picture: picture()),
                                                 DCPReel(picture: picture(onDisk: false))])

        let refused = await refusal(composition)

        guard case .noSoundTrack = refused else { return XCTFail("\(String(describing: refused))") }
    }
}
