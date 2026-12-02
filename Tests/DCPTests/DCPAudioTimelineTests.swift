import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead

// MARK: - Reel-aligned monitoring audio
//
// The fault these guard against: import a multi-reel DCP, replace reel 1's
// assets with something of a different length, and every later reel's sound
// plays early or late by the difference — for good, because saving and
// re-opening the project rebuilt the same concatenation.
//
// The rule is that a reel's sound occupies its REEL's length on the timeline,
// whatever the sound file's own length happens to be. Longer is cut, shorter
// is padded, absent is silence.

final class DCPAudioTimelineTests: XCTestCase {

    private func reel(entry: Int = 0, sound: Int?, duration: Int)
        -> (entryPoint: Int, soundDuration: Int?, reelDuration: Int) {
        (entryPoint: entry, soundDuration: sound, reelDuration: duration)
    }

    // MARK: The timeline

    func testEachReelOccupiesItsOwnLength() {
        let plan = DCPAudioTimeline.plan(reels: [reel(sound: 2400, duration: 2400),
                                                 reel(sound: 1200, duration: 1200)],
                                         editRate: 24)
        XCTAssertEqual(plan.map(\.sampleFrames), [4_800_000, 2_400_000])
    }

    /// The regression. Reel 1's picture is replaced with a longer asset, so the
    /// reel grows; its sound file did not. Reel 2 must still start where the
    /// picture puts it, which means reel 1 contributes its REEL's worth of
    /// samples, padded.
    func testAShortSoundIsPaddedToItsReelSoReelTwoStartsOnTime() {
        let plan = DCPAudioTimeline.plan(reels: [reel(sound: 2400, duration: 2500),
                                                 reel(sound: 1200, duration: 1200)],
                                         editRate: 24)
        XCTAssertEqual(plan[0].sampleFrames, 5_000_000,
                       "the reel's length, not the sound file's")
        XCTAssertEqual(plan[0].durationSeconds, 100, accuracy: 1e-9,
                       "only what the file has is decoded — the rest is silence")
        XCTAssertEqual(plan[1].sampleFrames, 2_400_000)
    }

    func testALongerSoundIsCutToItsReel() {
        let plan = DCPAudioTimeline.plan(reels: [reel(sound: 3000, duration: 2400)],
                                         editRate: 24)
        XCTAssertEqual(plan[0].sampleFrames, 4_800_000)
        XCTAssertEqual(plan[0].durationSeconds, 100, accuracy: 1e-9)
    }

    /// A picture-only reel used to contribute nothing at all, which pulled
    /// every later reel earlier by its whole length.
    func testAReelWithNoSoundContributesSilenceNotNothing() {
        let plan = DCPAudioTimeline.plan(reels: [reel(sound: nil, duration: 240),
                                                 reel(sound: 2400, duration: 2400)],
                                         editRate: 24)
        XCTAssertTrue(plan[0].isSilent)
        XCTAssertEqual(plan[0].sampleFrames, 480_000)
        XCTAssertEqual(plan[0].durationSeconds, 0)
        XCTAssertEqual(plan[1].sampleFrames, 4_800_000)
    }

    func testTheEntryPointIsWhereDecodingStarts() {
        let plan = DCPAudioTimeline.plan(reels: [reel(entry: 48, sound: 2400, duration: 2400)],
                                         editRate: 24)
        XCTAssertEqual(plan[0].startSeconds, 2, accuracy: 1e-9)
    }

    // MARK: Rounding

    /// 25 fps over 48 kHz divides exactly; 23.976 does not. Reel starts are
    /// rounded from the running offset rather than accumulated per reel, so
    /// the error cannot grow reel by reel.
    func testReelStartsDoNotDriftAtANonDividingRate() {
        let rate = 24000.0 / 1001.0
        let reels = Array(repeating: reel(sound: 1000, duration: 1000), count: 8)
        let plan = DCPAudioTimeline.plan(reels: reels, editRate: rate)

        var accumulated = 0
        for (index, segment) in plan.enumerated() {
            let ideal = DCPAudioTimeline.sampleFrame(atEditUnits: index * 1000, editRate: rate)
            XCTAssertLessThanOrEqual(abs(accumulated - ideal), 1,
                                     "reel \(index + 1) starts \(accumulated - ideal) samples off")
            accumulated += segment.sampleFrames
        }
    }

