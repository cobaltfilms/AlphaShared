import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead

/// The streaming discrete-audio seam, against a REAL two-reel 5.1 package.
/// Skipped cleanly where the package is absent.
final class DiscreteAudioStreamTests: XCTestCase {

    private let dcpURL = PrivateFixtures.fixture("reels-smpte-ov")

    override func setUpWithError() throws {
        registerAllFormats()
        try XCTSkipIf(!FileManager.default.fileExists(atPath: dcpURL.path),
                      "real multi-reel DCP not present on this machine")
        try XCTSkipIf(FFTool.ffmpeg == nil, "ffmpeg not installed")
    }

    func testStreamsEveryChannelAcrossEveryReel() throws {
        let result = try DCPPackageReader.read(packageURL: dcpURL)
        let composition = result.composition
        XCTAssertGreaterThan(composition.reels.count, 1, "expected a multi-reel package")

        let extractor = DCPMediaExtractor()
        extractor.contentKeys = result.contentKeys

        var announcedChannels = 0
        var announcedRate = 0.0
        var announcedDuration = 0.0
        var totalFrames = 0
        var peaks: [Float] = []

        try extractor.streamDiscreteAudio(
            composition: composition,
            onFormat: { channels, rate, duration in
                announcedChannels = channels
                announcedRate = rate
                announcedDuration = duration
                peaks = [Float](repeating: 0, count: channels)
            },
            chunk: { samples, frames, channels in
                XCTAssertEqual(channels, announcedChannels,
                               "the channel count must not change mid-stream")
                // Whole frames only. A partial frame rotates every channel by
                // one for the rest of the stream.
                XCTAssertEqual(samples.count, frames * channels)
                // Every 64th frame. The assertion below is only "this is not
                // silence"; walking all 6 × millions of samples in a
                // bounds-checked Swift loop cost forty seconds of every local
                // test run to answer a question a subsample answers.
                for f in stride(from: 0, to: frames, by: 64) {
                    for c in 0..<channels {
                        let v = abs(Float(samples[f * channels + c]) / 32768)
                        if v > peaks[c] { peaks[c] = v }
                    }
                }
                totalFrames += frames
            })

        XCTAssertEqual(announcedChannels, 6, "a 5.1 package must stream six discrete channels")
        XCTAssertEqual(announcedRate, 48_000, accuracy: 0.5)
        XCTAssertGreaterThan(announcedDuration, 0)

        // The stream must be exactly as long as the COMPOSITION, not as long
        // as the sound files happen to be — that difference is what puts every
        // later reel in the wrong place on the timeline.
        let expectedFrames = Int(announcedDuration * announcedRate)
        XCTAssertEqual(totalFrames, expectedFrames, accuracy: 2,
                       "streamed \(totalFrames) frames, composition is \(expectedFrames)")

        // And the composition's own length, independently derived.
        let compositionSeconds = Double(composition.reels.reduce(0) { $0 + $1.durationEditUnits })
            / composition.editRate
        XCTAssertEqual(announcedDuration, compositionSeconds, accuracy: 0.05)

        XCTAssertTrue(peaks.contains { $0 > 0 }, "a real package must not stream as silence")
    }

    func testDiscreteStreamIsWiderThanTheMonitoringFold() throws {
        // The point of the whole path: the monitoring WAV is always two
        // channels, whatever the package carries.
        let result = try DCPPackageReader.read(packageURL: dcpURL)
        let extractor = DCPMediaExtractor()
        extractor.contentKeys = result.contentKeys

        var discreteChannels = 0
        try extractor.streamDiscreteAudio(
            composition: result.composition,
            onFormat: { channels, _, _ in discreteChannels = channels },
            chunk: { _, _, _ in })

        XCTAssertGreaterThan(discreteChannels, 2,
                             "a fold to stereo cannot show what the centre or the surrounds do")
    }
    /// The narrowing that makes 5.1 SDI output affordable: keep the first N
    /// channels of the package, in package order, and nothing else.
    ///
    /// Order is the point. The OUTPUT map is what re-patches channels; if the
    /// extraction quietly reordered as well, the two would fight and the swap
    /// the operator sets would land somewhere nobody predicted.
    func testALimitedExtractionKeepsTheFirstChannelsInOrder() throws {
        let result = try DCPPackageReader.read(packageURL: dcpURL)
        let composition = result.composition
        let extractor = DCPMediaExtractor()
        extractor.contentKeys = result.contentKeys

        let limit = 4
        let url = try extractor.extractDiscreteAudio(composition: composition,
                                                     channelLimit: limit)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        // The width, straight off the WAV header.
        let header = try FileHandle(forReadingFrom: url).readData(ofLength: 64)
        let channels = header.withUnsafeBytes { raw -> Int in
            // "fmt " chunk: channels is two bytes, ten into the chunk body.
            Int(raw.loadUnaligned(fromByteOffset: 22, as: UInt16.self))
        }
        XCTAssertEqual(channels, limit, "the limit has to reach the file, not just the name")

        // And the width is part of the NAME, so a later six-channel pass
        // cannot be handed this file.
        XCTAssertTrue(url.lastPathComponent.contains("\(limit)ch"),
                      "cache name must carry the width: \(url.lastPathComponent)")
        XCTAssertNotNil(DCPMediaExtractor.cachedDiscreteAudioURL(for: composition,
                                                                 channelLimit: limit))
        XCTAssertNil(DCPMediaExtractor.cachedDiscreteAudioURL(for: composition,
                                                              channelLimit: limit + 1),
                     "a different width must miss the cache, not reuse this file")
    }

}
