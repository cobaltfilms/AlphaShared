import XCTest
@testable import AlphaSubVideo

// MARK: - Holding the Mac's audio back to meet an SDI picture
//
// The rig this exists for: sound leaves by a USB interface, picture leaves by
// the BlackMagic card. The card buffers and the projector processes, so the
// picture is late and the sound has to wait for it. The card's own audio trim
// is no use — it moves a stream nobody is listening to.

final class AudioDelayLineTests: XCTestCase {

    /// Runs `blocks` buffers of `frames` through the line and returns what came
    /// out of channel 0, so a delay can be read off as a shift.
    private func run(_ line: AudioDelayLine, input: [Float],
                     channels: Int, blockSize: Int) -> [Float] {
        var out: [Float] = []
        var index = 0
        while index < input.count {
            let n = min(blockSize, input.count - index)
            var planes = [[Float]](repeating: [], count: channels)
            for c in 0..<channels {
                planes[c] = Array(input[index..<(index + n)])
            }
            planes.withUnsafeMutableBufferPointer { outer in
                var pointers: [UnsafeMutablePointer<Float>] = []
                for c in 0..<channels {
                    pointers.append(outer[c].withUnsafeMutableBufferPointer { $0.baseAddress! })
                }
                line.process(pointers, frameCount: n, stride: 1)
            }
            out += planes[0]
            index += n
        }
        return out
    }

    func testZeroDelayLeavesTheAudioAlone() {
        let line = AudioDelayLine(channelCount: 2, sampleRate: 48_000)
        let input: [Float] = (0..<512).map { Float($0) }
        XCTAssertEqual(run(line, input: input, channels: 2, blockSize: 128), input)
    }

    /// An impulse in, the same impulse out N samples later.
    func testAnImpulseComesOutExactlyLate() {
        let line = AudioDelayLine(channelCount: 2, sampleRate: 48_000)
        line.delayFrames = 100
        var input = [Float](repeating: 0, count: 1024)
        input[0] = 1.0
        let out = run(line, input: input, channels: 2, blockSize: 256)
        XCTAssertEqual(out[100], 1.0, "the impulse lands 100 frames late")
        XCTAssertEqual(out[0], 0.0)
        XCTAssertEqual(out[99], 0.0)
        XCTAssertEqual(out[101], 0.0)
    }

    /// The delay must survive the buffer boundary: a naive implementation that
    /// resets its ring per callback works for a delay shorter than one buffer
    /// and silently fails for anything longer.
    func testTheDelayCarriesAcrossBufferBoundaries() {
        let line = AudioDelayLine(channelCount: 2, sampleRate: 48_000)
        line.delayFrames = 300           // longer than the 128-frame blocks
        var input = [Float](repeating: 0, count: 2048)
        input[10] = 1.0
        let out = run(line, input: input, channels: 2, blockSize: 128)
        XCTAssertEqual(out[310], 1.0)
    }

    /// Milliseconds are what the operator sets; 40 ms at 48 kHz is 1920 frames.
    func testMillisecondsConvertAtTheItemsSampleRate() {
        let line = AudioDelayLine(channelCount: 2, sampleRate: 48_000)
        line.delayMilliseconds = 40
        XCTAssertEqual(line.delayFrames, 1920)
        let at96k = AudioDelayLine(channelCount: 2, sampleRate: 96_000)
        at96k.delayMilliseconds = 40
        XCTAssertEqual(at96k.delayFrames, 3840)
    }

    /// A 5.1 room monitors six channels. Delaying only the two a stereo fold
    /// would produce is how the surrounds end up running early.
    func testEveryChannelIsDelayed() {
        let line = AudioDelayLine(channelCount: 6, sampleRate: 48_000)
        line.delayFrames = 64
        var planes = (0..<6).map { c in
            (0..<256).map { $0 == 0 ? Float(c + 1) : 0 }
        }
        planes.withUnsafeMutableBufferPointer { outer in
            var pointers: [UnsafeMutablePointer<Float>] = []
            for c in 0..<6 {
                pointers.append(outer[c].withUnsafeMutableBufferPointer { $0.baseAddress! })
            }
            line.process(pointers, frameCount: 256, stride: 1)
        }
        for c in 0..<6 {
            XCTAssertEqual(planes[c][64], Float(c + 1), "channel \(c) must be delayed too")
            XCTAssertEqual(planes[c][0], 0.0)
        }
    }

    /// The interleaved layout: one buffer, channels side by side. The pointers
    /// step by the channel count rather than by one.
    func testTheInterleavedLayoutIsDelayedToo() {
        let line = AudioDelayLine(channelCount: 2, sampleRate: 48_000)
        line.delayFrames = 32
        var buffer = [Float](repeating: 0, count: 256 * 2)
        buffer[0] = 1.0   // frame 0, channel 0
        buffer[1] = 2.0   // frame 0, channel 1
        buffer.withUnsafeMutableBufferPointer { raw in
            let base = raw.baseAddress!
            line.process([base, base + 1], frameCount: 256, stride: 2)
        }
        XCTAssertEqual(buffer[32 * 2], 1.0)
        XCTAssertEqual(buffer[32 * 2 + 1], 2.0)
        XCTAssertEqual(buffer[0], 0.0)
    }

    /// A seek must not play back a second of the previous position out of the
    /// ring — the operator jumped somewhere else on purpose.
    func testResetClearsWhatWasHeld() {
        let line = AudioDelayLine(channelCount: 1, sampleRate: 48_000)
        line.delayFrames = 100
        var input = [Float](repeating: 1.0, count: 128)
        input.withUnsafeMutableBufferPointer { line.process([$0.baseAddress!], frameCount: 128, stride: 1) }
        line.reset()
        var next = [Float](repeating: 0, count: 128)
        next.withUnsafeMutableBufferPointer { line.process([$0.baseAddress!], frameCount: 128, stride: 1) }
        XCTAssertTrue(next.allSatisfy { $0 == 0 }, "nothing from before the seek comes back")
    }

    /// The ring is sized once, so a request beyond it has to be clamped rather
    /// than read out of bounds.
    func testADelayBeyondTheRingIsClamped() {
        let line = AudioDelayLine(channelCount: 2, sampleRate: 48_000, maximumDelaySeconds: 0.5)
        line.delayMilliseconds = 5_000
        XCTAssertLessThanOrEqual(line.delayFrames, line.capacityFrames - 1)
        XCTAssertEqual(line.delayFrames, 24_000)
    }

    func testANegativeDelayIsRefusedRatherThanWrappingAround() {
        let line = AudioDelayLine(channelCount: 2, sampleRate: 48_000)
        line.delayFrames = -500
        XCTAssertEqual(line.delayFrames, 0)
        XCTAssertFalse(line.isActive)
    }
}
