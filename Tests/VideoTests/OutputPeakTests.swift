import XCTest
import AudioToolbox
import CoreMedia
@testable import AlphaSubVideo
import AlphaSubCore

/// The output meters read what the routed output hands the interface: after
/// the routing matrix, any solo in it, and the monitor trim. The source
/// meters read the programme before any of that.
final class OutputPeakTests: XCTestCase {

    private func peaks(of interleaved: [Float], channels: Int, starting: [Float]? = nil) -> [Float] {
        var result = starting ?? [Float](repeating: 0, count: channels)
        interleaved.withUnsafeBufferPointer { s in
            result.withUnsafeMutableBufferPointer { p in
                MultichannelMonitorOutput.accumulatePeaks(of: s.baseAddress!, channels: channels,
                                                          frames: interleaved.count / channels,
                                                          into: p.baseAddress!)
            }
        }
        return result
    }

    func testTakesTheLargestAbsoluteSampleOfEachChannel() {
        XCTAssertEqual(peaks(of: [0.1, -0.5, -0.3, 0.2, 0.25, 0], channels: 2), [0.3, 0.5])
    }

    func testAccumulatesAcrossBuffersUntilTaken() {
        let first = peaks(of: [0.9, 0.1], channels: 2)
        XCTAssertEqual(peaks(of: [0.2, 0.4], channels: 2, starting: first), [0.9, 0.4],
                       "a transient between two display ticks is kept, not overwritten")
    }

    /// Source and output meters for a known routing: a 5.1 frame folded to
    /// stereo, trimmed by −6 dB.
    func testSourceAndOutputMetersOfAKnownRouting() {
        var fold = AudioRoutingMatrix(outputs: 2, sources: 6)
        fold.setGain(1, output: 0, source: 0)
        fold.setGain(1, output: 1, source: 1)
        fold.setGainDB(-3, output: 0, source: 2)
        fold.setGainDB(-3, output: 1, source: 2)
        // L R C LFE Ls Rs, two frames.
        let source: [Float] = [0.5, 0, 0.5, 0.9, 0, 0,
                               0, -0.25, 0, 0, 0, 0]
        let trim = Float(pow(10, -6.0 / 20))
        var out = [Float](repeating: 0, count: 4)
        source.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { d in
                fold.apply(source: s.baseAddress!, sourceChannels: 6, frameCount: 2,
                           into: d.baseAddress!, masterGain: trim)
            }
        }
        let sourcePeaks = peaks(of: source, channels: 6)
        let outputPeaks = peaks(of: out, channels: 2)
        XCTAssertEqual(sourcePeaks, [0.5, 0.25, 0.5, 0.9, 0, 0], "the source meters see every channel, LFE included")
        XCTAssertEqual(outputPeaks[0], (0.5 + 0.5 * 0.708) * trim, accuracy: 0.002)
        XCTAssertEqual(outputPeaks[1], 0.5 * 0.708 * trim, accuracy: 0.002,
                       "frame 1 wins: C at −3 dB, over R's quarter scale in frame 2")

