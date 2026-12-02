import Foundation
import AVFoundation
import CoreMedia
import AlphaSubCore
import AlphaSubFormats

// MARK: - QuickTime closed-caption (c608) track author
//
// Builds the per-frame CEA-608 byte stream for a QuickTime closed-caption
// track: one 'cdat' sample per output frame, parity applied, using the same
// word generation as the SCC exporter (CEA608Encoder). QuickTime Player,
// Compressor and broadcast QC tools toggle this track as real closed
// captions — nothing is burned into the picture.

final class CEA608TrackAuthor {

    static let formatDescription: CMFormatDescription? = {
        var desc: CMFormatDescription?
        CMFormatDescriptionCreate(allocator: nil,
                                  mediaType: kCMMediaType_ClosedCaption,
                                  mediaSubType: kCMClosedCaptionFormatType_CEA608,
                                  extensions: nil,
                                  formatDescriptionOut: &desc)
        return desc
    }()

    /// Byte pair scheduled for each output frame (nil = idle → null pad).
    private var schedule: [(UInt8, UInt8)?]
    private let fps: Double
    private let timescale: CMTimeScale = 60_000
    private let frameDuration: CMTime

    /// Total frames scheduled (equals the video's output frame count).
    var totalFrames: Int { schedule.count }

    init(track: Track, fps: Double, totalFrames: Int, timecodeOffset: Double) {
        self.fps = fps
        self.frameDuration = CMTime(value: CMTimeValue((Double(timescale) / fps).rounded()),
                                    timescale: timescale)
        self.schedule = Array(repeating: nil, count: max(totalFrames, 0))

        for event in CEA608Encoder.events(for: track) {
            let startFrame = Int(((event.start.seconds - timecodeOffset) * fps).rounded())
            for (offset, pair) in event.pairs.enumerated() {
                let idx = startFrame + offset
                if schedule.indices.contains(idx) { schedule[idx] = pair }
            }
            let endFrame = Int(((event.end.seconds - timecodeOffset) * fps).rounded())
            for (offset, pair) in event.clearPairs.enumerated() {
                let idx = endFrame + offset
                if schedule.indices.contains(idx) { schedule[idx] = pair }
            }
        }
    }

    /// The 'cdat' sample for output frame `index`: 4-byte size + 'cdat' +
    /// two parity-applied 608 bytes (0x80 0x80 null when idle).
    func sample(forFrame index: Int) -> CMSampleBuffer? {
        guard let format = Self.formatDescription, schedule.indices.contains(index) else {
            return nil
        }
        let pair = schedule[index]
        let hi = CEA608Encoder.withOddParity(pair?.0 ?? 0x00)
        let lo = CEA608Encoder.withOddParity(pair?.1 ?? 0x00)

        var payload = Data(capacity: 10)
        var size = UInt32(10).bigEndian
        withUnsafeBytes(of: &size) { payload.append(contentsOf: $0) }
        payload.append(contentsOf: Array("cdat".utf8))
        payload.append(hi)
        payload.append(lo)

        var blockBuffer: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: payload.count,
            blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
            dataLength: payload.count, flags: 0, blockBufferOut: &blockBuffer)
        guard let blockBuffer else { return nil }
        payload.withUnsafeBytes { raw in
            _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!,
                                              blockBuffer: blockBuffer,
                                              offsetIntoDestination: 0,
                                              dataLength: payload.count)
        }

        let pts = CMTime(value: CMTimeValue(Double(index) * Double(timescale) / fps),
                         timescale: timescale)
        var timing = CMSampleTimingInfo(duration: frameDuration,
                                        presentationTimeStamp: pts,
                                        decodeTimeStamp: .invalid)
        var sampleSize = payload.count
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: blockBuffer,
                                  formatDescription: format, sampleCount: 1,
                                  sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                  sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize,
                                  sampleBufferOut: &sample)
        return sample
    }
}
