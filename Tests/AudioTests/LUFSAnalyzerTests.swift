import XCTest
import AVFoundation
@testable import AlphaSubAudio

final class KWeightingFilterTests: XCTestCase {

    // BS.1770 publishes exactly these, at 48 kHz. The design here is derived
    // from the analog prototype so it works at other rates too — this is the
    // check that the derivation lands back on the standard's own numbers.
    func testFortyEightKilohertzCoefficientsMatchTheStandard() {
        let shelf = KWeightingFilter.shelvingStage(sampleRate: 48_000)
        XCTAssertEqual(shelf.b0,  1.53512485958697, accuracy: 1e-12)
        XCTAssertEqual(shelf.b1, -2.69169618940638, accuracy: 1e-12)
        XCTAssertEqual(shelf.b2,  1.19839281085285, accuracy: 1e-12)
        XCTAssertEqual(shelf.a1, -1.69065929318241, accuracy: 1e-12)
        XCTAssertEqual(shelf.a2,  0.73248077421585, accuracy: 1e-12)

        let hp = KWeightingFilter.highPassStage(sampleRate: 48_000)
        XCTAssertEqual(hp.b0,  1.0, accuracy: 1e-12)
        XCTAssertEqual(hp.b1, -2.0, accuracy: 1e-12)
        XCTAssertEqual(hp.b2,  1.0, accuracy: 1e-12)
        XCTAssertEqual(hp.a1, -1.99004745483398, accuracy: 1e-11)
        XCTAssertEqual(hp.a2,  0.99007225036621, accuracy: 1e-11)
    }

    func testOneKilohertzGainIsExactlyTheFormulasOffset() {
        // +0.691 dB here is why the loudness formula subtracts 0.691. If this
        // drifts, every LUFS number drifts with it and nothing else notices.
        let gain = KWeightingFilter.magnitude(atHz: 1000, sampleRate: 48_000)
        XCTAssertEqual(20 * log10(gain), -LUFSAnalyzer.offset, accuracy: 0.01)
    }

    func testShelfLiftsTheTopAndHighPassCutsTheBottom() {
        let low = 20 * log10(KWeightingFilter.magnitude(atHz: 20, sampleRate: 48_000))
        let mid = 20 * log10(KWeightingFilter.magnitude(atHz: 1000, sampleRate: 48_000))
        let high = 20 * log10(KWeightingFilter.magnitude(atHz: 10_000, sampleRate: 48_000))
        XCTAssertLessThan(low, -10, "sub-bass must be cut hard")
        XCTAssertEqual(mid, 0.691, accuracy: 0.05)
        XCTAssertGreaterThan(high, 3.0, "the shelf must lift the top by ~4 dB")
    }

    func testDesignHoldsAtOtherSampleRates() {
        // The reason the prototype is implemented instead of the table pasted.
        for rate in [44_100.0, 96_000.0] {
            let gain = KWeightingFilter.magnitude(atHz: 1000, sampleRate: rate)
            XCTAssertEqual(20 * log10(gain), 0.691, accuracy: 0.05, "at \(rate) Hz")
        }
    }
}

final class LUFSAnalyzerTests: XCTestCase {

    private var scratch: URL!
    private let sampleRate = 48_000.0

    override func setUpWithError() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("lufs-\(UUID().uuidString)", isDirectory: true)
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

    private func sine(hz: Double, dBFS: Double) -> (Int) -> Float {
        let amplitude = Float(pow(10, dBFS / 20) * 2.0.squareRoot())
        return { f in amplitude * sinf(2 * .pi * Float(hz) * Float(f) / 48_000) }
    }

    // MARK: - Absolute calibration

    func testMonoOneKilohertzToneReadsItsOwnLevel() async throws {
        // BS.1770's own calibration statement: a 1 kHz sine at −20 dBFS in one
        // front channel is −20 LKFS. This is the test that the K-weighting gain
        // and the −0.691 offset actually cancel.
        let tone = sine(hz: 1000, dBFS: -20)
        let url = try writeWAV(channels: 1, seconds: 3) { _, f in tone(f) }
        let result = try await LUFSAnalyzer.integratedLoudness(url: url)
        XCTAssertEqual(result.integrated, -20.0, accuracy: 0.1)
    }

    func testRaisingTheInputSixDecibelsRaisesLoudnessSixUnits() async throws {
        let a = sine(hz: 1000, dBFS: -20), b = sine(hz: 1000, dBFS: -14)
        let quiet = try writeWAV(channels: 1, seconds: 2, name: "q.wav") { _, f in a(f) }
        let loud = try writeWAV(channels: 1, seconds: 2, name: "l.wav") { _, f in b(f) }
        let qi = try await LUFSAnalyzer.integratedLoudness(url: quiet).integrated
        let li = try await LUFSAnalyzer.integratedLoudness(url: loud).integrated
        XCTAssertEqual(li - qi, 6.0, accuracy: 0.1)
    }

    func testTwoEqualFrontChannelsAddThreeUnits() async throws {
        let tone = sine(hz: 1000, dBFS: -20)
        let url = try writeWAV(channels: 2, seconds: 3) { _, f in tone(f) }
        let result = try await LUFSAnalyzer.integratedLoudness(url: url)
        XCTAssertEqual(result.integrated, -16.99, accuracy: 0.1)
    }

