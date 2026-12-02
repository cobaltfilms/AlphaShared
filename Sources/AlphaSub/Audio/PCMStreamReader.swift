import Foundation
import AVFoundation
import CoreMedia

// MARK: - Streaming interleaved PCM
//
// Every audio measurement in the app wants the same thing: the file's samples,
// as interleaved 32-bit float, in order, without ever holding more than a
// buffer at a time. A 20-minute 16-channel reel is roughly 920 million
// samples; nothing here may build an array of them.
//
// This exists so the waveform envelope and the loudness measurement do not each
// grow their own AVAssetReader setup. They had started to.

/// What a file's audio turns out to be, before a single sample is decoded.
public struct PCMStreamInfo: Sendable, Equatable {
    /// Channel count as the track's format description declares it. A track
    /// whose description disagrees with its essence is a thing that happens, so
    /// this is a starting guess — `stream` reports the real count per chunk.
    public let declaredChannelCount: Int
    public let sampleRate: Double
    public let duration: Double

    public init(declaredChannelCount: Int, sampleRate: Double, duration: Double) {
        self.declaredChannelCount = declaredChannelCount
        self.sampleRate = sampleRate
        self.duration = duration
    }

    /// Frames the file should contain. An estimate from duration × rate, so it
    /// is the right thing to size a progress bar or a bucket grid with, and the
    /// wrong thing to trust as an exact count.
    public var estimatedFrameCount: Int { max(1, Int(duration * sampleRate)) }
}

public enum PCMStreamReader {

    public enum Failure: LocalizedError, Equatable {
        case noAudioTrack
        case unreadable(String)
        case zeroDuration

        public var errorDescription: String? {
            switch self {
            case .noAudioTrack:
                return String(localized: "That file has no audio track to analyse.")
            case .zeroDuration:
                return String(localized: "That file's audio track has no duration.")
            case .unreadable(let why):
                return String(localized: "The audio couldn't be read: \(why)")
            }
        }
    }

    /// Interleaved 32-bit float, native endian.
    ///
    /// Channel COUNT is deliberately absent: naming one makes AVFoundation
    /// downmix, and a downmix is the one thing none of these measurements can
    /// use — a DCP sound track file is a bundle of discrete channels with
    /// assigned roles, not a mix waiting to be folded down.
    private static let outputSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ]

    /// Read the format without decoding any audio.
    public static func probe(url: URL) async throws -> PCMStreamInfo {
        let asset = AVURLAsset(url: url)

        let duration: Double
        do {
            duration = try await asset.load(.duration).seconds
        } catch {
            throw Failure.unreadable(error.localizedDescription)
        }
        guard duration.isFinite, duration > 0 else { throw Failure.zeroDuration }

        let tracks: [AVAssetTrack]
        do {
            tracks = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            throw Failure.unreadable(error.localizedDescription)
        }
        guard let track = tracks.first else { throw Failure.noAudioTrack }

        var sampleRate: Double = 48_000
        var channels = 0
        if let desc = try? await track.load(.formatDescriptions).first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc) {
            if asbd.pointee.mSampleRate > 0 { sampleRate = asbd.pointee.mSampleRate }
            channels = Int(asbd.pointee.mChannelsPerFrame)
        }

        return PCMStreamInfo(declaredChannelCount: max(0, channels),
                             sampleRate: sampleRate,
                             duration: duration)
    }

    /// Decode `url`, handing each chunk to `chunk` as interleaved floats.
    ///
    /// `chunk` receives the samples, the number of FRAMES they hold, and the
    /// channel count those frames are interleaved at — read from the buffer
    /// itself, not from the track description. The buffer is valid only for the
    /// duration of the call.
    ///
    /// - Returns: total frames delivered.
    @discardableResult
    public static func stream(
        url: URL,
        chunk: (UnsafeBufferPointer<Float>, Int, Int) throws -> Void
    ) async throws -> Int {

        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else {
            throw Failure.noAudioTrack
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw Failure.unreadable(error.localizedDescription)
        }

        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        // Nothing here keeps a reference past the callback, so the reader is
        // free to hand back its own memory.
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw Failure.unreadable("reader rejected the audio output")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw Failure.unreadable(reader.error?.localizedDescription ?? "reader would not start")
        }

        var declaredChannels = 0
        if let desc = try? await track.load(.formatDescriptions).first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc) {
            declaredChannels = Int(asbd.pointee.mChannelsPerFrame)
        }

        var totalFrames = 0
        var scratch = [UInt8]()

        while let buffer = output.copyNextSampleBuffer() {
            let frameCount = buffer.numSamples
            guard frameCount > 0, let block = buffer.dataBuffer else { continue }

            var channels = declaredChannels
            if let desc = CMSampleBufferGetFormatDescription(buffer),
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc) {
                let n = Int(asbd.pointee.mChannelsPerFrame)
                if n > 0 { channels = n }
            }
            if channels < 1 { channels = 1 }

            let length = CMBlockBufferGetDataLength(block)
            guard length > 0 else { continue }
            if scratch.count < length { scratch = [UInt8](repeating: 0, count: length) }

            let status = scratch.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length,
                                           destination: $0.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { continue }

            let floatCount = length / MemoryLayout<Float>.size
            let frames = min(frameCount, floatCount / channels)
            guard frames > 0 else { continue }

            try scratch.withUnsafeBytes { raw in
                let floats = raw.bindMemory(to: Float.self)
                let slice = UnsafeBufferPointer(start: floats.baseAddress, count: frames * channels)
                try chunk(slice, frames, channels)
            }
            totalFrames += frames
        }

        if reader.status == .failed {
            throw Failure.unreadable(reader.error?.localizedDescription ?? "read failed")
        }
        reader.cancelReading()
        return totalFrames
    }
}
