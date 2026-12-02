import Foundation
import AlphaSubCore
import AlphaSubColor

// MARK: - Export preset model
//
// A preset fully describes one video deliverable: container + codec +
// raster/aspect rules + audio + how subtitles travel (burned in, embedded,
// sidecar file). Built-in presets carry the platform-recommended encoding
// numbers researched from the platforms' own upload specs; user presets are
// duplicated from builtins and stored as JSON in Application Support.

/// Output container. Deliberately Render-local: `VideoContainer` in Core
/// classifies *sources* and has no Matroska case.
public enum ExportContainer: String, Codable, CaseIterable, Sendable {
    case mov, mp4, mkv, mxf

    public var fileExtension: String { rawValue }
    public var displayName: String {
        switch self {
        case .mov: return "QuickTime (.mov)"
        case .mp4: return "MPEG-4 (.mp4)"
        case .mkv: return "Matroska (.mkv)"
        case .mxf: return "MXF OP1a (.mxf)"
        }
    }
    /// Containers AVAssetWriter can write; the rest go through ffmpeg.
    public var isNativeWritable: Bool { self == .mov || self == .mp4 }
}

/// DNx flavor for the ffmpeg encode path (`-c:v dnxhd`).
public enum DNxProfile: String, Codable, CaseIterable, Sendable {
    // DNxHR (resolution-independent), ffmpeg -profile:v values
    case dnxhrLB = "dnxhr_lb", dnxhrSQ = "dnxhr_sq", dnxhrHQ = "dnxhr_hq"
    case dnxhrHQX = "dnxhr_hqx", dnxhr444 = "dnxhr_444"
    // DNxHD (1080-line, fixed bitrates; value = target Mbps at 1080p)
    case dnxhd36 = "dnxhd_36", dnxhd145 = "dnxhd_145", dnxhd185 = "dnxhd_185", dnxhd220 = "dnxhd_220"

    public var isHR: Bool { rawValue.hasPrefix("dnxhr") }
    public var displayName: String {
        switch self {
        case .dnxhrLB: return "DNxHR LB"; case .dnxhrSQ: return "DNxHR SQ"
        case .dnxhrHQ: return "DNxHR HQ"; case .dnxhrHQX: return "DNxHR HQX"
        case .dnxhr444: return "DNxHR 444"
        case .dnxhd36: return "DNxHD 36"; case .dnxhd145: return "DNxHD 145"
        case .dnxhd185: return "DNxHD 185"; case .dnxhd220: return "DNxHD 220"
        }
    }
}

/// Codec plus the tunables that matter for it. Bitrate applies to h264/h265
/// only (ProRes and DNx are fixed-rate by flavor).
public struct VideoSettings: Codable, Hashable, Sendable {
    public var codec: VideoCodec
    /// Average video bitrate in Mbps (h264/h265). nil = codec default.
    public var bitrateMbps: Double?
    public var dnxProfile: DNxProfile?

    public init(codec: VideoCodec, bitrateMbps: Double? = nil, dnxProfile: DNxProfile? = nil) {
        self.codec = codec
        self.bitrateMbps = bitrateMbps
        self.dnxProfile = dnxProfile
    }

    public static func h264(_ mbps: Double) -> VideoSettings { .init(codec: .h264, bitrateMbps: mbps) }
    public static func hevc(_ mbps: Double) -> VideoSettings { .init(codec: .h265, bitrateMbps: mbps) }
    public static func proRes(_ flavor: VideoCodec) -> VideoSettings { .init(codec: flavor) }
    public static func dnx(_ profile: DNxProfile) -> VideoSettings {
        .init(codec: profile.isHR ? .dnxHR : .dnxHD, dnxProfile: profile)
    }
}

/// How the output raster is derived from the source.
public enum RasterRule: Codable, Hashable, Sendable {
    /// Keep the source raster (masters, reference files).
    case matchSource
    /// Exact output raster (platform presets).
    case fixed(width: Int, height: Int)
}

/// Canvas aspect of the deliverable.
public enum AspectVariant: String, Codable, CaseIterable, Sendable {
    case source, h16x9, v9x16, square1x1, v4x5

    public var displayName: String {
        switch self {
        case .source: return String(localized: "Source aspect")
        case .h16x9: return String(localized: "Horizontal 16:9")
        case .v9x16: return String(localized: "Vertical 9:16")
        case .square1x1: return String(localized: "Square 1:1")
        case .v4x5: return String(localized: "Portrait 4:5")
        }
    }
}

/// How a source that doesn't match the output aspect fills the canvas.
public enum VerticalFillMode: String, Codable, CaseIterable, Sendable {
    /// Scale to fill and crop (default for Reels/TikTok/Shorts). A pan
    /// offset (-1…1) picks which part of the wide frame survives.
    case centerCrop
    /// Aspect-fit the picture over a blurred, dimmed scale-to-fill copy of
    /// itself — the standard social vertical look.
    case blurPad
    /// Aspect-fit on black.
    case letterbox

    public var displayName: String {
        switch self {
        case .centerCrop: return String(localized: "Crop to fill")
        case .blurPad: return String(localized: "Blurred background")
        case .letterbox: return String(localized: "Letterbox")
        }
    }
}

/// Frame-rate handling. Never resamples: `capAt` only decimates integer
/// ratios (60→30, 50→25); anything else passes through unchanged.
public enum FPSRule: Codable, Hashable, Sendable {
    case matchSource
    case capAt(Double)
}

