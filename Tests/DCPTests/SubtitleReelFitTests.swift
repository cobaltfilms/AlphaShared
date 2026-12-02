import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

// MARK: - Subtitles that run past their reel
//
// ClairMeta, on a package that had already been exported:
//
//   "Subtitle duration coherence with CPL. Subtitle exceed track duration.
//    Subtitle 01:23:37:18 - Track 01:23:36:21 - Reel 2"
//
// An error, found after the export — so the cost of a cue hanging 21 frames
// past the end of reel 2 is a finished package, a QC pass and a re-export.
// The same arithmetic is available before a byte is written.
//
// The rule is ClairMeta's own (`dcp_check_subtitle.py`): the largest TimeOut
// of any cue, converted from the subtitle's edit rate to the CPL's, against
// the CPL asset's Duration — which our writer sets to the reel's duration.

final class SubtitleReelFitTests: XCTestCase {

    private func track(ends: [Double], rate: FrameRate = .fps24) -> Track {
        var t = Track(name: "EN", language: LanguageCode("en"))
        t.frameRate = rate
        t.subtitles = ends.map { end in
            Subtitle(startTime: Timecode.fromSeconds(max(0, end - 1), frameRate: rate),
                     endTime: Timecode.fromSeconds(end, frameRate: rate),
                     textBlocks: [TextBlock(plainText: "x")])
        }
        return t
    }

    private func version(_ tracks: [Track], name: String = "CPL") -> DCPPackageWriter.SubtitleVersion {
        DCPPackageWriter.SubtitleVersion(
            cplName: name,
            reels: tracks.map { DCPPackageWriter.ReelSubtitles(track: $0) })
    }

    private func overruns(_ versions: [DCPPackageWriter.SubtitleVersion],
                          durations: [Int], editRate: Int = 24) -> [SubtitleReelFit.Overrun] {
        SubtitleReelFit.overruns(versions: versions, editRate: editRate) { _, index in
            durations.indices.contains(index) ? durations[index] : 0
        }
    }

    // MARK: The reported case

    /// Reel 2 of a feature: the reel ends at 01:23:36:21 and a cue ends at
    /// 01:23:37:18. Same numbers, said before the export instead of after.
    func testTheCaseFromTheQCReport() throws {
        let reelEnd = (1 * 3600 + 23 * 60 + 36) * 24 + 21     // 01:23:36:21
        let cueEnd = (1 * 3600 + 23 * 60 + 37) * 24 + 18      // 01:23:37:18
        let reel2 = track(ends: [Double(cueEnd) / 24.0])

        let found = overruns([version([track(ends: [10]), reel2])],
                             durations: [1000, reelEnd])

        let overrun = try XCTUnwrap(found.first)
        XCTAssertEqual(found.count, 1, "only reel 2 is over")
        XCTAssertEqual(overrun.reelNumber, 2)
        XCTAssertEqual(overrun.lastCueEnd, cueEnd)
        XCTAssertEqual(overrun.reelDuration, reelEnd)
        XCTAssertEqual(overrun.overshoot, 21)
        XCTAssertTrue(overrun.message.contains("01:23:37:18"), overrun.message)
        XCTAssertTrue(overrun.message.contains("01:23:36:21"), overrun.message)
        XCTAssertTrue(overrun.message.contains("reel 2"), overrun.message)
    }

    // MARK: The boundary

    /// A cue ending exactly at the reel's last frame FITS. Off by one here and
    /// the warning fires on every correctly-cut package, which is how a
    /// warning stops being read.
    func testACueEndingExactlyAtTheReelEndFits() {
        XCTAssertTrue(overruns([version([track(ends: [10])])], durations: [240]).isEmpty,
                      "10 s at 24 fps is exactly 240 edit units")
    }

    func testOneFrameOverIsReported() throws {
        let found = overruns([version([track(ends: [10 + 1.0 / 24.0])])], durations: [240])
        XCTAssertEqual(try XCTUnwrap(found.first).overshoot, 1)
    }

    // MARK: What it counts