        // Soloing the centre changes the output meters, never the source's.
        let soloed = fold.soloing([2])
        source.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { d in
                soloed.apply(source: s.baseAddress!, sourceChannels: 6, frameCount: 2,
                             into: d.baseAddress!, masterGain: trim)
            }
        }
        let soloedOutput = peaks(of: out, channels: 2)
        XCTAssertEqual(soloedOutput[0], 0.5 * 0.708 * trim, accuracy: 0.002)
        XCTAssertEqual(soloedOutput[1], 0.5 * 0.708 * trim, accuracy: 0.002)
        XCTAssertEqual(peaks(of: source, channels: 6), sourcePeaks)
    }

    // MARK: Through the render callback

    /// An offline output, its clock running at normal speed from zero, fed a
    /// known 5.1 programme: what one render hands the "interface" is metered,
    /// taken once, and gone after.
    func testTakeOutputPeaksReadsWhatARenderHandedTheInterface() throws {
        var fold = AudioRoutingMatrix(outputs: 2, sources: 6)
        fold.setGain(1, output: 0, source: 0)
        fold.setGain(1, output: 1, source: 1)
        fold.setGainDB(-3, output: 0, source: 2)
        fold.setGainDB(-3, output: 1, source: 2)
        let output = MultichannelMonitorOutput.offline(outputs: 2, matrix: fold)
        output.setMasterGainDB(-6)

        var taken: [Float] = []
        XCTAssertFalse(output.takeOutputPeaks(into: &taken), "nothing rendered yet")
        XCTAssertEqual(taken, [0, 0])

        let timebase = try runningTimebase()
        output.setTimebase(timebase)
        // One second of L 0.5, R 0.25, C 0.5, LFE 0.9.
        let frame: [Float] = [0.5, 0.25, 0.5, 0.9, 0, 0]
        let programme = [[Float]](repeating: frame, count: 48_000).flatMap { $0 }
        programme.withUnsafeBufferPointer { p in
            XCTAssertTrue(output.accept(p.baseAddress!, channels: 6, frames: 48_000,
                                        startSample: 0, sampleRate: 48_000))
        }
        let rendered = render(output, frames: 512, width: 2)
        XCTAssertGreaterThan(rendered.map(abs).max() ?? 0, 0, "the render read the programme")

        XCTAssertTrue(output.takeOutputPeaks(into: &taken))
        let trim = Float(pow(10, -6.0 / 20)), c = Float(pow(10, -3.0 / 20))
        XCTAssertEqual(taken[0], (0.5 + 0.5 * c) * trim, accuracy: 0.001)
        XCTAssertEqual(taken[1], (0.25 + 0.5 * c) * trim, accuracy: 0.001)
        XCTAssertEqual(taken[0], rendered.enumerated().filter { $0.offset % 2 == 0 }.map { abs($0.element) }.max()!,
                       accuracy: 0.0001, "exactly the largest sample of the buffer the unit was given")

        XCTAssertFalse(output.takeOutputPeaks(into: &taken), "taken once")
        XCTAssertEqual(taken, [0, 0])

        // A solo handed over as a routing is what the next render meters.
        output.setMatrix(fold.soloing([3], auditioningUnrouted: true))
        XCTAssertEqual(output.currentMatrix.heardSources, [3])
        _ = render(output, frames: 512, width: 2)
        XCTAssertTrue(output.takeOutputPeaks(into: &taken))
        XCTAssertEqual(taken[0], 0.9 * c * trim, accuracy: 0.001, "the auditioned LFE, −3 dB on both sides, trimmed")
        XCTAssertEqual(taken[1], 0.9 * c * trim, accuracy: 0.001)

        // Muted: the unit is handed silence, and the meters say nothing was played.
        output.isMuted = true
        _ = render(output, frames: 512, width: 2)
        XCTAssertFalse(output.takeOutputPeaks(into: &taken))
    }

    private func runningTimebase() throws -> CMTimebase {
        var timebase: CMTimebase?
        let status = CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault,
                                                     sourceClock: CMClockGetHostTimeClock(),
                                                     timebaseOut: &timebase)
        guard status == noErr, let timebase else { throw XCTSkip("no timebase (\(status))") }
        CMTimebaseSetTime(timebase, time: CMTime(value: 1, timescale: 10))
        CMTimebaseSetRate(timebase, rate: 1)
        return timebase
    }

    /// One callback as the HAL makes it, `width` interleaved channels.
    private func render(_ output: MultichannelMonitorOutput, frames: Int, width: Int) -> [Float] {
        var samples = [Float](repeating: .nan, count: frames * width)
        samples.withUnsafeMutableBufferPointer { s in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: UInt32(width), mDataByteSize: UInt32(frames * width * 4),
                mData: UnsafeMutableRawPointer(s.baseAddress!)))
            var stamp = AudioTimeStamp()
            stamp.mHostTime = mach_absolute_time()
            stamp.mFlags = .hostTimeValid
            output.render(timeStamp: stamp, frames: frames, into: &list)
        }
        return samples
    }
}
