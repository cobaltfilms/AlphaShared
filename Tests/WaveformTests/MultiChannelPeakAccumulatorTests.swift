import XCTest
@testable import AlphaSubWaveform

final class MultiChannelPeakAccumulatorTests: XCTestCase {

    private func push(_ acc: inout MultiChannelPeakAccumulator,
                      frames: Int, channels: Int, value: (Int, Int) -> Float) {
        var buffer = [Float](repeating: 0, count: frames * channels)
        for f in 0..<frames { for c in 0..<channels { buffer[f * channels + c] = value(c, f) } }
        buffer.withUnsafeBufferPointer { acc.append($0, frames: frames, channels: channels) }
    }

    func testChannelsStaySeparateWhenFedInChunks() {
        var acc = MultiChannelPeakAccumulator(duration: 1.0, sampleRate: 48_000)
        let amps: [Float] = [0.125, 0.25, 0.5, 0.75, 1.0, 0.0625]
        // Ten chunks, as a pipe would deliver them.
        for _ in 0..<10 {
            push(&acc, frames: 4800, channels: 6) { c, _ in amps[c] }
        }
        let peaks = acc.finish()
        XCTAssertEqual(peaks.channelCount, 6)
        for c in 0..<6 {
            XCTAssertEqual(peaks.truePeak(channel: c), amps[c], accuracy: 0.001, "channel \(c)")
        }
    }

    func testChunkedFeedMatchesASingleLargeFeed() {
        // Chunk boundaries must not move where energy lands.
        func run(chunkFrames: Int) -> MultiChannelPeaks {
            var acc = MultiChannelPeakAccumulator(duration: 1.0, sampleRate: 48_000)
            var pushed = 0
            while pushed < 48_000 {
                let n = min(chunkFrames, 48_000 - pushed)
                let start = pushed
                push(&acc, frames: n, channels: 2) { _, f in
                    (start + f) < 24_000 ? 0.0 : 0.8
                }
                pushed += n
            }
            return acc.finish()
        }
        let a = run(chunkFrames: 48_000)
        let b = run(chunkFrames: 997)          // deliberately not a round number
        XCTAssertEqual(a.bucketCount, b.bucketCount)
        for i in 0..<a.bucketCount {
            XCTAssertEqual(a.peaks[0][i], b.peaks[0][i], accuracy: 0.001, "bucket \(i)")
        }
    }

    func testInt16FeedScalesToFullScaleAtOne() {
        var acc = MultiChannelPeakAccumulator(duration: 0.5, sampleRate: 48_000)
        let frames = 24_000
        var buffer = [Int16](repeating: 0, count: frames * 2)
        for f in 0..<frames {
            buffer[f * 2] = 16_384        // half scale
            buffer[f * 2 + 1] = 32_767    // full scale
        }
        buffer.withUnsafeBufferPointer { acc.append(int16: $0, frames: frames, channels: 2) }
        let peaks = acc.finish()
        XCTAssertEqual(peaks.truePeak(channel: 0), 0.5, accuracy: 0.001)
        XCTAssertEqual(peaks.truePeak(channel: 1), 1.0, accuracy: 0.001)
    }

    func testTransientLandsWhereItWasPushed() {
        var acc = MultiChannelPeakAccumulator(duration: 1.0, sampleRate: 48_000)
        push(&acc, frames: 48_000, channels: 1) { _, f in f < 24_000 ? 0 : 0.7 }
        let peaks = acc.finish()
        let n = peaks.bucketCount
        XCTAssertEqual(peaks.peaks[0][0..<(n / 4)].max() ?? 1, 0, accuracy: 0.001)
        XCTAssertEqual(peaks.peaks[0][(3 * n / 4)...].max() ?? 0, 0.7, accuracy: 0.01)
    }

    func testNothingPushedFinishesEmptyRatherThanTrapping() {
        let peaks = MultiChannelPeakAccumulator(duration: 10, sampleRate: 48_000).finish()
        XCTAssertTrue(peaks.isEmpty)
        XCTAssertEqual(peaks.channelCount, 0)
        XCTAssertTrue(peaks.envelope(channel: 0, count: 10).isEmpty)
    }

    func testAWiderLaterChunkClampsRatherThanRestartingTheAnalysis() {
        // A mid-stream channel-count change must not zero what came before.
        var acc = MultiChannelPeakAccumulator(duration: 1.0, sampleRate: 48_000)
        push(&acc, frames: 24_000, channels: 2) { _, _ in 0.5 }
        push(&acc, frames: 24_000, channels: 4) { _, _ in 0.25 }
        let peaks = acc.finish()
        XCTAssertEqual(peaks.channelCount, 2, "the first chunk decides the width")
        XCTAssertEqual(peaks.truePeak(channel: 0), 0.5, accuracy: 0.001,
                       "the earlier, louder half must survive")
    }

    func testBudgetStillCapsAVeryWideStream() {
        var acc = MultiChannelPeakAccumulator(duration: 3 * 3600, sampleRate: 48_000)
        push(&acc, frames: 1000, channels: 16) { _, _ in 0.5 }
        let peaks = acc.finish()
        XCTAssertLessThanOrEqual(peaks.bucketCount * 16, MultiChannelWaveformAnalyzer.bucketBudget)
        XCTAssertLessThan(peaks.bucketsPerSecond, MultiChannelWaveformAnalyzer.defaultBucketsPerSecond)
    }
}