    /// A track pasted a second late has hundreds of cues past the end, not
    /// one — and "1 subtitle" would read as a rounding slip rather than the
    /// misalignment it is.
    func testEveryOverrunningCueIsCounted() throws {
        let late = track(ends: [11, 12, 13, 14])
        let found = overruns([version([late])], durations: [240])
        let overrun = try XCTUnwrap(found.first)
        XCTAssertEqual(overrun.cueCount, 4)
        XCTAssertEqual(overrun.lastCueEnd, 14 * 24, "reported against the LAST one")
    }

    func testAVersionIsNamedSoAMultiCPLPackageSaysWhich() throws {
        let found = overruns([version([track(ends: [20])], name: "FR-EN"),
                              version([track(ends: [5])], name: "FR-DE")],
                             durations: [240])
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(try XCTUnwrap(found.first).message.contains("FR-EN"))
    }

    // MARK: What it leaves alone

    /// A passthrough MXF ships as it is: re-timing someone else's subtitle
    /// file is not something a warning should imply we could do.
    func testAPassthroughReelIsNotJudged() {
        var reel = DCPPackageWriter.ReelSubtitles(track: track(ends: [999]))
        reel.passthroughMXF = URL(fileURLWithPath: "/tmp/sub.mxf")
        let version = DCPPackageWriter.SubtitleVersion(cplName: "CPL", reels: [reel])
        XCTAssertTrue(overruns([version], durations: [240]).isEmpty)
    }

    func testAnAbsentReelIsNotJudged() {
        var reel = DCPPackageWriter.ReelSubtitles(track: track(ends: [999]))
        reel.isAbsent = true
        let version = DCPPackageWriter.SubtitleVersion(cplName: "CPL", reels: [reel])
        XCTAssertTrue(overruns([version], durations: [240]).isEmpty)
    }

    /// A reel with no stated duration cannot be judged against one. (A
    /// subtitle-only OV derives its duration FROM the cues, so it can never
    /// overrun by construction.)
    func testAReelWithNoDurationIsNotJudged() {
        XCTAssertTrue(overruns([version([track(ends: [999])])], durations: [0]).isEmpty)
    }

    // MARK: Edit rates
    //
    // The XML writes each cue at the TRACK's own TimeCodeRate, so a track at a
    // different rate from the CPL has to be converted — which is exactly what
    // ClairMeta's st_rate/cpl_rate ratio does.

    func testATrackAtADifferentRateIsConvertedToTheCPLsUnits() throws {
        // 10 s at 25 fps = 250 track frames = 240 CPL edit units at 24 fps.
        let found = overruns([version([track(ends: [10], rate: .fps25)])],
                             durations: [239], editRate: 24)
        XCTAssertEqual(try XCTUnwrap(found.first).lastCueEnd, 240,
                       "converted to the composition's edit units, not the track's")
        XCTAssertTrue(overruns([version([track(ends: [10], rate: .fps25)])],
                               durations: [240], editRate: 24).isEmpty)
    }

    // MARK: Through the writer's own Request

    /// The planner and the writer both ask this of a finished Request, so the
    /// reel durations are the ones the CPL will carry rather than a second
    /// estimate of them.
    func testTheRequestLevelCheckUsesTheSourceCompositionsReels() throws {
        var picture = DCPAssetRef(kind: .picture, editRateNum: 24,
                                  intrinsicDuration: 240, duration: 240)
        picture.frameRateRaw = "24 1"
        var composition = DCPComposition(standard: .smpte, title: "OV",
                                         editRateNum: 24, editRateDen: 1)
        composition.reels = [DCPReel(picture: picture)]

        var request = DCPPackageWriter.Request(
            packageName: "P", standard: .smpte,
            sourceComposition: composition,
            mediaMode: .reference,
            versions: [version([track(ends: [11])])],
            frameRate: .fps24)
        request.profile = .smpte422

        let found = DCPPackageWriter.subtitleOverruns(in: request)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.reelDuration, 240, "the reel's own duration")
        XCTAssertEqual(found.first?.lastCueEnd, 264)
    }
}
