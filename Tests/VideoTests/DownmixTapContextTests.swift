import XCTest
import AVFoundation
import AlphaSubCore
@testable import AlphaSubVideo

final class DownmixTapContextTests: XCTestCase {
    private let frameCount = 4
    private let channelCount = 6
    /// Expected level for a full-scale center-only signal: −3 dB × normalization.
    private var centerGain: Float {
        Float(DownmixMatrix.minus3dB * DownmixMatrix.normalization())
    }

    // MARK: - Helpers

    /// Builds a non-interleaved Float32 AudioBufferList: one buffer per channel.
    /// Caller must call `freeNonInterleaved` when done.
    private func makeNonInterleaved(
        channels: Int, frames: Int
    ) -> (abl: UnsafeMutableAudioBufferListPointer, data: [UnsafeMutablePointer<Float>]) {
        let abl = AudioBufferList.allocate(maximumBuffers: channels)
        var pointers: [UnsafeMutablePointer<Float>] = []
        for ch in 0..<channels {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: frames)
            p.initialize(repeating: 0, count: frames)
            abl[ch] = AudioBuffer(
                mNumberChannels: 1,
                mDataByteSize: UInt32(frames * MemoryLayout<Float>.size),
                mData: UnsafeMutableRawPointer(p)
            )
            pointers.append(p)
        }
        return (abl, pointers)
    }

    private func freeNonInterleaved(
        _ made: (abl: UnsafeMutableAudioBufferListPointer, data: [UnsafeMutablePointer<Float>]),
        frames: Int
    ) {
        for p in made.data {
            p.deinitialize(count: frames)
            p.deallocate()
        }
        free(made.abl.unsafeMutablePointer)
    }

    // MARK: - Non-interleaved (one buffer per channel)

    func testCenterOnlyAppearsInBothOutputs() {
        let made = makeNonInterleaved(channels: channelCount, frames: frameCount)
        defer { freeNonInterleaved(made, frames: frameCount) }

        // Center channel (index 2 in L R C LFE Ls Rs) at full scale.
        for frame in 0..<frameCount { made.data[2][frame] = 1.0 }

        let context = DownmixTapContext(channelCount: channelCount)
        context.process(bufferList: made.abl.unsafeMutablePointer, frameCount: frameCount)

        for frame in 0..<frameCount {
            XCTAssertEqual(made.data[0][frame], centerGain, accuracy: 1e-5,
                           "Lo should carry center at −3 dB × normalization")
            XCTAssertEqual(made.data[1][frame], centerGain, accuracy: 1e-5,
                           "Ro should carry center at −3 dB × normalization")
        }
    }

    func testLFEOnlyProducesSilence() {
        let made = makeNonInterleaved(channels: channelCount, frames: frameCount)
        defer { freeNonInterleaved(made, frames: frameCount) }

        // LFE channel (index 3) at full scale — BS.775 drops it.
        for frame in 0..<frameCount { made.data[3][frame] = 1.0 }

        let context = DownmixTapContext(channelCount: channelCount)
        context.process(bufferList: made.abl.unsafeMutablePointer, frameCount: frameCount)

        for frame in 0..<frameCount {
            for ch in 0..<channelCount {
                XCTAssertEqual(made.data[ch][frame], 0, accuracy: 1e-6,
                               "LFE-only input must fold down to silence (ch \(ch))")
            }
        }
    }

    func testChannelCountMismatchLeavesBuffersUntouched() {
        // Context expects 6 channels but only 4 buffers arrive: no-op, no crash.
        let made = makeNonInterleaved(channels: 4, frames: frameCount)
        defer { freeNonInterleaved(made, frames: frameCount) }

        for frame in 0..<frameCount { made.data[0][frame] = 0.5 }

        let context = DownmixTapContext(channelCount: channelCount)
        context.process(bufferList: made.abl.unsafeMutablePointer, frameCount: frameCount)

        for frame in 0..<frameCount {
            XCTAssertEqual(made.data[0][frame], 0.5)
        }
    }

    // MARK: - Interleaved (single buffer, mNumberChannels > 1)

    func testInterleavedCenterOnlyAppearsInBothOutputs() {
        let sampleCount = frameCount * channelCount
        let p = UnsafeMutablePointer<Float>.allocate(capacity: sampleCount)
        p.initialize(repeating: 0, count: sampleCount)
        defer {
            p.deinitialize(count: sampleCount)
            p.deallocate()
        }

        // Center (slot 2 of each frame) at full scale.
        for frame in 0..<frameCount { p[frame * channelCount + 2] = 1.0 }

        let abl = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(abl.unsafeMutablePointer) }
        abl[0] = AudioBuffer(
            mNumberChannels: UInt32(channelCount),
            mDataByteSize: UInt32(sampleCount * MemoryLayout<Float>.size),
            mData: UnsafeMutableRawPointer(p)
        )

        let context = DownmixTapContext(channelCount: channelCount)
        context.process(bufferList: abl.unsafeMutablePointer, frameCount: frameCount)

        for frame in 0..<frameCount {
            let base = frame * channelCount
            XCTAssertEqual(p[base + 0], centerGain, accuracy: 1e-5,
                           "Interleaved Lo should carry center at −3 dB × normalization")
            XCTAssertEqual(p[base + 1], centerGain, accuracy: 1e-5,
                           "Interleaved Ro should carry center at −3 dB × normalization")
        }
    }
}
