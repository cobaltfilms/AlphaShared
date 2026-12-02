import XCTest
import AlphaSubAudio
@testable import AlphaSubWaveform

// Skips unless pointed at real multichannel material:
//
//     ALPHASUB_AUDIO_SAMPLE=/path/to/discrete.wav swift test --filter RealCinemaWaveform
final class RealCinemaWaveformTests: XCTestCase {

    func testAnalysesARealMultichannelMix() async throws {
        guard let path = ProcessInfo.processInfo.environment["ALPHASUB_AUDIO_SAMPLE"],
              FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("Set ALPHASUB_AUDIO_SAMPLE to a multichannel WAV to run this.")
        }
        let url = URL(fileURLWithPath: path)

        let info = try await PCMStreamReader.probe(url: url)
        let peaks = try await MultiChannelWaveformAnalyzer.analyze(url: url)

        let truePeaks = (0..<peaks.channelCount).map { peaks.truePeak(channel: $0) }
        print("""

        ── waveform, real media ────────────────────
        channels    \(peaks.channelCount)
        buckets     \(peaks.bucketCount) @ \(String(format: "%.1f", peaks.bucketsPerSecond))/s
        true peaks  \(truePeaks.map { String(format: "%.3f", $0) })
        ────────────────────────────────────────────
        """)

        XCTAssertEqual(peaks.channelCount, info.declaredChannelCount)
        XCTAssertEqual(peaks.duration, info.duration, accuracy: 0.05)
        XCTAssertGreaterThan(peaks.bucketCount, 0)
        XCTAssertTrue(truePeaks.contains { $0 > 0 }, "a real mix must not analyse as silence")

        // No assertion that the channels differ: a test or alignment package
        // legitimately has the same tone in all of them. Separation is pinned
        // by the synthetic tests, where the expected answer is known.

        // The envelope a view asks for must fill the width it asked for.
        XCTAssertEqual(peaks.envelope(channel: 0, count: 800).count, 800)
    }
}
