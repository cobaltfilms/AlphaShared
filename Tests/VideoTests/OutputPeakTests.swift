import XCTest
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
}
