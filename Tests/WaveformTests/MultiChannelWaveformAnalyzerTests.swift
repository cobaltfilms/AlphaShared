import XCTest
import AVFoundation
import AlphaSubAudio
@testable import AlphaSubWaveform

// Multichannel cinema audio is in no repository, so these tests synthesise
// their own: a WAV whose every channel carries a known, DIFFERENT signal. That
// is the point — a bug that reads one channel and reports it as all of them
// passes any fixture where the channels happen to be similar.

final class MultiChannelWaveformAnalyzerTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mcwave-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    /// Writes a float WAV where channel `c` is filled by `sample(c, frameIndex)`.
    private func writeWAV(channels: Int,
                          seconds: Double,
                          sampleRate: Double = 48_000,
                          name: String = "test.wav",
                          sample: (Int, Int) -> Float) throws -> URL {
        let url = scratch.appendingPathComponent(name)
        let layout = AVAudioChannelLayout(layoutTag: layoutTag(for: channels))!
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate,
                                   channelLayout: layout)
        let file = try AVAudioFile(forWriting: url,
                                   settings: format.settings,
                                   commonFormat: .pcmFormatFloat32,
                                   interleaved: false)

        let total = AVAudioFrameCount(seconds * sampleRate)
        let chunk: AVAudioFrameCount = 4096
        var written: AVAudioFrameCount = 0
        while written < total {
            let n = min(chunk, total - written)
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

    private func layoutTag(for channels: Int) -> AudioChannelLayoutTag {
        switch channels {
        case 1: return kAudioChannelLayoutTag_Mono
        case 2: return kAudioChannelLayoutTag_Stereo
        case 6: return kAudioChannelLayoutTag_MPEG_5_1_A
        case 8: return kAudioChannelLayoutTag_MPEG_7_1_A
        default: return kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(channels)
        }
    }

    // MARK: - The regression this whole type exists for

    func testEachChannelIsMeasuredSeparately() async throws {
        // Channel c is a DC level of (c+1)/8. Distinct, exact, and trivially
        // checkable — if anything reads channel 0 and fans it out, every
        // channel reports 0.125 and this fails.
        let amps: [Float] = (0..<8).map { Float($0 + 1) / 8.0 }
        let url = try writeWAV(channels: 8, seconds: 1.0) { c, _ in amps[c] }

        let result = try await MultiChannelWaveformAnalyzer.analyze(url: url)

        XCTAssertEqual(result.channelCount, 8)
        for c in 0..<8 {
            XCTAssertEqual(result.truePeak(channel: c), amps[c], accuracy: 0.001,
                           "channel \(c) should peak at \(amps[c])")
        }
    }

    func testSilentChannelStaysSilentBesideALoudOne() async throws {
        // The LFE-is-empty case from the screenshots: one loud channel must not
        // bleed into a silent neighbour.
        let url = try writeWAV(channels: 4, seconds: 0.5) { c, _ in c == 1 ? 0.9 : 0.0 }
        let result = try await MultiChannelWaveformAnalyzer.analyze(url: url)

        XCTAssertEqual(result.truePeak(channel: 0), 0.0, accuracy: 0.0001)
        XCTAssertEqual(result.truePeak(channel: 1), 0.9, accuracy: 0.001)
        XCTAssertEqual(result.truePeak(channel: 2), 0.0, accuracy: 0.0001)
        XCTAssertEqual(result.truePeak(channel: 3), 0.0, accuracy: 0.0001)
    }

    // MARK: - Measurement correctness

    func testRMSOfASineIsAmplitudeOverRootTwo() async throws {
        let amplitude: Float = 0.8
        let sr = 48_000.0
        let url = try writeWAV(channels: 2, seconds: 1.0, sampleRate: sr) { _, f in
            amplitude * sinf(2 * .pi * 1000 * Float(f) / Float(sr))
        }
        let result = try await MultiChannelWaveformAnalyzer.analyze(url: url)

        XCTAssertEqual(result.truePeak(channel: 0), amplitude, accuracy: 0.01)

        // Mid-file bucket, away from the short final bucket.
        let mid = result.rms[0][result.bucketCount / 2]
        XCTAssertEqual(mid, amplitude / Float(2.0.squareRoot()), accuracy: 0.02)
    }

    func testPeakAboveFullScaleIsNotClamped() async throws {
        // Float source can exceed 1.0, and clamping would hide the overs that
        // a peak analysis is for.
        let url = try writeWAV(channels: 1, seconds: 0.3) { _, _ in 1.5 }
        let result = try await MultiChannelWaveformAnalyzer.analyze(url: url)
        XCTAssertEqual(result.truePeak(channel: 0), 1.5, accuracy: 0.01)
    }

    func testTransientLandsInTheRightHalfOfTheTimeline() async throws {
        // Guards the bucket index arithmetic: silence for the first half, tone
        // for the second.
        let sr = 48_000.0
        let half = Int(sr * 0.5)
        let url = try writeWAV(channels: 1, seconds: 1.0, sampleRate: sr) { _, f in
            f < half ? 0.0 : 0.7
        }
        let result = try await MultiChannelWaveformAnalyzer.analyze(url: url)

        let n = result.bucketCount
        let firstQuarter = result.peaks[0][0..<(n / 4)].max() ?? 1
        let lastQuarter = result.peaks[0][(3 * n / 4)...].max() ?? 0
        XCTAssertEqual(firstQuarter, 0.0, accuracy: 0.001, "first half must stay silent")
        XCTAssertEqual(lastQuarter, 0.7, accuracy: 0.01, "second half must carry the tone")
    }

    // MARK: - The memory budget

    func testBucketBudgetScalesResolutionDownRatherThanAllocating() async throws {
        // Not by analysing a three-hour file — by checking the arithmetic the
        // allocation uses. A 3h 16-channel package at the default 120/sec
        // wants 1.3M buckets per channel; the budget must cut that.
        let duration = 3.0 * 3600
        let channels = 16
        let requested = Int(duration * MultiChannelWaveformAnalyzer.defaultBucketsPerSecond)
        let capped = min(requested, MultiChannelWaveformAnalyzer.bucketBudget / channels)

        XCTAssertLessThan(capped, requested, "the budget must actually bite here")
        XCTAssertLessThanOrEqual(capped * channels, MultiChannelWaveformAnalyzer.bucketBudget)
    }

    func testShortFileKeepsTheRequestedResolution() async throws {
        let url = try writeWAV(channels: 2, seconds: 1.0) { _, _ in 0.5 }
        let result = try await MultiChannelWaveformAnalyzer.analyze(url: url)
        XCTAssertEqual(result.bucketsPerSecond,
                       MultiChannelWaveformAnalyzer.defaultBucketsPerSecond,
                       accuracy: 2.0)
    }

    // MARK: - Envelope resampling

    func testEnvelopeAlwaysReturnsExactlyTheRequestedCount() async throws {
        let url = try writeWAV(channels: 2, seconds: 1.0) { _, _ in 0.5 }
        let result = try await MultiChannelWaveformAnalyzer.analyze(url: url)

        for count in [1, 7, 100, 5000] {
            XCTAssertEqual(result.envelope(channel: 0, count: count).count, count,
                           "count \(count)")
        }
    }

    func testDownsamplingKeepsTransientsRatherThanAveragingThemAway() {
        // A single spike among zeros must survive being squeezed into 4 pixels.
        var channel = [Float](repeating: 0, count: 1000)
        channel[500] = 1.0
        let peaks = MultiChannelPeaks(channelCount: 1, sampleRate: 48_000, duration: 1,
                                      bucketsPerSecond: 1000,
                                      peaks: [channel], rms: [channel])

        let envelope = peaks.envelope(channel: 0, count: 4)
        XCTAssertEqual(envelope.max(), 1.0, "the spike must survive downsampling")

        // RMS averages instead, so the same spike is diluted — that difference
        // is what makes the two envelopes worth drawing together.
        let rms = peaks.rmsEnvelope(channel: 0, count: 4)
        XCTAssertLessThan(rms.max() ?? 1, 0.1)
    }

    func testEnvelopeRangeSelectsTheRequestedWindow() {
        let channel: [Float] = (0..<100).map { $0 < 50 ? 0.0 : 1.0 }
        let peaks = MultiChannelPeaks(channelCount: 1, sampleRate: 48_000, duration: 1,
                                      bucketsPerSecond: 100,
                                      peaks: [channel], rms: [channel])

        XCTAssertEqual(peaks.envelope(channel: 0, count: 10, startFraction: 0, endFraction: 0.5).max(), 0.0)
        XCTAssertEqual(peaks.envelope(channel: 0, count: 10, startFraction: 0.5, endFraction: 1.0).max(), 1.0)
    }

    func testOutOfRangeChannelReturnsEmptyRatherThanTrapping() {
        let peaks = MultiChannelPeaks(channelCount: 1, sampleRate: 48_000, duration: 1,
                                      bucketsPerSecond: 10,
                                      peaks: [[0.5]], rms: [[0.5]])
        XCTAssertTrue(peaks.envelope(channel: 9, count: 10).isEmpty)
        XCTAssertEqual(peaks.truePeak(channel: 9), 0)
    }

    // MARK: - Failure

    func testFileWithNoAudioTrackReportsItRatherThanReturningSilence() async throws {
        let url = scratch.appendingPathComponent("notaudio.wav")
        try Data("this is not a wav".utf8).write(to: url)

        do {
            _ = try await MultiChannelWaveformAnalyzer.analyze(url: url)
            XCTFail("expected a failure")
        } catch {
            // Any of the failure cases is acceptable; silently succeeding is not.
            XCTAssertTrue(error is PCMStreamReader.Failure, "got \(error)")
        }
    }
}

