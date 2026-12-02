import Foundation
import AVFoundation
import CoreGraphics
import XCTest

/// Generates small test movies with AVAssetWriter so no binary fixtures live
/// in git: 2 s of 640×360 H.264 at 25 fps (solid blue frames) with a 440 Hz
/// sine-tone AAC stereo track.
enum TestMovieFactory {

    /// The tags most masters carry, and the default.
    static let rec709Tags: [String: Any] = [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
    ]

    /// `colorTags` nil writes an untagged movie.
    static func makeMovie(seconds: Double = 2.0, fps: Int32 = 25,
                          width: Int = 640, height: Int = 360,
                          colorTags: [String: Any]? = rec709Tags) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-render-fixture-\(UUID().uuidString).mp4")

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        var videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        // Tag like real-world masters so reader/adaptor color math is
        // deterministic in tests (untagged SD guesses 601).
        videoSettings[AVVideoColorPropertiesKey] = colorTags
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        writer.add(videoInput)

        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000,
        ])
        audioInput.expectsMediaDataInRealTime = false
        writer.add(audioInput)

        guard writer.startWriting() else { throw writer.error ?? NSError(domain: "fixture", code: 1) }
        writer.startSession(atSourceTime: .zero)

        // Video frames: solid blue. Fed via requestMediaDataWhenReady —
        // with expectsMediaDataInRealTime = false, isReadyForMoreMediaData
        // may never become true for a plain polling loop (this deadlocked).
        let frameCount = Int(seconds * Double(fps))
        let videoDone = DispatchGroup()
        videoDone.enter()
        var frameIndex = 0
        var feedError: Error?
        let videoQueue = DispatchQueue(label: "fixture.video")
        videoInput.requestMediaDataWhenReady(on: videoQueue) {
            while videoInput.isReadyForMoreMediaData {
                if frameIndex == frameCount {
                    videoInput.markAsFinished()
                    videoDone.leave()
                    return
                }
                var pb: CVPixelBuffer?
                guard let pool = adaptor.pixelBufferPool else {
                    feedError = NSError(domain: "fixture", code: 2)
                    videoInput.markAsFinished(); videoDone.leave(); return
                }
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
                guard let pb else {
                    feedError = NSError(domain: "fixture", code: 3)
                    videoInput.markAsFinished(); videoDone.leave(); return
                }
                CVPixelBufferLockBaseAddress(pb, [])
                if let base = CVPixelBufferGetBaseAddress(pb) {
                    let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
                    for row in 0..<height {
                        let px = base.advanced(by: row * bytesPerRow)
                            .assumingMemoryBound(to: UInt8.self)
                        for col in 0..<width {
                            px[col * 4 + 0] = 200  // B
                            px[col * 4 + 1] = 60   // G
                            px[col * 4 + 2] = 20   // R
                            px[col * 4 + 3] = 255  // A
                        }
                    }
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                let pts = CMTime(value: CMTimeValue(frameIndex), timescale: fps)
                adaptor.append(pb, withPresentationTime: pts)
                frameIndex += 1
            }
        }

        // Audio: 440 Hz sine, fed the same callback-driven way.
        let sampleRate = 48_000.0
        let totalSamples = Int(seconds * sampleRate)
        var written = 0
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd,
                                       layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil,
                                       extensions: nil, formatDescriptionOut: &format)
        guard let format else { throw NSError(domain: "fixture", code: 4) }
        let chunk = 24_000
        let audioDone = DispatchGroup()
        audioDone.enter()
        let audioQueue = DispatchQueue(label: "fixture.audio")
        audioInput.requestMediaDataWhenReady(on: audioQueue) {
            while audioInput.isReadyForMoreMediaData {
                if written >= totalSamples {
                    audioInput.markAsFinished()
                    audioDone.leave()
                    return
                }
                let n = min(chunk, totalSamples - written)
                var samples = [Int16](repeating: 0, count: n * 2)
                for i in 0..<n {
                    let v = Int16(sin(2.0 * .pi * 440.0 * Double(written + i) / sampleRate) * 8000)
                    samples[i * 2] = v
                    samples[i * 2 + 1] = v
                }
                let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
                var blockBuffer: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(
                    allocator: nil, memoryBlock: nil, blockLength: data.count,
                    blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                    dataLength: data.count, flags: 0, blockBufferOut: &blockBuffer)
                guard let blockBuffer else {
                    feedError = NSError(domain: "fixture", code: 5)
                    audioInput.markAsFinished(); audioDone.leave(); return
                }
                data.withUnsafeBytes { raw in
                    _ = CMBlockBufferReplaceDataBytes(
                        with: raw.baseAddress!, blockBuffer: blockBuffer,
                        offsetIntoDestination: 0, dataLength: data.count)
                }
                var sample: CMSampleBuffer?
                CMAudioSampleBufferCreateWithPacketDescriptions(
                    allocator: nil, dataBuffer: blockBuffer, dataReady: true,
                    makeDataReadyCallback: nil, refcon: nil, formatDescription: format,
                    sampleCount: n,
                    presentationTimeStamp: CMTime(value: CMTimeValue(written), timescale: 48_000),
                    packetDescriptions: nil, sampleBufferOut: &sample)
                guard let sample else {
                    feedError = NSError(domain: "fixture", code: 6)
                    audioInput.markAsFinished(); audioDone.leave(); return
                }
                audioInput.append(sample)
                written += n
            }
        }

        guard videoDone.wait(timeout: .now() + 60) == .success,
              audioDone.wait(timeout: .now() + 60) == .success else {
            writer.cancelWriting()
            throw NSError(domain: "fixture", code: 8,
                          userInfo: [NSLocalizedDescriptionKey: "fixture feed timed out"])
        }
        if let feedError { writer.cancelWriting(); throw feedError }

        let done = XCTestExpectation(description: "finish fixture write")
        writer.finishWriting { done.fulfill() }
        _ = XCTWaiter.wait(for: [done], timeout: 30)
        guard writer.status == .completed else { throw writer.error ?? NSError(domain: "fixture", code: 7) }
        return url
    }
}
