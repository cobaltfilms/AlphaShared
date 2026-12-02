import Foundation
import AVFoundation
import CoreMedia
import AlphaSubCore

public final class VideoProbe {
    public static let shared = VideoProbe()
    private init() {}

    public func probe(url: URL) async throws -> VideoProbeResult {
        let asset = AVAsset(url: url)

        let duration = try await asset.load(.duration)
        let tracks = try await asset.load(.tracks)

        var videoTrackInfo: VideoTrackInfo?
        var audioTrackInfo: AudioTrackInfo?
        let container = detectContainer(from: url)

        for track in tracks {
            let mediaType = track.mediaType
            if mediaType == .video && videoTrackInfo == nil {
                videoTrackInfo = try await probeVideoTrack(track)
            } else if mediaType == .audio && audioTrackInfo == nil {
                audioTrackInfo = try await probeAudioTrack(track)
            }
        }

        let durationSeconds = duration.seconds > 0 ? duration.seconds : nil

        let videoCodec = videoTrackInfo?.codec
        let resolution: VideoResolution?
        if let vt = videoTrackInfo {
            resolution = VideoResolution(width: Int(vt.naturalSize.width), height: Int(vt.naturalSize.height))
        } else {
            resolution = nil
        }

        let frameRate = videoTrackInfo?.frameRate

        let videoProfile: VideoProfile?
        if let codec = videoCodec, let res = resolution, let fr = frameRate {
            videoProfile = VideoProfile(
                codec: codec,
                container: container,
                resolution: res,
                frameRate: fr,
                bitDepth: videoTrackInfo?.bitDepth,
                dnxHDProfile: videoTrackInfo?.dnxHDProfile,
                dnxHRProfile: videoTrackInfo?.dnxHRProfile,
                proResProfile: videoTrackInfo?.proResProfile
            )
        } else {
            videoProfile = nil
        }

        return VideoProbeResult(
            url: url,
            container: container,
            videoCodec: videoCodec,
            videoProfile: videoProfile,
            audioCodec: audioTrackInfo?.codecName,
            durationSeconds: durationSeconds,
            resolution: resolution,
            frameRate: frameRate,
            startTimecode: try? await extractStartTimecode(from: asset, tracks: tracks, videoFrameRate: frameRate),
            videoTrackInfo: videoTrackInfo,
            audioTrackInfo: audioTrackInfo
        )
    }

    public func probeSync(url: URL) throws -> VideoProbeResult {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<VideoProbeResult, Error>?

        Task {
            do {
                let probeResult = try await probe(url: url)
                result = .success(probeResult)
            } catch {
                result = .failure(error)
            }
            semaphore.signal()
        }

        semaphore.wait()
        return try result!.get()
    }

    // MARK: - Timecode Extraction

