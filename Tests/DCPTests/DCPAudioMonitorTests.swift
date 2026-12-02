import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead

// MARK: - The monitoring downmix
//
// Two properties matter here and neither is obvious from reading the struct:
//
//   1. **The cache filename must change with the monitor.** The extracted WAV
//      is cached per composition. If the name did not carry the mode, picking
//      "Centre" would find the previous stereo WAV already on disk, hand it
//      back, and the setting would appear to do nothing — silently, with no
//      error anywhere.
//
//   2. **The default must keep the OLD filename.** Every Mac that has ever
//      played a DCP has `audio.wav` files cached. Renaming the default would
//      re-extract every package on first launch after the update, for no gain.
//
// Plus the thing a reviewer cannot check by eye: the D-Cinema channel order.
// Centre is channel 3 (zero-based c2). Off by one and "solo the dialogue"
// plays the LFE.

final class DCPAudioMonitorTests: XCTestCase {

    // MARK: Cache identity

    func testTheDefaultMonitorKeepsTheHistoricalFilename() {
        XCTAssertEqual(DCPAudioMonitor.default.cacheFilename, "audio.wav",
                       "renaming the default invalidates every cached WAV on every "
                         + "user's machine for no benefit")
        XCTAssertTrue(DCPAudioMonitor.default.isLegacyDefault)
    }

    func testEachModeGetsItsOwnCacheFilename() {
        let names = Set(DCPAudioMonitor.Mode.allCases.map {
            DCPAudioMonitor(mode: $0).cacheFilename
        })
        XCTAssertEqual(names.count, DCPAudioMonitor.Mode.allCases.count,
                       "two modes sharing a filename means one silently plays the other's audio")
    }

    func testSoloingADifferentChannelIsADifferentCacheEntry() {
        let c3 = DCPAudioMonitor(mode: .soloChannel, soloChannel: 3).cacheFilename
        let c5 = DCPAudioMonitor(mode: .soloChannel, soloChannel: 5).cacheFilename
        XCTAssertNotEqual(c3, c5)
    }

    func testGainIsPartOfTheCacheIdentity() {
        let flat = DCPAudioMonitor(mode: .centre, gainDB: 0).cacheFilename
        let up = DCPAudioMonitor(mode: .centre, gainDB: 6).cacheFilename
        let down = DCPAudioMonitor(mode: .centre, gainDB: -6).cacheFilename
        XCTAssertEqual(Set([flat, up, down]).count, 3,
                       "a trimmed WAV must not be served as the untrimmed one")
    }

    /// A gain of 3 and a gain of 3.0 are the same setting and must not
    /// produce two caches of identical audio.
    func testEquivalentGainsShareOneCacheEntry() {
        XCTAssertEqual(DCPAudioMonitor(mode: .centre, gainDB: 3).cacheFilename,
                       DCPAudioMonitor(mode: .centre, gainDB: 3.0).cacheFilename)
    }

    func testCacheFilenamesAreFilesystemSafe() {
        let hostile = [
            DCPAudioMonitor(mode: .soloChannel, soloChannel: 6, gainDB: -6.5),
            DCPAudioMonitor(mode: .centre, gainDB: 12),
            DCPAudioMonitor(mode: .frontLeftRight, gainDB: -0.5),
        ]
        for monitor in hostile {
            let name = monitor.cacheFilename
            XCTAssertNil(name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:+ ")),
                         "\(name) is not safe as a filename")
            XCTAssertTrue(name.hasSuffix(".wav"))
        }
    }

    // MARK: ffmpeg arguments

    func testTheDefaultStillAsksForAPlainStereoDownmixWhenTheSourceIsUnprobed() {
        XCTAssertEqual(DCPAudioMonitor.default.ffmpegArguments, ["-ac", "2"],
                       "the untouched path must be byte-for-byte what it was before")
    }

    // MARK: The 16-channel Bv2.1 fold-down
    //
    // A 16-channel MCA bed declares `FL+FR+FC+LFE+SL+SR+UNK+UNK+…`, a layout
    // swresample refuses outright, so `-ac 2` failed the entire extraction and
    // told the operator the DCP's audio could not be read — about a package
    // easyDCP plays without complaint. `pan` addresses channels by index and
    // never asks the layout's name, which is why the fix is a matrix and not a
    // flag.

    func testSixteenChannelSourceFoldsTheFiveOneBedAndIgnoresTheRest() {
        let args = DCPAudioMonitor.default.ffmpegArguments(sourceChannels: 16)
        XCTAssertEqual(args.first, "-af")
        XCTAssertEqual(args.last, "pan=stereo|c0=c0+0.707*c2+0.707*c4|c1=c1+0.707*c2+0.707*c5")
        XCTAssertFalse(args.contains("-ac"),
                       "-ac is what could not name the layout in the first place")
    }

    /// Channels past the sixth are HI, VI-N and sign-language video audio.
    /// Folding those into a monitoring mix would put a narrator over the film.
    func testAccessibilityChannelsNeverReachTheFoldDown() {
        let pan = try? XCTUnwrap(DCPAudioMonitor.foldDownMatrix(channels: 16))
        for channel in 6...15 {
            XCTAssertFalse(pan?.contains("c\(channel)") ?? true,
                           "channel \(channel) must stay out of the monitoring fold-down")
        }
    }

