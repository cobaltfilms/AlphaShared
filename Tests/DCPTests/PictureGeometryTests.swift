import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite
import AlphaSubDCPNaming

// MARK: - MainPicture must state FrameRate and ScreenAspectRatio
//
// Both are REQUIRED children of `PictureTrackFileAssetType` in ST 429-7, and
// both used to be written only when the ref happened to carry them. A ref
// built from a loose MXF carried neither — nothing on that path ever read the
// picture descriptor — so replacing reel 2's picture with a Resolve export
// produced a CPL that failed everything at once:
//
//   easyDCP   "Element MainPicture: Missing child element(s). Expected is
//             (FrameRate)", then "Composition picture track frame rates
//             '24 1, ' not equal", "screen aspect ratios '2048 858, ' not
//             equal", and "Frame rate (0/0) must match edit rate (24/1)".
//   ClairMeta the same schema error, plus "FrameRate metadata mismatch, CPL
//             claims None but MXF 24" — and a Python TypeError inside its own
//             coherence check, which is what None does to a float comparison.
//
// Reel 1, copied from the source package, kept both: the fields came from the
// source CPL. So a single replaced reel was enough to break the package, and
// only that reel looked wrong.
//
// The probe now reads both from the descriptor (`MXFProbeTests`), the pool
// carries them, and the writer below refuses to emit a MainPicture without
// them whatever the ref says.

final class PictureGeometryTests: XCTestCase {

    override func setUp() {
        super.setUp()
        registerAllFormats()
    }

    private func track() -> Track {
        var t = Track(name: "EN", language: LanguageCode("en"))
        t.frameRate = .fps24
        t.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                                endTime: Timecode.fromSeconds(2, frameRate: .fps24),
                                textBlocks: [TextBlock(plainText: "Hello")])]
        return t
    }

    /// A source composition whose picture ref is missing its geometry — which
    /// is exactly what a reel assembled from a loose MXF used to look like.
    private func sourceOV(frameRate: String?, aspect: String?,
                          editRateNum: Int = 24) -> DCPComposition {
        var picture = DCPAssetRef(kind: .picture, editRateNum: editRateNum,
                                  intrinsicDuration: 48, duration: 48)
        picture.frameRateRaw = frameRate
        picture.aspectRaw = aspect
        picture.hashB64 = "Houan/+cVAEaIgSUTv1qWl6jLxo="
        var sound = DCPAssetRef(kind: .sound, editRateNum: editRateNum,
                                intrinsicDuration: 48, duration: 48)
        sound.hashB64 = "Houan/+cVAEaIgSUTv1qWl6jLxo="

        var ov = DCPComposition(standard: .smpte, title: "OV",
                                editRateNum: editRateNum, editRateDen: 1)
        ov.reels = [DCPReel(picture: picture, sound: sound)]
        return ov
    }

    private func cpl(ov: DCPComposition) -> String {
        var r = DCPPackageWriter.Request(
            packageName: "P", standard: .smpte,
            sourceComposition: ov,
            mediaMode: .reference,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "C",
                reels: [DCPPackageWriter.ReelSubtitles(track: track())])],
            frameRate: .fps24,
            metadata: DCPPackageWriter.CompositionMetadata(
                fullContentTitle: "T", pictureWidth: 2048, pictureHeight: 858))
        r.profile = .smpte422
        var subtitle = DCPAssetRef(kind: .subtitle, editRateNum: 24,
                                   intrinsicDuration: 48, duration: 48, language: "en")
        subtitle.hashB64 = "Houan/+cVAEaIgSUTv1qWl6jLxo="
        return DCPPackageWriter.buildCPL(request: r, cplName: "C", cplUUID: UUID(),
                                         subtitleRefs: [subtitle])
    }

    private func mainPicture(_ xml: String) throws -> String {
        let open = try XCTUnwrap(xml.range(of: "<MainPicture>"))
        let close = try XCTUnwrap(xml.range(of: "</MainPicture>"))
        return String(xml[open.lowerBound..<close.upperBound])
    }

    // MARK: The regression

    /// A ref that states both is written verbatim — the ordinary case, and the
    /// one reel 1 of the failed package was in.
    func testAStatedGeometryIsWritten() throws {
        let picture = try mainPicture(cpl(ov: sourceOV(frameRate: "24 1", aspect: "2048 858")))
        XCTAssertTrue(picture.contains("<FrameRate>24 1</FrameRate>"), picture)
        XCTAssertTrue(picture.contains("<ScreenAspectRatio>2048 858</ScreenAspectRatio>"), picture)
    }

    /// The failure itself: a ref with no frame rate must NOT produce a
    /// MainPicture without one. There is nothing to guess — a picture track
    /// file that does not state its own rate runs at its edit rate.
    func testAMissingFrameRateFallsBackToTheEditRate() throws {
        let picture = try mainPicture(cpl(ov: sourceOV(frameRate: nil, aspect: "2048 858")))
        XCTAssertTrue(picture.contains("<FrameRate>24 1</FrameRate>"),
                      "ST 429-7 requires FrameRate; the CPL shipped without it\n\(picture)")
    }

    func testTheFallbackFollowsTheEditRate() throws {
        let picture = try mainPicture(cpl(ov: sourceOV(frameRate: nil, aspect: "2048 858",
                                                       editRateNum: 25)))
        XCTAssertTrue(picture.contains("<FrameRate>25 1</FrameRate>"), picture)
    }

    /// Nothing stated at all, and no file to read: FrameRate is still emitted,
    /// because a CPL without it does not validate at all. The aspect has no
    /// honest fallback, so it is the one field that may be absent — and the
    /// QC report says so rather than the package failing silently.
    func testFrameRateIsEmittedEvenWithNothingToGoOn() throws {
        let picture = try mainPicture(cpl(ov: sourceOV(frameRate: nil, aspect: nil)))
        XCTAssertTrue(picture.contains("<FrameRate>24 1</FrameRate>"), picture)
    }

    /// Element order is normative: 429-7 sequences Hash, FrameRate,
    /// ScreenAspectRatio. Emitting the fallback in the wrong place would swap
    /// one schema error for another.
    func testTheOrderIsHashThenFrameRateThenAspect() throws {
        let picture = try mainPicture(cpl(ov: sourceOV(frameRate: nil, aspect: "2048 858")))
        let hash = try XCTUnwrap(picture.range(of: "<Hash>"))
        let rate = try XCTUnwrap(picture.range(of: "<FrameRate>"))
        let aspect = try XCTUnwrap(picture.range(of: "<ScreenAspectRatio>"))
        XCTAssertTrue(hash.lowerBound < rate.lowerBound, picture)
        XCTAssertTrue(rate.lowerBound < aspect.lowerBound, picture)
    }

    /// Only the picture asset carries them. A MainSound with a
    /// ScreenAspectRatio would break its own sequence.
    func testSoundIsUntouched() throws {
        let xml = cpl(ov: sourceOV(frameRate: nil, aspect: nil))
        let open = try XCTUnwrap(xml.range(of: "<MainSound>"))
        let close = try XCTUnwrap(xml.range(of: "</MainSound>"))
        let sound = String(xml[open.lowerBound..<close.upperBound])
        XCTAssertFalse(sound.contains("<FrameRate>"), sound)
        XCTAssertFalse(sound.contains("<ScreenAspectRatio>"), sound)
    }
}