    func testTotalLengthMatchesTheComposition() {
        let rate = 24000.0 / 1001.0
        let reels = Array(repeating: reel(sound: 1000, duration: 1000), count: 8)
        let total = DCPAudioTimeline.plan(reels: reels, editRate: rate)
            .reduce(0) { $0 + $1.sampleFrames }
        XCTAssertEqual(total, DCPAudioTimeline.sampleFrame(atEditUnits: 8000, editRate: rate))
    }

    // MARK: Degenerate input

    func testAZeroEditRateYieldsNoPlanRatherThanADivideByZero() {
        XCTAssertTrue(DCPAudioTimeline.plan(reels: [reel(sound: 100, duration: 100)],
                                            editRate: 0).isEmpty)
    }

    func testByteCountIsStereoSixteenBit() {
        XCTAssertEqual(DCPAudioTimeline.byteCount(frames: 48_000, channels: 2), 192_000)
        XCTAssertEqual(DCPAudioTimeline.byteCount(frames: -5, channels: 2), 0)
    }
}

// MARK: - The cache key
//
// The WAV is cached under Application Support keyed on the composition. The
// composition UUID does NOT change when an operator assigns a different asset
// to a reel, so a cache keyed on it alone handed the stale WAV straight back —
// and outlived the project, which is why re-opening never helped.

final class DCPAudioCacheIdentityTests: XCTestCase {

    private func composition(soundPath: String = "/tmp/reel1.mxf",
                             entryPoint: Int = 0,
                             soundDuration: Int = 2400,
                             pictureDuration: Int = 2400) -> DCPComposition {
        var picture = DCPAssetRef(kind: .picture, editRateNum: 24,
                                  intrinsicDuration: pictureDuration,
                                  duration: pictureDuration)
        picture.filePath = "/tmp/reel1-picture.mxf"
        var sound = DCPAssetRef(kind: .sound, editRateNum: 24,
                                intrinsicDuration: soundDuration,
                                entryPoint: entryPoint, duration: soundDuration)
        sound.filePath = soundPath
        let uuid = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        return DCPComposition(uuid: uuid, standard: .smpte, title: "Test",
                              reels: [DCPReel(picture: picture, sound: sound)])
    }

    func testTheSameCompositionKeepsTheSameCacheFile() {
        XCTAssertEqual(DCPMediaExtractor.audioCacheFilename(for: composition(), monitor: .default),
                       DCPMediaExtractor.audioCacheFilename(for: composition(), monitor: .default))
    }

    func testAssigningADifferentSoundFileChangesTheCacheFile() {
        XCTAssertNotEqual(
            DCPMediaExtractor.audioCacheFilename(for: composition(), monitor: .default),
            DCPMediaExtractor.audioCacheFilename(for: composition(soundPath: "/tmp/new.mxf"),
                                                 monitor: .default))
    }

    func testRewindowingTheSameFileChangesTheCacheFile() {
        XCTAssertNotEqual(
            DCPMediaExtractor.audioCacheFilename(for: composition(), monitor: .default),
            DCPMediaExtractor.audioCacheFilename(for: composition(entryPoint: 48),
                                                 monitor: .default))
        XCTAssertNotEqual(
            DCPMediaExtractor.audioCacheFilename(for: composition(), monitor: .default),
            DCPMediaExtractor.audioCacheFilename(for: composition(soundDuration: 1200),
                                                 monitor: .default))
    }

    /// A longer picture stretches the reel, so the sound has to be re-padded —
    /// the WAV's contents change even though no sound asset was touched.
    func testALongerPictureChangesTheCacheFile() {
        XCTAssertNotEqual(
            DCPMediaExtractor.audioCacheFilename(for: composition(), monitor: .default),
            DCPMediaExtractor.audioCacheFilename(for: composition(pictureDuration: 2500),
                                                 monitor: .default))
    }

    func testTheMonitorIsStillPartOfTheName() {
        XCTAssertNotEqual(
            DCPMediaExtractor.audioCacheFilename(for: composition(), monitor: .default),
            DCPMediaExtractor.audioCacheFilename(for: composition(),
                                                 monitor: DCPAudioMonitor(mode: .centre)))
    }
}
