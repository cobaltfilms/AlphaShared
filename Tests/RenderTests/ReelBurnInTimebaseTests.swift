import XCTest
import AlphaSubCore
import AlphaSubDCPRead
@testable import AlphaSubVideoExport

/// Burning a multi-reel DCP in has to put every cue over the same frame the
/// timeline put it over. The two used to answer that differently: the timeline
/// asks `ReelTimebase`, while the merge below read the `dcp_reel_local`
/// metadata directly — so a track handed over by AlphaDCP, which carries no
/// stamp of its own and is known to be reel-local only because a reel names it,
/// was SLICED here and SHIFTED there. The burn-in did not match the picture the
/// spotter had approved.
@MainActor
final class ReelBurnInTimebaseTests: XCTestCase {

    /// Two 10-second reels at 24 fps.
    private func composition(assigning trackID: UUID?, reel: Int = 1) -> DCPComposition {
        var comp = DCPComposition(standard: .smpte, title: "Film",
                                  editRateNum: 24, editRateDen: 1)
        let picture = DCPAssetRef(kind: .picture, editRateNum: 24,
                                  intrinsicDuration: 240, duration: 240)
        comp.reels = [DCPReel(picture: picture), DCPReel(picture: picture)]
        if let trackID {
            comp.reels[reel].subtitle = .projectSubtitle(trackID: trackID, editRateNum: 24,
                                                         duration: 240)
        }
        return comp
    }

    private func track(id: UUID = UUID(), start: Double, end: Double) -> Track {
        var t = Track(id: id, name: "FR", language: "fr")
        t.frameRate = .fps24
        t.subtitles = [Subtitle(startTime: Timecode.fromSeconds(start, frameRate: .fps24),
                                endTime: Timecode.fromSeconds(end, frameRate: .fps24),
                                textBlocks: [TextBlock(plainText: "Bonjour")])]
        return t
    }

    /// The handed-over case: nothing on the track, a reel naming it. Its cue at
    /// 2 s is reel-2-local, so it burns in at 12 s on the composition. Sliced
    /// instead, a 2-second cue would be taken from reel 2's window — i.e. from
    /// composition second 12 — and vanish, because the track has nothing there.
    func testAnUnstampedTrackNamedByAReelBurnsInAtItsReelStart() throws {
        let t = track(start: 2, end: 4)
        let merged = try XCTUnwrap(VideoExportModel.mergedReelBurnInTrack(
            composition: composition(assigning: t.id), tracks: [t]))

        XCTAssertEqual(merged.subtitles.count, 1)
        XCTAssertEqual(merged.subtitles[0].startTime.seconds, 12, accuracy: 0.001,
                       "reel 2 starts at 10 s and the cue is 2 s into it")
        XCTAssertEqual(merged.subtitles[0].endTime.seconds, 14, accuracy: 0.001)
    }

    /// The stamped case, unchanged: a track imported from a multi-reel package
    /// carries the reader's own flag.
    func testAStampedReelLocalTrackIsUnaffected() throws {
        var t = track(start: 2, end: 4)
        let comp = composition(assigning: t.id)
        t.metadata[DCPPackageReader.reelLocalMetadataKey] = "1"
        t.metadata[DCPPackageReader.reelIndexMetadataKey] = "1"
        t.metadata[DCPPackageReader.reelCompositionMetadataKey] = comp.uuid.uuidString

        let merged = try XCTUnwrap(VideoExportModel.mergedReelBurnInTrack(
            composition: comp, tracks: [t]))
        XCTAssertEqual(merged.subtitles[0].startTime.seconds, 12, accuracy: 0.001)
    }

    /// The mirror, and the reason this is not simply "a reel names it". A reel
    /// INDEX without the flag is AlphaSUB's record of which reel a
    /// COMPOSITION-TIME track feeds: its cue at 12 s is already absolute, so it
    /// is sliced into reel 2 and comes back out at 12 s — not 22.
    func testAReelIndexWithoutTheFlagIsStillSlicedFromCompositionTime() throws {
        var t = track(start: 12, end: 14)
        let comp = composition(assigning: t.id)
        t.metadata[DCPPackageReader.reelIndexMetadataKey] = "1"
        t.metadata[DCPPackageReader.reelCompositionMetadataKey] = comp.uuid.uuidString

        let merged = try XCTUnwrap(VideoExportModel.mergedReelBurnInTrack(
            composition: comp, tracks: [t]))
        XCTAssertEqual(merged.subtitles[0].startTime.seconds, 12, accuracy: 0.001,
                       "shifting an already-absolute cue would put it at 22 s")
    }
}