final class MultiChannelPeakSamplingTests: XCTestCase {

    /// Channel 0 rises in four steps; channel 1 is silent.
    private func fixture() -> MultiChannelPeaks {
        let a: [Float] = Array(repeating: 0.1, count: 25)
            + Array(repeating: 0.4, count: 25)
            + Array(repeating: 0.9, count: 25)
            + Array(repeating: 0.2, count: 25)
        return MultiChannelPeaks(channelCount: 2, sampleRate: 48_000, duration: 1,
                                 bucketsPerSecond: 100,
                                 peaks: [a, [Float](repeating: 0, count: 100)],
                                 rms: [a, [Float](repeating: 0, count: 100)])
    }

    func testWindowReturnsThePeakOfEveryChannel() {
        let values = fixture().peakValues(from: 0.5, to: 0.75)
        XCTAssertEqual(values.count, 2)
        XCTAssertEqual(values[0], 0.9, accuracy: 0.001)
        XCTAssertEqual(values[1], 0.0, accuracy: 0.001, "a silent channel must read silent")
    }

    func testWindowTakesTheMaxRatherThanTheEndpoint() {
        // A meter stepping over the loud quarter must SEE it, not sample past
        // it and report the quiet value it landed on.
        let values = fixture().peakValues(from: 0.5, to: 1.0)
        XCTAssertEqual(values[0], 0.9, accuracy: 0.001)
    }

    func testReversedWindowIsTreatedAsAWindow() {
        // Scrubbing backwards hands the window over in the other order.
        XCTAssertEqual(fixture().peakValues(from: 0.75, to: 0.5)[0], 0.9, accuracy: 0.001)
    }

    func testZeroWidthWindowStillReadsTheBucketItLandsOn() {
        // A paused transport asks for from == to on every tick.
        XCTAssertEqual(fixture().peakValues(from: 0.6, to: 0.6)[0], 0.9, accuracy: 0.001)
    }

    func testOutOfRangeFractionsAreClamped() {
        XCTAssertEqual(fixture().peakValues(from: -5, to: 0.2)[0], 0.1, accuracy: 0.001)
        XCTAssertEqual(fixture().peakValues(from: 0.9, to: 99)[0], 0.2, accuracy: 0.001)
    }

    func testEmptyAnalysisReturnsNothingRatherThanTrapping() {
        let empty = MultiChannelPeaks(channelCount: 0, sampleRate: 48_000, duration: 0,
                                      bucketsPerSecond: 0, peaks: [], rms: [])
        XCTAssertTrue(empty.peakValues(from: 0, to: 1).isEmpty)
    }
}
