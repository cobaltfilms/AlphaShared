import XCTest
import AVFoundation
@testable import AlphaSubAudio

// These check absolute dB values, not just "a number came back". Every
// expectation is derived from the calibration rather than from a previous run
// of this code, so the suite fails if the calibration silently moves.
//
//   0 dBFS RMS ⇒ 105 dB SPL   (from −20 dBFS pink ⇒ 85 dB SPL)
//   a sine of amplitude A has mean square A²/2
//   BS.468 is 0 dB at 1 kHz, +12.2 dB at 6.3 kHz, −29.9 dB at 31.5 Hz

final class LoudnessAnalyzerTests: XCTestCase {

    private var scratch: URL!
    private let sampleRate = 48_000.0

    override func setUpWithError() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("loudness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func writeWAV(channels: Int, seconds: Double, name: String = "t.wav",
                          sample: (Int, Int) -> Float) throws -> URL {
        let url = scratch.appendingPathComponent(name)
        let tag: AudioChannelLayoutTag
        switch channels {
        case 1: tag = kAudioChannelLayoutTag_Mono
        case 2: tag = kAudioChannelLayoutTag_Stereo
        case 6: tag = kAudioChannelLayoutTag_MPEG_5_1_A
        default: tag = kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(channels)
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate,
                                   channelLayout: AVAudioChannelLayout(layoutTag: tag)!)
        let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let total = AVAudioFrameCount(seconds * sampleRate)
        var written: AVAudioFrameCount = 0
        while written < total {
            let n = min(AVAudioFrameCount(8192), total - written)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n)!
            buffer.frameLength = n
            for c in 0..<channels {
                let ptr = buffer.floatChannelData![c]
                for f in 0..<Int(n) { ptr[f] = sample(c, Int(written) + f) }
            }
            try file.write(from: buffer)
            written += n
        }
        return url
    }

    /// A sine at the given RMS level in dBFS.
    private func sine(hz: Double, dBFS: Double) -> (Int, Int) -> Float {
        let rms = pow(10, dBFS / 20)
        let amplitude = Float(rms * 2.0.squareRoot())
        return { _, f in amplitude * sinf(2 * .pi * Float(hz) * Float(f) / Float(48_000)) }
    }

    // MARK: - Absolute calibration

    func testReferenceLevelToneMeasuresEightyFive() async throws {
        // −20 dBFS RMS at 1 kHz is the alignment signal. It must read 85.0.
        let url = try writeWAV(channels: 1, seconds: 3, sample: sine(hz: 1000, dBFS: -20))
        let result = try await LoudnessAnalyzer.leqM(url: url)
        XCTAssertEqual(result.perChannel[0], 85.0, accuracy: 0.2)
        XCTAssertEqual(result.combined, 85.0, accuracy: 0.2)
    }

    func testFullScaleSineMeasuresOneHundredAndTwo() async throws {
        // Amplitude 1.0 ⇒ mean square 0.5 ⇒ −3.01 dBFS ⇒ 101.99 dB.
        let url = try writeWAV(channels: 1, seconds: 3) { _, f in
            sinf(2 * .pi * 1000 * Float(f) / 48_000)
        }
        let result = try await LoudnessAnalyzer.leqM(url: url)
        XCTAssertEqual(result.perChannel[0], 101.99, accuracy: 0.2)
    }

    func testHalvingTheAmplitudeDropsTheLevelSixDecibels() async throws {
        let loud = try writeWAV(channels: 1, seconds: 2, name: "loud.wav", sample: sine(hz: 1000, dBFS: -20))
        let quiet = try writeWAV(channels: 1, seconds: 2, name: "quiet.wav", sample: sine(hz: 1000, dBFS: -26))
        let a = try await LoudnessAnalyzer.leqM(url: loud).perChannel[0]
        let b = try await LoudnessAnalyzer.leqM(url: quiet).perChannel[0]
        XCTAssertEqual(a - b, 6.0, accuracy: 0.15)
    }

    // MARK: - The weighting is actually applied

    func testSixPointThreeKilohertzReadsTwelveDecibelsHotterThanOneKilohertz() async throws {
        // Same electrical level, different perceived level — this is the whole
        // reason Leq(m) is not a flat RMS.
        let url = try writeWAV(channels: 1, seconds: 3, sample: sine(hz: 6300, dBFS: -20))
        let result = try await LoudnessAnalyzer.leqM(url: url)
        XCTAssertEqual(result.perChannel[0], 85.0 + 12.2, accuracy: 0.4)
    }

    func testDeepBassIsHeavilyDiscounted() async throws {
        // 31.5 Hz sits low on a steep part of the curve, and a 12 Hz FFT bin
        // smears it, so the tolerance is wider here than in the midband.
        let url = try writeWAV(channels: 1, seconds: 4, sample: sine(hz: 31.5, dBFS: -20))
        let result = try await LoudnessAnalyzer.leqM(url: url)
        XCTAssertEqual(result.perChannel[0], 85.0 - 29.9, accuracy: 1.5)
    }

    // MARK: - Channel handling

    func testChannelsAddAsPowerNotAsAnAverageOfDecibels() async throws {
        // Two identical channels are 3.01 dB louder than one, not equal to one
        // and not the mean of the two.
        let url = try writeWAV(channels: 2, seconds: 3, sample: sine(hz: 1000, dBFS: -20))
        let result = try await LoudnessAnalyzer.leqM(url: url)
        XCTAssertEqual(result.perChannel[0], 85.0, accuracy: 0.2)
        XCTAssertEqual(result.perChannel[1], 85.0, accuracy: 0.2)
        XCTAssertEqual(result.combined, 88.01, accuracy: 0.2)
    }

    func testExcludedChannelIsStillReportedButDoesNotRaiseTheCombinedFigure() async throws {
        let url = try writeWAV(channels: 2, seconds: 3, sample: sine(hz: 1000, dBFS: -20))
        let result = try await LoudnessAnalyzer.leqM(url: url, excludedChannels: [1])
        XCTAssertEqual(result.includedChannels, [0])
        XCTAssertEqual(result.combined, 85.0, accuracy: 0.2, "the excluded channel must not contribute")
        XCTAssertEqual(result.perChannel[1], 85.0, accuracy: 0.2, "but it must still be measured")
    }

    func testEachChannelIsMeasuredOnItsOwnSignal() async throws {
        // Channel 0 at the reference level, channel 1 six dB below it.
        let a = sine(hz: 1000, dBFS: -20)
        let b = sine(hz: 1000, dBFS: -26)
        let url = try writeWAV(channels: 2, seconds: 3) { c, f in c == 0 ? a(c, f) : b(c, f) }
        let result = try await LoudnessAnalyzer.leqM(url: url)
        XCTAssertEqual(result.perChannel[0] - result.perChannel[1], 6.0, accuracy: 0.2)
    }

    func testSilenceDoesNotProduceANumberThatLooksLikeALevel() async throws {
        let url = try writeWAV(channels: 1, seconds: 2) { _, _ in 0 }
        let result = try await LoudnessAnalyzer.leqM(url: url)
        XCTAssertTrue(result.perChannel[0] < 0 || result.perChannel[0] == -.infinity,
                      "digital silence must not read as a plausible SPL, got \(result.perChannel[0])")
    }

    func testResultCarriesTheDurationAndChannelCount() async throws {
        let url = try writeWAV(channels: 6, seconds: 2, sample: sine(hz: 1000, dBFS: -20))
        let result = try await LoudnessAnalyzer.leqM(url: url,
                                                     excludedChannels: [LoudnessAnalyzer.dcpLFEChannelIndex])
        XCTAssertEqual(result.channelCount, 6)
        XCTAssertEqual(result.duration, 2.0, accuracy: 0.05)
        XCTAssertEqual(result.includedChannels, [0, 1, 2, 4, 5], "LFE is index 3")
    }
}