    private func extractStartTimecode(from asset: AVAsset, tracks: [AVAssetTrack], videoFrameRate: FrameRate?) async throws -> Timecode? {
        let timecodeTracks = tracks.filter { $0.mediaType == .timecode }
        guard let tcTrack = timecodeTracks.first else {
            return try? await extractTimecodeFromMetadata(asset, videoFrameRate: videoFrameRate)
        }
        let formatDescriptions = try await tcTrack.load(.formatDescriptions)
        guard let desc = formatDescriptions.first else { return nil }

        let frameDuration = CMTimeCodeFormatDescriptionGetFrameDuration(desc)
        let flags = CMTimeCodeFormatDescriptionGetTimeCodeFlags(desc)
        let fps = Double(frameDuration.timescale) / Double(frameDuration.value)
        let isDropFrame = (flags & 1) != 0

        let frameRate = resolveFrameRate(nominalFrameRate: Float(fps), dropFrame: isDropFrame)

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: tcTrack, outputSettings: nil)
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        // QuickTime timecode track samples store the value as a big-endian UInt32
        // representing total frame count (not individual H/M/S/F bytes).
        // Skip any sample buffers that have no data (e.g. format-description samples).
        var totalFrameCount: UInt32?
        while let sample = output.copyNextSampleBuffer() {
            if let blockBuffer = CMSampleBufferGetDataBuffer(sample),
               CMBlockBufferGetDataLength(blockBuffer) >= 4 {
                let length = CMBlockBufferGetDataLength(blockBuffer)
                var data = [UInt8](repeating: 0, count: length)
                let status = CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: length, destination: &data)
                guard status == noErr else { continue }
                // Parse first 4 bytes as big-endian UInt32 frame count
                totalFrameCount = data.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                break
            }
        }
        reader.cancelReading()

        guard let frameCount = totalFrameCount else { return nil }
        return Timecode(totalFrames: Int64(frameCount), frameRate: frameRate)
    }

    private func extractTimecodeFromMetadata(_ asset: AVAsset, videoFrameRate: FrameRate?) async throws -> Timecode? {
        let metadataItems = try await asset.load(.metadata)
        // [0-9], not \d: ICU's \d matches every Unicode decimal digit, which
        // Int(_:) does not parse, and a file's timecode metadata crashed the
        // force unwraps that used to follow (security review 2026-12-02, L-1).
        let tcPattern = try? NSRegularExpression(pattern: #"^([0-9]{2}):([0-9]{2}):([0-9]{2})[:;]([0-9]{2})$"#)
        let msPattern = try? NSRegularExpression(pattern: #"^([0-9]{2}):([0-9]{2}):([0-9]{2})[,.]([0-9]{1,3})$"#)
        func field(_ match: NSTextCheckingResult, _ i: Int, in text: String) -> Int? {
            Range(match.range(at: i), in: text).flatMap { Int(text[$0]) }
        }
        // Use the video track's frame rate when available so the frame count
        // derived from the metadata timecode matches the video. Falls back to
        // 25 fps only when the video track couldn't be probed.
        let frameRate = videoFrameRate ?? .fps25

        for item in metadataItems {
            guard let key = item.key as? String,
                  (key.lowercased().contains("timecode") || key.lowercased() == "com.apple.quicktime.timecode"),
                  let value = try await item.load(.value) as? String
            else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)

            if let match = tcPattern?.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
               match.numberOfRanges == 5 {
                guard let h = field(match, 1, in: trimmed), let m = field(match, 2, in: trimmed),
                      let s = field(match, 3, in: trimmed), let f = field(match, 4, in: trimmed) else { continue }
                return Timecode(h: h, m: m, s: s, f: f, frameRate: frameRate)
            }
            if let match = msPattern?.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
               match.numberOfRanges == 5 {
                guard let h = field(match, 1, in: trimmed), let m = field(match, 2, in: trimmed),
                      let s = field(match, 3, in: trimmed), let ms = field(match, 4, in: trimmed) else { continue }
                let totalSeconds = Timecode.clockSeconds(h: h, m: m, s: s) + Double(ms) / 1000.0
                return Timecode.fromSeconds(totalSeconds, frameRate: frameRate)
            }
        }
        return nil
    }

    private func resolveFrameRate(nominalFrameRate: Float, dropFrame: Bool) -> FrameRate {
        let rounded = round(nominalFrameRate * 1000) / 1000
        switch rounded {
        case 23.976, 23.98: return .fps23_976
        case 24.0:          return .fps24
        case 25.0:          return .fps25
        case 29.97:         return dropFrame ? .fps29_97_df : .fps29_97_ndf
        case 30.0:          return .fps30
        case 47.952:        return .fps47_952
        case 48.0:          return .fps48
        case 50.0:          return .fps50
        case 59.94:         return dropFrame ? .fps59_94_df : .fps59_94_ndf
        case 60.0:          return .fps60
        default:            return .fps25
        }
    }

    // MARK: - Private

    private func detectContainer(from url: URL) -> VideoContainer {
        let ext = url.pathExtension.lowercased()
        return VideoContainer.from(fileExtension: ext) ?? .mov
    }

    private func probeVideoTrack(_ track: AVAssetTrack) async throws -> VideoTrackInfo {
        let formatDescriptions = try await track.load(.formatDescriptions)
        let codecDescriptions = formatDescriptions.compactMap { cmFormat -> (FourCC, String)? in
            let fourCC = Self.extractFourCC(from: cmFormat)
            let codecName = Self.fourCCToString(CMFormatDescriptionGetMediaSubType(cmFormat))
            return (fourCC, codecName)
        }

        let primaryFourCC = codecDescriptions.first?.0 ?? ""
        let codecName = codecDescriptions.first?.1 ?? ""

        let codec = Self.identifyCodec(fourCC: primaryFourCC, codecName: codecName)

        let nominalFrameRate = try await track.load(.nominalFrameRate)
        let naturalSize = try await track.load(.naturalSize)

        let proResProfile = codec.isProRes ? Self.identifyProResProfile(fourCC: primaryFourCC) : nil
        let dnxHRProfile = codec.isDNxHR ? Self.identifyDNxHRProfile(codecName: codecName) : nil
        let dnxHDProfile = codec.isDNxHD ? Self.identifyDNxHDProfile(codecName: codecName, resolution: naturalSize, frameRate: nominalFrameRate) : nil

        let bitDepth: Int?
        if codec.isProRes {
            bitDepth = proResProfile?.bitDepth ?? 10
        } else if codec.isDNxFamily {
            bitDepth = dnxHRProfile?.bitDepth ?? (dnxHDProfile != nil ? 8 : 8)
        } else if codec == .h265 {
            bitDepth = 10
        } else {
            bitDepth = nil
        }

        let frameRate = Self.resolveFrameRate(nominalFrameRate: nominalFrameRate)

        let displaySize = Self.displaySize(naturalSize: naturalSize, formatDescriptions: formatDescriptions)

        return VideoTrackInfo(
            codec: codec,
            fourCC: primaryFourCC,
            codecName: codecName,
            naturalSize: naturalSize,
            displaySize: displaySize,
            nominalFrameRate: nominalFrameRate,
            frameRate: frameRate,
            bitDepth: bitDepth ?? 8,
            proResProfile: proResProfile,
            dnxHRProfile: dnxHRProfile,
            dnxHDProfile: dnxHDProfile
        )
    }

    private static func displaySize(naturalSize: CGSize, formatDescriptions: [CMFormatDescription]) -> CGSize {
        var par: Double = 1.0
        if let desc = formatDescriptions.first,
           let extensions = CMFormatDescriptionGetExtensions(desc) as? [String: Any],
           let avc = extensions["PixelAspectRatio"] as? NSDictionary {
            let hSpacing = (avc["HorizontalSpacing"] as? NSNumber)?.doubleValue ?? 1
            let vSpacing = (avc["VerticalSpacing"] as? NSNumber)?.doubleValue ?? 1
            if hSpacing > 0 && vSpacing > 0 {
                par = hSpacing / vSpacing
            }
        }
        if par == 1.0 || !par.isFinite || par <= 0 {
            return naturalSize
        }
        return CGSize(width: naturalSize.width * par, height: naturalSize.height)
    }

    private func probeAudioTrack(_ track: AVAssetTrack) async throws -> AudioTrackInfo {
        let formatDescriptions = try await track.load(.formatDescriptions)
        let codecNames = formatDescriptions.map { cmFormat in
            Self.fourCCToString(CMFormatDescriptionGetMediaSubType(cmFormat))
        }

        let codecName = codecNames.first ?? "Unknown"

        let audioDescriptions = formatDescriptions.compactMap { cmFormat in
            cmFormat.audioStreamBasicDescription
        }
        let sampleRate = audioDescriptions.first?.mSampleRate ?? 0
        let channelCount = audioDescriptions.first?.mChannelsPerFrame ?? 0

        let layoutDescription: String?
        switch Int(channelCount) {
        case 1: layoutDescription = "Mono"
        case 2: layoutDescription = "Stereo"
        case 6: layoutDescription = "5.1 (L R C LFE Ls Rs)"
        case 8: layoutDescription = "7.1"
        case 0: layoutDescription = nil
        default: layoutDescription = "\(channelCount) channels"
        }

        return AudioTrackInfo(
            codecName: codecName,
            channelCount: Int(channelCount),
            sampleRate: sampleRate,
            layoutDescription: layoutDescription
        )
    }

    // MARK: - Codec Identification

    private static func extractFourCC(from formatDescription: CMFormatDescription) -> FourCC {
        let rawFourCC = CMFormatDescriptionGetMediaSubType(formatDescription)
        return fourCCToString(rawFourCC)
    }

    private static func fourCCToString(_ value: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
        return String(data: Data(bytes), encoding: .ascii) ?? "0x\(String(value, radix: 16))"
    }

    private static func identifyCodec(fourCC: FourCC, codecName: String) -> VideoCodec {
        switch fourCC {
        case "ap4x": return .proRes4444XQ
        case "ap4h": return .proRes4444
        case "apch": return .proRes422HQ
        case "apcn": return .proRes422
        case "apcs": return .proRes422LT
        case "apco": return .proRes422Proxy
        case "avc1", "avc3", "H264", "h264", "X264", "x264": return .h264
        case "hvc1", "hev1", "H265", "h265", "HEVC", "hevc": return .h265
        case "AVdh", "AVdn":
            if codecName.contains("HR") || codecName.contains("DNxHR") {
                return .dnxHR
            }
            return .dnxHD
        default:
            if codecName.contains("ProRes") || codecName.contains("prores") || codecName.contains("apco") {
                return .proRes422
            }
            if codecName.contains("H.264") || codecName.contains("AVC") || codecName.contains("avc") {
                return .h264
            }
            if codecName.contains("H.265") || codecName.contains("HEVC") || codecName.contains("hevc") {
                return .h265
            }
            if codecName.contains("DNxHR") || codecName.contains("dnxhr") {
                return .dnxHR
            }
            if codecName.contains("DNxHD") || codecName.contains("dnxhd") {
                return .dnxHD
            }
            return .h264
        }
    }

    private static func identifyProResProfile(fourCC: FourCC) -> ProResProfile? {
        switch fourCC {
        case "ap4x": return .xq
        case "ap4h": return .`4444`
        case "apch": return .hq
        case "apcn": return .standard
        case "apcs": return .lt
        case "apco": return .proxy
        default: return nil
        }
    }

    private static func identifyDNxHRProfile(codecName: String) -> DNxHRProfile? {
        let lower = codecName.lowercased()
        if lower.contains("444") { return .dnxhr_444 }
        if lower.contains("hqx") { return .dnxhr_hqx }
        if lower.contains("hq")  { return .dnxhr_hq }
        if lower.contains("sq")  { return .dnxhr_sq }
        if lower.contains("lb")  { return .dnxhr_lb }
        return .dnxhr_sq
    }

    private static func identifyDNxHDProfile(codecName: String, resolution: CGSize, frameRate: Float) -> DNxHDProfile? {
        let _ = Int(resolution.width)
        let h = Int(resolution.height)

        if h == 1080 && Int(frameRate) >= 50 {
            if Int(frameRate) >= 60 { return .dnxhd_1080p_60_220 }
            return .dnxhd_1080i_50_120
        }
        if h == 1080 { return .dnxhd_1080p_25_120 }
        if h == 720  { return .dnxhd_720p_25_90 }
        return nil
    }

    private static func resolveFrameRate(nominalFrameRate: Float) -> FrameRate {
        let rounded = round(nominalFrameRate * 1000) / 1000
        switch rounded {
        case 23.976, 23.98: return .fps23_976
        case 24.0:          return .fps24
        case 25.0:          return .fps25
        case 29.97:
            return .fps29_97_ndf
        case 30.0:          return .fps30
        case 47.952:        return .fps47_952
        case 48.0:          return .fps48
        case 50.0:          return .fps50
        case 59.94:
            return .fps59_94_ndf
        case 60.0:          return .fps60
        default:            return .fps25
        }
    }
}