public enum AudioSettings: Codable, Hashable, Sendable {
    case aac(kbps: Int)
    /// 24-bit LPCM (masters/reference).
    case pcm24
    /// Stream-copy the source audio untouched (ffmpeg paths only).
    case passthrough
}

/// How subtitles travel with this deliverable.
public enum SubtitleMode: Codable, Hashable, Sendable {
    /// Rendered into the pixels via SubtitleFrameCompositor.
    case burnIn
    /// Embedded soft-subtitle track (mov_text in MP4/MOV, SRT/ASS in MKV,
    /// CEA-608 c608 caption track in MOV).
    case soft(SoftSubKind)
    /// Separate subtitle file written next to the video.
    case sidecar(FormatID)
    case none

    public enum SoftSubKind: String, Codable, Sendable {
        case movText   // tx3g/mov_text (MP4/MOV)
        case srt       // MKV
        case ass       // MKV, styled
        case cea608    // QuickTime closed-caption track
    }
}

public enum PresetPlatform: String, Codable, CaseIterable, Sendable {
    case professional, reference, youtube, vimeo, linkedin, facebook, instagram, tiktok, x, local, custom

    public var displayName: String {
        switch self {
        case .professional: return String(localized: "Professional")
        case .reference: return String(localized: "Reference")
        case .youtube: return "YouTube"
        case .vimeo: return "Vimeo"
        case .linkedin: return "LinkedIn"
        case .facebook: return "Facebook"
        case .instagram: return "Instagram"
        case .tiktok: return "TikTok"
        case .x: return "X (Twitter)"
        case .local: return String(localized: "Local / QC")
        case .custom: return String(localized: "My Presets")
        }
    }
}

public struct ExportPreset: Codable, Identifiable, Hashable, Sendable {
    public var id: String                 // builtin: stable slug; user: UUID string
    public var name: String
    public var platform: PresetPlatform
    public var container: ExportContainer
    public var video: VideoSettings
    public var raster: RasterRule
    public var aspect: AspectVariant
    public var verticalFill: VerticalFillMode
    public var fps: FPSRule
    public var audio: AudioSettings
    public var subtitleDefault: SubtitleMode
    /// false ⇒ the platform has no sidecar caption upload (Instagram, TikTok):
    /// the UI hides sidecar and defaults to burn-in.
    public var sidecarAllowed: Bool
    public var bitc: Bool                 // burnt-in timecode window
    public var watermark: Bool
    public var faststart: Bool            // moov atom at front (MP4 uploads)
    /// Stream-copy the source video instead of re-encoding (MKV archival).
    /// Burn-in/BITC/resizing don't apply; the container work is a pure mux.
    public var copyVideo: Bool
    /// Colour space of the deliverable.
    ///
    /// nil means "leave the source alone": pixels pass through and the output
    /// carries the source's own colour tags, which is what every non-DCP
    /// export has always done. Set it and the engine converts — today that
    /// means the DCP direct-decode path, whose X'Y'Z' has to be turned into
    /// *some* display space before it can be encoded, and whose choice of
    /// space was previously hard-coded to Rec.709.
    public var colorSpace: ColorSpace?
    /// Short user-facing caveat, e.g. "Max 15 min" or "Files over 20 Mbps are rejected".
    public var notes: String
    public var isBuiltIn: Bool

    public init(id: String, name: String, platform: PresetPlatform,
                container: ExportContainer, video: VideoSettings,
                raster: RasterRule = .matchSource, aspect: AspectVariant = .source,
                verticalFill: VerticalFillMode = .centerCrop,
                fps: FPSRule = .matchSource, audio: AudioSettings,
                subtitleDefault: SubtitleMode = .burnIn, sidecarAllowed: Bool = true,
                bitc: Bool = false, watermark: Bool = false, faststart: Bool = false,
                copyVideo: Bool = false, colorSpace: ColorSpace? = nil,
                notes: String = "", isBuiltIn: Bool = true) {
        self.id = id
        self.name = name
        self.platform = platform
        self.container = container
        self.video = video
        self.raster = raster
        self.aspect = aspect
        self.verticalFill = verticalFill
        self.fps = fps
        self.audio = audio
        self.subtitleDefault = subtitleDefault
        self.sidecarAllowed = sidecarAllowed
        self.bitc = bitc
        self.watermark = watermark
        self.faststart = faststart
        self.copyVideo = copyVideo
        self.colorSpace = colorSpace
        self.notes = notes
        self.isBuiltIn = isBuiltIn
    }

    /// Whether this preset can be produced without ffmpeg (pure AVFoundation).
    public var isNativeEncodable: Bool {
        guard container.isNativeWritable else { return false }
        switch video.codec {
        // 4444 XQ: AVFoundation rejects "ap4x" — encoded via ffmpeg prores_ks.
        case .dnxHD, .dnxHR, .proRes4444XQ: return false
        default: break
        }
        if case .soft(let kind) = subtitleDefault, kind != .cea608 { return false }
        if case .passthrough = audio { return false }
        return true
    }
}

extension ExportPreset {

    /// The codec as it goes into a file name: "ProRes422HQ", "H264",
    /// "DNxHRHQ" — the DNx flavour when there is one, since "DNxHR" alone says
    /// nothing about the bitrate. Letters and digits only.
    public var codecFileLabel: String {
        let name = video.dnxProfile?.displayName ?? video.codec.shortName
        return name.filter { $0.isLetter || $0.isNumber }
    }
}
