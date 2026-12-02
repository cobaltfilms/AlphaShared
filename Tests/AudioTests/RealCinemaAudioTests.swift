import XCTest
@testable import AlphaSubAudio

// Real cinema audio is in no repository, so these skip unless pointed at a
// file. Synthetic tones prove the arithmetic; only real material proves the
// thing survives a 5.1 mix with a near-silent LFE and content in the surrounds.
//
//     ALPHASUB_AUDIO_SAMPLE=/path/to/discrete.wav swift test --filter RealCinemaAudio
final class RealCinemaAudioTests: XCTestCase {

    private func sampleURL() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["ALPHASUB_AUDIO_SAMPLE"],
              FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("Set ALPHASUB_AUDIO_SAMPLE to a multichannel WAV to run this.")
        }
        return URL(fileURLWithPath: path)
    }

    func testMeasuresARealMultichannelMix() async throws {
        let url = try sampleURL()

        let info = try await PCMStreamReader.probe(url: url)
        let leq = try await LoudnessAnalyzer.leqM(
            url: url, excludedChannels: [LoudnessAnalyzer.dcpLFEChannelIndex])
        let lufs = try await LUFSAnalyzer.integratedLoudness(url: url)

        print("""

        ── real media ──────────────────────────────
        channels        \(info.declaredChannelCount)
        rate            \(info.sampleRate) Hz
        duration        \(String(format: "%.2f", info.duration)) s
        Leq(m) combined \(String(format: "%.2f", leq.combined)) dB   (LFE excluded)
        Leq(m) per ch   \(leq.perChannel.map { String(format: "%.1f", $0) })
        LUFS integrated \(String(format: "%.2f", lufs.integrated))
        sample peak     \(lufs.samplePeakDBFS.map { String(format: "%.1f", $0) })
        ────────────────────────────────────────────
        """)

        XCTAssertGreaterThan(info.declaredChannelCount, 2, "expected a multichannel file")
        XCTAssertEqual(leq.perChannel.count, info.declaredChannelCount)

        // Deliberately NOT asserting that the channels differ. An alignment
        // or test package legitimately carries the same tone in every channel
        // — the first sample this ran against was six bit-identical channels
        // at exactly −20 dBFS, and an assertion that "a real mix varies" fails
        // on perfectly good input. What this file proves is that the pipeline
        // survives real media at all; the synthetic tests are where
        // per-channel separation is pinned, because there the answer is known.

        // Sane cinema range rather than a captured value: this must fail on a
        // calibration slip without pinning someone else's mix.
        XCTAssertTrue((40...110).contains(leq.combined), "Leq(m) \(leq.combined) is not plausible")
        XCTAssertTrue((-60...0).contains(lufs.integrated), "LUFS \(lufs.integrated) is not plausible")
    }
}