// MARK: - Probe Result Types

public typealias FourCC = String

public struct VideoProbeResult {
    public let url: URL
    public let container: VideoContainer
    public let videoCodec: VideoCodec?
    public let videoProfile: VideoProfile?
    public let audioCodec: String?
    public let durationSeconds: Double?
    public let resolution: VideoResolution?
    public let frameRate: FrameRate?
    public let startTimecode: Timecode?
    public let videoTrackInfo: VideoTrackInfo?
    public let audioTrackInfo: AudioTrackInfo?
}

public struct VideoTrackInfo {
    public let codec: VideoCodec
    public let fourCC: FourCC
    public let codecName: String
    public let naturalSize: CGSize
    public let displaySize: CGSize
    public let nominalFrameRate: Float
    public let frameRate: FrameRate?
    public let bitDepth: Int
    public let proResProfile: ProResProfile?
    public let dnxHRProfile: DNxHRProfile?
    public let dnxHDProfile: DNxHDProfile?
}

public struct AudioTrackInfo {
    public let codecName: String
    public let channelCount: Int
    public let sampleRate: Double
    public let layoutDescription: String?
}

// MARK: - MediaReference Extension

extension MediaReference {
    public init(url: URL, probeResult: VideoProbeResult) {
        self.init(
            url: url,
            timecodeOffset: nil,
            programStartTime: probeResult.startTimecode,
            videoProfile: probeResult.videoProfile,
            videoCodec: probeResult.videoCodec,
            container: probeResult.container,
            audioCodec: probeResult.audioCodec,
            durationSeconds: probeResult.durationSeconds
        )
    }
}

// MARK: - Picture Geometry

public enum PictureGeometry {
    public struct Rect {
        public let x: CGFloat
        public let y: CGFloat
        public let width: CGFloat
        public let height: CGFloat
        public init(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }
        public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    /// Returns the rect (in `container` coordinates) where the video's active picture
    /// is rendered, assuming AVPlayerLayer-style `.resizeAspect` letter/pillar-boxing.
    /// `displaySize` should already include the pixel aspect ratio.
    public static func pictureRect(container: CGSize, displaySize: CGSize) -> Rect {
        guard container.width > 0, container.height > 0,
              displaySize.width > 0, displaySize.height > 0 else {
            return Rect(x: 0, y: 0, width: container.width, height: container.height)
        }
        let containerAR = container.width / container.height
        let videoAR = displaySize.width / displaySize.height
        var w = container.width
        var h = container.height
        if videoAR > containerAR {
            h = container.width / videoAR
        } else {
            w = container.height * videoAR
        }
        let x = (container.width - w) / 2
        let y = (container.height - h) / 2
        return Rect(x: x, y: y, width: w, height: h)
    }
}