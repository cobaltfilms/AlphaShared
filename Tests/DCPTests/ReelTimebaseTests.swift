import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead

/// A multi-reel DCP is edited reel-locally and played as one composition, so
/// every surface that draws a cue against the picture (waveform, overlay, SDI)
/// has to add the reel's start back on. Getting this wrong puts every cue
/// after reel 1 exactly one reel-1 duration early — which is what an operator
/// reports as "the second reel is out of sync".
///
/// These rules used to live on `SubtitleDocumentViewModel`, where nothing can
/// test them.
final class ReelTimebaseTests: XCTestCase {

    /// Two reels at 24 fps: reel 1 is 240 eu (10 s), reel 2 is 2400 eu, so
    /// reel 2 starts at composition 10 s.
    private func twoReelComposition(uuid: UUID = UUID()) -> DCPComposition {
        var composition = DCPComposition(uuid: uuid, standard: .smpte, title: "OV",
                                         editRateNum: 24, editRateDen: 1)
        for duration in [240, 2400] {
            let picture = DCPAssetRef(kind: .picture, editRateNum: 24,
                                      intrinsicDuration: duration, duration: duration)
            composition.reels.append(DCPReel(picture: picture))
        }
        return composition
    }

    /// A cue two seconds into whichever reel it belongs to.
    private func reelLocalTrack() -> Track {
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            Subtitle(startTime: Timecode(totalFrames: 48, frameRate: .fps24),
                     endTime: Timecode(totalFrames: 96, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Two seconds in")]),
        ]
        return track
    }

    private func startSeconds(_ cues: [Subtitle]) -> Double {
        cues.first?.startTime.seconds ?? -1
    }

    // MARK: The stamped case — a track imported from a multi-reel package

    func testStampedReelLocalTrackIsShiftedByItsReelStart() {
        let composition = twoReelComposition()
        var track = reelLocalTrack()
        track.metadata[DCPPackageReader.reelLocalMetadataKey] = "1"
        track.metadata[DCPPackageReader.reelIndexMetadataKey] = "1"
        track.metadata[DCPPackageReader.reelCompositionMetadataKey] = composition.uuid.uuidString

        XCTAssertTrue(ReelTimebase.isReelLocal(track, in: [composition]))
        XCTAssertEqual(startSeconds(ReelTimebase.compositionCues(for: track,
                                                                 in: [composition])),
                       12, accuracy: 0.001, "reel 2 starts at 10 s, cue is 2 s into it")
    }

    func testReelOneIsNeverShifted() {
        let composition = twoReelComposition()
        var track = reelLocalTrack()
        track.metadata[DCPPackageReader.reelLocalMetadataKey] = "1"
        track.metadata[DCPPackageReader.reelIndexMetadataKey] = "0"
        track.metadata[DCPPackageReader.reelCompositionMetadataKey] = composition.uuid.uuidString

        XCTAssertEqual(startSeconds(ReelTimebase.compositionCues(for: track,
                                                                 in: [composition])),
                       2, accuracy: 0.001)
    }

    /// Multi-CPL: the stamp names which composition the reel index counts in.
    func testStampNamesItsOwnComposition() {
        let other = twoReelComposition()
        var mine = DCPComposition(standard: .smpte, title: "FR OV",
                                  editRateNum: 24, editRateDen: 1)
        for duration in [480, 2400] {   // reel 1 is 20 s in THIS composition
            let picture = DCPAssetRef(kind: .picture, editRateNum: 24,
                                      intrinsicDuration: duration, duration: duration)
            mine.reels.append(DCPReel(picture: picture))
        }
        var track = reelLocalTrack()
        track.metadata[DCPPackageReader.reelLocalMetadataKey] = "1"
        track.metadata[DCPPackageReader.reelIndexMetadataKey] = "1"
        track.metadata[DCPPackageReader.reelCompositionMetadataKey] = mine.uuid.uuidString

        XCTAssertEqual(startSeconds(ReelTimebase.compositionCues(for: track,
                                                                 in: [other, mine])),
                       22, accuracy: 0.001, "20 s reel start + 2 s into the reel")
    }

    // MARK: The AlphaDCP handoff case — the binding is in the composition

    /// AlphaDCP keeps the timing model on the subtitle SOURCE, and only the
    /// track crosses the bridge. What comes with it is the composition, whose
    /// reel still names the track — and over there a reel slot only ever names
    /// a reel-local source. Before this was honoured, a whole-package handoff
    /// drew reel 2 one reel-1 duration early.
    func testSlotBindingAloneMakesATrackReelLocal() {
        var composition = twoReelComposition()
        let track = reelLocalTrack()
        composition.reels[1].subtitle = DCPAssetRef.projectSubtitle(
            trackID: track.id, editRateNum: 24, duration: 2400, language: "fr")

        XCTAssertTrue(ReelTimebase.isReelLocal(track, in: [composition]))
        XCTAssertEqual(ReelTimebase.assignment(for: track, in: [composition])?.reelIndex, 1)
        XCTAssertEqual(startSeconds(ReelTimebase.compositionCues(for: track,
                                                                 in: [composition])),
                       12, accuracy: 0.001)
    }

    /// The mirror case, and the reason the rule is not simply "a slot names
    /// it": AlphaSUB's own reel editor records which reel a COMPOSITION-TIME
    /// track feeds by stamping the index without the reel-local flag. Shifting
    /// that track would move cues that are already absolute.
    func testStampedIndexWithoutTheFlagStaysCompositionTime() {
        var composition = twoReelComposition()
        var track = reelLocalTrack()
        track.metadata[DCPPackageReader.reelIndexMetadataKey] = "1"
        track.metadata[DCPPackageReader.reelCompositionMetadataKey] = composition.uuid.uuidString
        composition.reels[1].subtitle = DCPAssetRef.projectSubtitle(
            trackID: track.id, editRateNum: 24, duration: 2400)

        XCTAssertFalse(ReelTimebase.isReelLocal(track, in: [composition]))
        XCTAssertEqual(startSeconds(ReelTimebase.compositionCues(for: track,
                                                                 in: [composition])),
                       2, accuracy: 0.001, "cue times are already composition time")
    }

    func testUnassignedTrackIsNeverShifted() {
        let composition = twoReelComposition()
        let track = reelLocalTrack()
        XCTAssertFalse(ReelTimebase.isReelLocal(track, in: [composition]))
        XCTAssertNil(ReelTimebase.assignment(for: track, in: [composition]))
        XCTAssertEqual(startSeconds(ReelTimebase.compositionCues(for: track,
                                                                 in: [composition])),
                       2, accuracy: 0.001)
    }

    /// A handoff carries only the CPLs whose essence is still on disk. A stamp
    /// naming one that did not come along must not silently resolve against
    /// the first composition's reel durations — the reel slot answers instead.
    func testStampNamingAnAbsentCompositionFallsBackToTheSlot() {
        var present = twoReelComposition()
        let track = reelLocalTrack()
        present.reels[1].subtitle = DCPAssetRef.projectSubtitle(
            trackID: track.id, editRateNum: 24, duration: 2400)
        var stamped = track
        stamped.metadata[DCPPackageReader.reelLocalMetadataKey] = "1"
        stamped.metadata[DCPPackageReader.reelIndexMetadataKey] = "1"
        stamped.metadata[DCPPackageReader.reelCompositionMetadataKey] = UUID().uuidString

        XCTAssertEqual(ReelTimebase.assignment(for: stamped, in: [present])?.reelIndex, 1)
        XCTAssertEqual(startSeconds(ReelTimebase.compositionCues(for: stamped,
                                                                 in: [present])),
                       12, accuracy: 0.001)
    }

    // MARK: Playhead mapping

    func testStorageAndMediaSecondsAreInverses() {
        let composition = twoReelComposition()
        var track = reelLocalTrack()
        track.metadata[DCPPackageReader.reelLocalMetadataKey] = "1"
        track.metadata[DCPPackageReader.reelIndexMetadataKey] = "1"
        track.metadata[DCPPackageReader.reelCompositionMetadataKey] = composition.uuid.uuidString

        XCTAssertEqual(ReelTimebase.storageSeconds(15, for: track, in: [composition]),
                       5, accuracy: 0.001)
        XCTAssertEqual(ReelTimebase.mediaSeconds(5, for: track, in: [composition]),
                       15, accuracy: 0.001)
    }

    func testNoCompositionsMeansNoShift() {
        var track = reelLocalTrack()
        track.metadata[DCPPackageReader.reelLocalMetadataKey] = "1"
        track.metadata[DCPPackageReader.reelIndexMetadataKey] = "1"
        XCTAssertEqual(ReelTimebase.storageSeconds(15, for: track, in: []), 15, accuracy: 0.001)
        XCTAssertEqual(startSeconds(ReelTimebase.compositionCues(for: track, in: [])),
                       2, accuracy: 0.001)
    }
}