    // MARK: - Channel weighting

    func testLFEIsExcludedFromTheProgrammeMeasurement() async throws {
        let tone = sine(hz: 1000, dBFS: -20)
        // Left alone.
        let a = try writeWAV(channels: 6, seconds: 3, name: "a.wav") { c, f in c == 0 ? tone(f) : 0 }
        // Left plus a loud LFE. The standard excludes LFE, so this must not move.
        let b = try writeWAV(channels: 6, seconds: 3, name: "b.wav") { c, f in
            c == 0 ? tone(f) : (c == 3 ? sine(hz: 60, dBFS: -6)(f) : 0)
        }
        let ai = try await LUFSAnalyzer.integratedLoudness(url: a).integrated
        let bi = try await LUFSAnalyzer.integratedLoudness(url: b).integrated
        XCTAssertEqual(ai, -20.0, accuracy: 0.15)
        XCTAssertEqual(bi, ai, accuracy: 0.05, "a loud LFE must not change programme loudness")
    }

    func testSurroundChannelsCarryTheirOnePointFiveDecibelWeighting() async throws {
        let tone = sine(hz: 1000, dBFS: -20)
        // Ls only (index 4): weight 1.41 ⇒ +1.49 LU over the same tone in L.
        let url = try writeWAV(channels: 6, seconds: 3) { c, f in c == 4 ? tone(f) : 0 }
        let result = try await LUFSAnalyzer.integratedLoudness(url: url)
        XCTAssertEqual(result.integrated, -20.0 + 1.4923, accuracy: 0.15)
    }

    func testAccessibilityChannelsDoNotCountTowardsTheFilmsLoudness() {
        // DCP slots 9+ are HI, VI-N and sync — not the mix.
        let weights = LUFSAnalyzer.dcpChannelWeights(channelCount: 16)
        XCTAssertEqual(weights[0], 1.0)
        XCTAssertEqual(weights[3], 0.0, "LFE")
        XCTAssertEqual(weights[4], 1.41, "Ls")
        for index in 8..<16 {
            XCTAssertEqual(weights[index], 0.0, "channel \(index + 1) is not programme")
        }
    }

    // MARK: - Gating

    // A note on the expected values below.
    //
    // Gating cannot recover the tone level EXACTLY, and expecting it to is a
    // misreading of the standard rather than a bug. Blocks are 400 ms and step
    // by 100 ms, so three of them straddle the boundary between programme and
    // silence and are only fractionally filled. They survive the gate — they
    // are far above it — and they pull the mean down a little.
    //
    // With 10 s of tone the arithmetic is: 97 full blocks plus three at 0.75,
    // 0.5 and 0.25 fill, so the mean weighted power is 98.5/100 of the tone's,
    // i.e. 0.066 dB low. Hence −20.07, not −20.00. Shorten the tone to one
    // second and the same effect is 0.7 dB, which is what makes it look like a
    // calibration error when it is nothing of the kind.

    func testDigitalSilenceIsGatedOutRatherThanAveragedIn() async throws {
        // Ten seconds of programme in forty. Without the absolute gate the
        // thirty seconds of silence would drag this down by about 6 dB.
        let tone = sine(hz: 1000, dBFS: -20)
        let url = try writeWAV(channels: 1, seconds: 40) { _, f in
            f < Int(10 * 48_000) ? tone(f) : 0
        }
        let result = try await LUFSAnalyzer.integratedLoudness(url: url)
        XCTAssertEqual(result.integrated, -20.07, accuracy: 0.15)
    }

    func testQuietPassagesFallBelowTheRelativeGate() async throws {
        // −45 dBFS is well above the −70 absolute gate, so only the RELATIVE
        // gate can exclude it: it sits more than 10 LU below the programme.
        // Ungated, thirty seconds of it would read about −26.
        let loud = sine(hz: 1000, dBFS: -20), quiet = sine(hz: 1000, dBFS: -45)
        let url = try writeWAV(channels: 1, seconds: 40) { _, f in
            f < Int(10 * 48_000) ? loud(f) : quiet(f)
        }
        let result = try await LUFSAnalyzer.integratedLoudness(url: url)
        XCTAssertEqual(result.integrated, -20.07, accuracy: 0.15)
    }

    // MARK: - Peaks

    func testSamplePeakIsReportedPerChannel() async throws {
        let url = try writeWAV(channels: 2, seconds: 1) { c, _ in c == 0 ? 0.5 : 0.25 }
        let result = try await LUFSAnalyzer.integratedLoudness(url: url)
        XCTAssertEqual(result.samplePeakDBFS[0], -6.02, accuracy: 0.05)
        XCTAssertEqual(result.samplePeakDBFS[1], -12.04, accuracy: 0.05)
    }

    func testAudioShorterThanOneBlockIsRefusedRatherThanGuessed() async throws {
        // 400 ms is the shortest thing the standard measures over.
        let url = try writeWAV(channels: 1, seconds: 0.2) { _, f in sine(hz: 1000, dBFS: -20)(f) }
        do {
            _ = try await LUFSAnalyzer.integratedLoudness(url: url)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? LUFSAnalyzer.Failure, .tooShort)
        }
    }
}