    /// Referencing c4 on a stereo file is an ffmpeg error, not a quiet no-op,
    /// so the matrix has to match the source it is given.
    func testTheMatrixNeverAddressesAChannelTheSourceDoesNotHave() {
        XCTAssertEqual(DCPAudioMonitor.foldDownMatrix(channels: 1), "pan=stereo|c0=c0|c1=c0")
        XCTAssertEqual(DCPAudioMonitor.foldDownMatrix(channels: 2), "pan=stereo|c0=c0|c1=c1")
        XCTAssertEqual(DCPAudioMonitor.foldDownMatrix(channels: 5),
                       "pan=stereo|c0=c0+0.707*c2|c1=c1+0.707*c2")
        XCTAssertNil(DCPAudioMonitor.foldDownMatrix(channels: 0))
    }

    func testSixChannelSourceGetsTheSameBedAsSixteen() {
        XCTAssertEqual(DCPAudioMonitor.foldDownMatrix(channels: 6),
                       DCPAudioMonitor.foldDownMatrix(channels: 16))
    }

    /// The soloing modes were never broken by the layout — they must keep
    /// behaving identically whether or not the source was probed.
    func testProbingDoesNotChangeTheSoloingModes() {
        for mode in [DCPAudioMonitor.Mode.centre, .frontLeftRight, .soloChannel] {
            let monitor = DCPAudioMonitor(mode: mode)
            XCTAssertEqual(monitor.ffmpegArguments(sourceChannels: 16),
                           monitor.ffmpegArguments(sourceChannels: nil))
        }
    }

    /// Channel 3 in D-Cinema order is C. ffmpeg's `pan` is zero-based, so it
    /// must say c2 — the one place an off-by-one plays the LFE and sounds
    /// plausible enough to ship.
    func testCentreSelectsDCinemaChannelThree() {
        let args = DCPAudioMonitor(mode: .centre).ffmpegArguments
        XCTAssertEqual(args.first, "-af")
        XCTAssertEqual(args.last, "pan=stereo|c0=c2|c1=c2")
    }

    func testSoloIsOneBasedAtTheAPIAndZeroBasedAtFFmpeg() {
        let args = DCPAudioMonitor(mode: .soloChannel, soloChannel: 1).ffmpegArguments
        XCTAssertEqual(args.last, "pan=stereo|c0=c0|c1=c0")
    }

    func testSoloBelowChannelOneDoesNotProduceANegativeChannel() {
        let args = DCPAudioMonitor(mode: .soloChannel, soloChannel: 0).ffmpegArguments
        XCTAssertEqual(args.last, "pan=stereo|c0=c0|c1=c0",
                       "a negative channel index is an ffmpeg parse error at playback time")
    }

    func testFrontLeftRightTakesTheChannelsDiscretelyRatherThanFoldingDown() {
        let args = DCPAudioMonitor(mode: .frontLeftRight).ffmpegArguments
        XCTAssertEqual(args.last, "pan=stereo|c0=c0|c1=c1")
        XCTAssertFalse(args.contains("-ac"),
                       "-ac 2 alongside pan would re-introduce the fold-down this mode exists to avoid")
    }

    func testGainIsAppendedAfterTheRoutingNotInsteadOfIt() {
        let args = DCPAudioMonitor(mode: .centre, gainDB: -6).ffmpegArguments
        XCTAssertEqual(args.first, "-af")
        XCTAssertEqual(args.last, "pan=stereo|c0=c2|c1=c2,volume=-6.00dB")
    }

    /// Gain on the default mode has to switch from `-ac 2` to a filter chain,
    /// because the two cannot both be expressed as bare `-ac`.
    func testGainOnTheDownmixStillProducesAValidChain() {
        let args = DCPAudioMonitor(mode: .stereoDownmix, gainDB: 3).ffmpegArguments
        XCTAssertEqual(args, ["-af", "volume=3.00dB"])
    }

    /// Every mode must yield two channels: the WAV writer downstream stamps a
    /// stereo header, so a mode producing any other count writes a file whose
    /// header lies about its contents.
    func testEveryModeProducesStereo() {
        for mode in DCPAudioMonitor.Mode.allCases {
            let args = DCPAudioMonitor(mode: mode).ffmpegArguments
            if let index = args.firstIndex(of: "-af") {
                XCTAssertTrue(args[index + 1].hasPrefix("pan=stereo"),
                              "\(mode) must pan to stereo")
            } else {
                XCTAssertEqual(args, ["-ac", "2"], "\(mode) must ask for two channels")
            }
        }
    }

    // MARK: Channel labels

    func testChannelLabelsFollowDCinemaOrder() {
        XCTAssertEqual(DCPAudioMonitor.channelLabel(1), "L")
        XCTAssertEqual(DCPAudioMonitor.channelLabel(3), "C")
        XCTAssertEqual(DCPAudioMonitor.channelLabel(4), "LFE")
        XCTAssertEqual(DCPAudioMonitor.channelLabel(6), "Rs")
    }

    /// Past the 5.1 bed the layout depends on the soundfield group, so the
    /// label must stay generic rather than assert a channel it cannot know.
    func testUnknownChannelsAreNotGuessed() {
        XCTAssertEqual(DCPAudioMonitor.channelLabel(12), "Ch 12")
    }
}
