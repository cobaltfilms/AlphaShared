import Foundation
import AVFoundation
import AlphaSubCore
import AlphaSubColor
import ObjCExceptionCatcher

// MARK: - VideoCodec → AVFoundation mapping

extension VideoCodec {
    /// AVAssetWriter codec identifier, or nil when the codec needs ffmpeg.
    /// ProRes 4444 XQ is nil: AVAssetWriterInput throws NSInvalidArgument
    /// for the raw "ap4x" FourCC (crash report 2026-07-25) — XQ encodes via
    /// ffmpeg's LGPL prores_ks encoder (profile 5) instead.
    var avCodecType: AVVideoCodecType? {
        switch self {
        case .proRes4444XQ:  return nil
        case .proRes4444:    return .proRes4444
        case .proRes422HQ:   return .proRes422HQ
        case .proRes422:     return .proRes422
        case .proRes422LT:   return .proRes422LT
        case .proRes422Proxy: return .proRes422Proxy
        case .h264:          return .h264
        case .h265:          return .hevc
        case .dnxHD, .dnxHR: return nil
        }
    }
}

/// The exact value sets AVVideoColorPropertiesKey accepts. Source files can
/// carry OTHER CoreMedia tags (e.g. transfer "UseGamma" from Resolve-graded
/// masters, "SMPTE_ST_428_1" from DCDM) that the writer rejects with an
/// NSException — sanitize before propagating.
enum WriterColorTags {
    static let primaries: Set<String> = [
        AVVideoColorPrimaries_ITU_R_709_2, AVVideoColorPrimaries_EBU_3213,
        AVVideoColorPrimaries_SMPTE_C, AVVideoColorPrimaries_P3_D65,
        AVVideoColorPrimaries_ITU_R_2020,
    ]
    static let transfer: Set<String> = [
        AVVideoTransferFunction_ITU_R_709_2, AVVideoTransferFunction_SMPTE_240M_1995,
        AVVideoTransferFunction_SMPTE_ST_2084_PQ, AVVideoTransferFunction_ITU_R_2100_HLG,
    ]
    static let matrix: Set<String> = [
        AVVideoYCbCrMatrix_ITU_R_709_2, AVVideoYCbCrMatrix_ITU_R_601_4,
        AVVideoYCbCrMatrix_SMPTE_240M_1995, AVVideoYCbCrMatrix_ITU_R_2020,
    ]

    /// Tags for a colour space the engine actually converted to. Unlike
    /// `sanitize`, this is not a guess about the source — the pixels really
    /// are in this space, so the tag is a statement of fact.
    ///
    /// The writer's vocabulary is narrower than the set of spaces we can
    /// produce: there is no legal transfer value for the sRGB piecewise curve
    /// or for pure gamma 2.2, and none for DCI white. Those fall back to
    /// Rec.709's, which is what every player assumes for an SDR file anyway.
    static func tags(for space: ColorSpace) -> [String: Any] {
        let described = space.videoTags
        return [
            AVVideoColorPrimariesKey: primaries.contains(described.primaries)
                ? described.primaries : AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: transfer.contains(described.transfer)
                ? described.transfer : AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: matrix.contains(described.matrix)
                ? described.matrix : AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
    }

    /// Best-effort mapping of source tags onto writer-accepted values.
    /// Unknown values fall back to Rec.709 — the tag is descriptive only;
    /// pixel values pass through the composer untouched either way.
    static func sanitize(_ source: [String: String]) -> [String: Any]? {
        guard let p = source["primaries"], let t = source["transfer"],
              let m = source["matrix"] else { return nil }
        return [
            AVVideoColorPrimariesKey: primaries.contains(p) ? p : AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: transfer.contains(t) ? t : AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: matrix.contains(m) ? m : AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
    }
}

/// Creates an AVAssetWriterInput with the ObjC exception bridged to a Swift
/// error. AVFoundation throws NSInvalidArgumentException for settings it
/// rejects — uncatchable in Swift, it aborted the whole app (crash report
/// 2026-07-25). Any future bad settings combination now fails the job with
/// a readable message instead.
private func makeWriterInput(mediaType: AVMediaType,
                             outputSettings: [String: Any]?,
                             sourceFormatHint: CMFormatDescription? = nil,
                             what: String) throws -> AVAssetWriterInput {
    var input: AVAssetWriterInput?
    let exception = ObjCExceptionCatcher.catchException {
        input = AVAssetWriterInput(mediaType: mediaType,
                                   outputSettings: outputSettings,
                                   sourceFormatHint: sourceFormatHint)
    }
    guard exception == nil, let input else {
        throw VideoExportError.writerFailed("\(what): \(exception ?? "settings rejected")")
    }
    return input
}

// MARK: - The 5.1 of a DCP

enum SurroundAudio {
    /// L, R, C, LFE, Ls, Rs: the order of a DCP's 5.1 (ST 429-2), of the WAV
    /// extracted from it, and of this layout — so no channel changes place
    /// between the package and the file.
    static var fivePointOneLayout: Data {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_MPEG_5_1_A
        return Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
    }

    /// Channels of an audio track as the file declares them; 2 when unknown.
    static func channelCount(of track: AVAssetTrack?) async -> Int {
        guard let track,
              let description = try? await track.load(.formatDescriptions).first,
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee
        else { return 2 }
        return Int(format.mChannelsPerFrame)
    }
}

// MARK: - Native AVAssetWriter sink

/// Writes MOV/MP4 through AVAssetWriter: all ProRes flavors, H.264 and HEVC,
/// with AAC or 24-bit PCM audio. One instance per job.
final class NativeAssetWriterSink {
    private let writer: AVAssetWriter
    let videoInput: AVAssetWriterInput
    let pixelAdaptor: AVAssetWriterInputPixelBufferAdaptor
    let audioInput: AVAssetWriterInput?
    /// CEA-608 closed-caption input (MOV QC deliverables only).
    let captionInput: AVAssetWriterInput?

    /// `outputColorSpace` is the space the engine converted the picture into;
    /// when set it wins over the source's own tags, because the source's tags
    /// stopped describing these pixels the moment they were converted.
    ///
    /// `audioChannels` is 2, or 6 for a DCP's 5.1 kept as it is — PCM only:
    /// an AAC preset writes two channels whatever it is told here.
    init(job: VideoExportJob, outputSize: CGSize, fps: Double, hasAudio: Bool,
         audioChannels: Int = 2,
         sourceColorProperties: [String: String]? = nil,
         outputColorSpace: ColorSpace? = nil) throws {
        let preset = job.preset
        guard let codecType = preset.video.codec.avCodecType else {
            throw VideoExportError.codecUnsupported(preset.video.codec.displayName)
        }

        let fileType: AVFileType = preset.container == .mp4 ? .mp4 : .mov
        // AVAssetWriter refuses to overwrite; the engine cleans up first.
        try? FileManager.default.removeItem(at: job.outputURL)
        writer = try AVAssetWriter(outputURL: job.outputURL, fileType: fileType)
        writer.shouldOptimizeForNetworkUse = preset.faststart

        // Video
        var settings: [String: Any] = [
            AVVideoCodecKey: codecType,
            AVVideoWidthKey: Int(outputSize.width),
            AVVideoHeightKey: Int(outputSize.height),
        ]
        switch preset.video.codec {
        case .h264, .h265:
            var compression: [String: Any] = [
                // Closed ~2 s GOP with B-frames — the platforms' recommended
                // upload structure (YouTube help 1722171).
                AVVideoMaxKeyFrameIntervalKey: Int(max(fps, 1) * 2),
                AVVideoAllowFrameReorderingKey: true,
            ]
            if let mbps = preset.video.bitrateMbps {
                compression[AVVideoAverageBitRateKey] = Int(mbps * 1_000_000)
            }
            if preset.video.codec == .h264 {
                compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            }
            settings[AVVideoCompressionPropertiesKey] = compression
        default:
            break
        }
        // Tag the output with the SOURCE's color signaling, sanitized to the
        // values the writer accepts (a Resolve master's "UseGamma" transfer
        // tag made this init throw). Pixels pass through the composer
        // numerically untouched, so the tags are descriptive; unknown or
        // absent tags become explicit Rec.709 — leaving the output untagged
        // lets decoders guess different matrices per raster size (601 SD /
        // 709 HD), a visible color shift on scaled exports.
        settings[AVVideoColorPropertiesKey] = outputColorSpace.map(WriterColorTags.tags(for:))
            ?? sourceColorProperties.flatMap(WriterColorTags.sanitize)
            ?? [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]

        do {
            videoInput = try makeWriterInput(mediaType: .video, outputSettings: settings,
                                             what: "video settings for \(preset.video.codec.displayName)")
        } catch {
            // Last-resort fallback: some OS/codec combinations reject color
            // properties entirely. An untagged file beats a failed export.
            settings[AVVideoColorPropertiesKey] = nil
            videoInput = try makeWriterInput(mediaType: .video, outputSettings: settings,
                                             what: "video settings for \(preset.video.codec.displayName)")
        }
        videoInput.expectsMediaDataInRealTime = false
        pixelAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(outputSize.width),
                kCVPixelBufferHeightKey as String: Int(outputSize.height),
            ])
        guard writer.canAdd(videoInput) else {
            throw VideoExportError.writerFailed("video settings rejected for \(preset.video.codec.displayName)")
        }
        writer.add(videoInput)

        // Audio
        if hasAudio {
            let audioSettings: [String: Any]
            switch preset.audio {
            case .aac(let kbps):
                audioSettings = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 2,
                    // Apple's AAC-LC encoder rejects > 320 kbps for stereo at
                    // append time (-11861/-12651), so clamp defensively.
                    AVEncoderBitRateKey: min(kbps, 320) * 1_000,
                ]
            case .pcm24, .passthrough:
                var pcm: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: audioChannels == 6 ? 6 : 2,
                    AVLinearPCMBitDepthKey: 24,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false,
                ]
                // More than two channels are refused without a layout.
                if audioChannels == 6 { pcm[AVChannelLayoutKey] = SurroundAudio.fivePointOneLayout }
                audioSettings = pcm
            }
            let input = try makeWriterInput(mediaType: .audio, outputSettings: audioSettings,
                                            what: "audio settings")
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            } else {
                audioInput = nil
            }
        } else {
            audioInput = nil
        }

        // Closed-caption track (c608). QuickTime-container only.
        if job.captionTrack != nil, preset.container == .mov,
           let format = CEA608TrackAuthor.formatDescription {
            let input = try makeWriterInput(mediaType: .closedCaption,
                                            outputSettings: nil,
                                            sourceFormatHint: format,
                                            what: "closed-caption track")
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                captionInput = input
            } else {
                captionInput = nil
            }
        } else {
            captionInput = nil
        }
    }

    func start(at time: CMTime) throws {
        guard writer.startWriting() else {
            throw VideoExportError.writerFailed(writer.error?.localizedDescription ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: time)
    }

    var error: Error? { writer.error }
    var status: AVAssetWriter.Status { writer.status }

    func cancel() {
        writer.cancelWriting()
    }

    func finish() async throws {
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        captionInput?.markAsFinished()
        await writer.finishWriting()
        if writer.status == .failed {
            throw VideoExportError.writerFailed(writer.error?.localizedDescription ?? "unknown writer error")
        }
    }
}
