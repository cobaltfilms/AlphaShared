import Foundation
import AlphaSubCore
import AlphaSubColor

// MARK: - Built-in preset catalog
//
// Bitrate/GOP/faststart numbers come from the platforms' published upload
// recommendations (YouTube help 1722171, Vimeo help 12426043233169) and the
// Apple ProRes white paper; see the video-export plan for the full research.
// Phase 1 ships Professional + YouTube + Vimeo; later phases add reference
// files, the remaining platforms, DNx and MKV.

public enum PresetCatalog {

    public static var builtIn: [ExportPreset] {
        professional + dnx + reference + youtube + vimeo
            + linkedin + facebook + instagram + tiktok + x + localQC
    }

    public static func presets(for platform: PresetPlatform) -> [ExportPreset] {
        builtIn.filter { $0.platform == platform }
    }

    // MARK: Professional masters (match source raster/fps, 24-bit PCM audio)

    static let professional: [ExportPreset] = [
        proResMaster(.proRes4444XQ, slug: "prores-4444xq", note: "12-bit 4:4:4 + alpha — highest fidelity. ~415 Mbps at 1080p25."),
        proResMaster(.proRes4444, slug: "prores-4444", note: "4:4:4 with alpha — VFX/graphics masters. ~275 Mbps at 1080p25."),
        proResMaster(.proRes422HQ, slug: "prores-422hq", note: "Broadcast mastering standard. ~184 Mbps at 1080p25."),
        proResMaster(.proRes422, slug: "prores-422", note: "Standard mastering/edit codec. ~122 Mbps at 1080p25."),
        proResMaster(.proRes422LT, slug: "prores-422lt", note: "Lighter editorial deliveries. ~85 Mbps at 1080p25."),
        proResMaster(.proRes422Proxy, slug: "prores-proxy", note: "Offline/viewing copies. ~41 Mbps at 1080p25."),
        // The wide-gamut master. Only meaningful for a source that actually
        // holds P3 — a DCP does; a Rec.709 file passed through does not, and
        // gets tagged P3-D65 without its pixels moving, which is wrong. Left
        // to the user to pick deliberately rather than defaulted anywhere.
        ExportPreset(
            id: "prores-422hq-p3d65",
            name: String(localized: "ProRes 422 HQ (P3-D65)"),
            platform: .professional,
            container: .mov,
            video: .proRes(.proRes422HQ),
            audio: .pcm24,
            subtitleDefault: .none,
            colorSpace: .p3D65,
            notes: String(localized: "Wide-gamut master for a P3 source such as a DCP. Do not use for Rec.709 material.")
        ),
    ]

    private static func proResMaster(_ flavor: VideoCodec, slug: String, note: String) -> ExportPreset {
        ExportPreset(
            id: slug,
            name: flavor.displayName,
            platform: .professional,
            container: .mov,
            video: .proRes(flavor),
            audio: .pcm24,
            subtitleDefault: .none,
            colorSpace: .rec709,
            notes: note
        )
    }

    // Avid DNx masters (ffmpeg's LGPL dnxhd encoder; MXF OP1a is the
    // broadcast/Avid delivery norm, MOV available via preset duplication).
    static let dnx: [ExportPreset] = [
        dnxMaster(.dnxhr444, slug: "dnxhr-444", note: "4:4:4 12-bit — grading/VFX masters. ~1390 Mbps at UHD25."),
        dnxMaster(.dnxhrHQX, slug: "dnxhr-hqx", note: "4:2:2 12-bit finishing. ~695 Mbps at UHD25."),
        dnxMaster(.dnxhrSQ, slug: "dnxhr-sq", note: "Standard-quality editorial. ~459 Mbps at UHD25."),
        dnxMaster(.dnxhrLB, slug: "dnxhr-lb", note: "Low-bandwidth offline/proxy. ~143 Mbps at UHD25."),
        dnxMaster(.dnxhd220, slug: "dnxhd-220", note: "1080-line 8-bit HQ. 1920×1080 only."),
        dnxMaster(.dnxhd36, slug: "dnxhd-36", note: "Thin offline/reference flavor. 1920×1080 only."),
    ]

    private static func dnxMaster(_ profile: DNxProfile, slug: String, note: String) -> ExportPreset {
        ExportPreset(
            id: slug,
            name: profile.displayName,
            platform: .professional,
            container: .mxf,
            video: .dnx(profile),
            audio: .pcm24,
            subtitleDefault: .none,
            colorSpace: .rec709,
            notes: note
        )
    }

    // MARK: Reference files (BITC + watermark on; the viewing copies studios
    // hand to subtitlers/translators/QC so timings can be authored without
    // shipping the full-res master)

    static let reference: [ExportPreset] = [
        ExportPreset(
            id: "reference-prores-proxy",
            name: String(localized: "Reference MOV (ProRes Proxy)"),
            platform: .reference,
            container: .mov,
            video: .proRes(.proRes422Proxy),
            audio: .pcm24,
            subtitleDefault: .burnIn,
            bitc: true, watermark: true,
            colorSpace: .rec709,
            notes: String(localized: "Timecode window + watermark burned in. Optional burnt subtitles for spotting/QC.")
        ),
        ExportPreset(
            id: "reference-h264",
            name: String(localized: "Reference MP4 (H.264)"),
            platform: .reference,
            container: .mp4,
            video: .h264(8),
            audio: .aac(kbps: 192),
            subtitleDefault: .burnIn,
            bitc: true, watermark: true, faststart: true,
            colorSpace: .rec709,
            notes: String(localized: "Light emailable reference: 8 Mbps H.264 with timecode window + watermark.")
        ),
    ]

    // MARK: YouTube (help.google.com 1722171: H.264 High, closed GOP, faststart)

    static let youtube: [ExportPreset] = [
        ExportPreset(
            id: "youtube-2160p",
            name: "YouTube 4K (2160p)",
            platform: .youtube,
            container: .mp4,
            video: .h264(40),
            raster: .fixed(width: 3840, height: 2160),
            aspect: .h16x9,
            audio: .aac(kbps: 320),
            subtitleDefault: .sidecar(.srt),
            faststart: true,
            notes: String(localized: "YouTube recommends 35–45 Mbps for 4K SDR (53–68 above 30 fps). Audio: AAC 320 kbps (Apple's encoder ceiling for stereo). Captions upload separately as SRT/VTT.")
        ),
        ExportPreset(
            id: "youtube-1080p",
            name: "YouTube 1080p",
            platform: .youtube,
            container: .mp4,
            video: .h264(10),
            raster: .fixed(width: 1920, height: 1080),
            aspect: .h16x9,
            audio: .aac(kbps: 320),
            subtitleDefault: .sidecar(.srt),
            faststart: true,
            notes: String(localized: "YouTube recommends 8 Mbps for 1080p SDR (12 above 30 fps).")
        ),
        ExportPreset(
            id: "youtube-shorts",
            name: "YouTube Shorts (9:16)",
            platform: .youtube,
            container: .mp4,
            video: .h264(12),
            raster: .fixed(width: 1080, height: 1920),
            aspect: .v9x16,
            verticalFill: .centerCrop,
            audio: .aac(kbps: 320),
            subtitleDefault: .burnIn,
            faststart: true,
            notes: String(localized: "Vertical 1080×1920. Burned-in subtitles recommended for Shorts.")
        ),
    ]

    // MARK: Vimeo (help.vimeo.com 12426043233169: AAC 320 kbps CBR)

    static let vimeo: [ExportPreset] = [
        ExportPreset(
            id: "vimeo-1080p",
            name: "Vimeo 1080p",
            platform: .vimeo,
            container: .mp4,
            video: .h264(15),
            raster: .fixed(width: 1920, height: 1080),
            aspect: .h16x9,
            audio: .aac(kbps: 320),
            subtitleDefault: .sidecar(.webvtt),
            faststart: true,
            notes: String(localized: "Vimeo recommends 10–20 Mbps at 1080p. Captions upload separately as WebVTT/SRT.")
        ),
        ExportPreset(
            id: "vimeo-4k",
            name: "Vimeo 4K",
            platform: .vimeo,
            container: .mp4,
            video: .h264(45),
            raster: .fixed(width: 3840, height: 2160),
            aspect: .h16x9,
            audio: .aac(kbps: 320),
            subtitleDefault: .sidecar(.webvtt),
            faststart: true,
            notes: String(localized: "Vimeo recommends 30–60 Mbps for 4K.")
        ),
        ExportPreset(
            id: "vimeo-prores-hq",
            name: "Vimeo ProRes 422 HQ",
            platform: .vimeo,
            container: .mov,
            video: .proRes(.proRes422HQ),
            audio: .pcm24,
            subtitleDefault: .sidecar(.webvtt),
            notes: String(localized: "Vimeo accepts ProRes 422 HQ uploads for maximum quality.")
        ),
    ]

    // MARK: LinkedIn (MP4/H.264, ≤15 min, SRT sidecar with the post)

    static let linkedin: [ExportPreset] = [
        ExportPreset(
            id: "linkedin-1080p",
            name: "LinkedIn 1080p (16:9)",
            platform: .linkedin,
            container: .mp4,
            video: .h264(10),
            raster: .fixed(width: 1920, height: 1080),
            aspect: .h16x9,
            audio: .aac(kbps: 192),
            subtitleDefault: .sidecar(.srt),
            faststart: true,
            notes: String(localized: "Max 15 min / 5 GB. Upload the SRT with the post for captions.")
        ),
        ExportPreset(
            id: "linkedin-square",
            name: "LinkedIn Square (1:1)",
            platform: .linkedin,
            container: .mp4,
            video: .h264(10),
            raster: .fixed(width: 1080, height: 1080),
            aspect: .square1x1,
            verticalFill: .centerCrop,
            audio: .aac(kbps: 192),
            subtitleDefault: .burnIn,
            faststart: true,
            notes: String(localized: "1080×1080 feed square — takes more feed space than 16:9.")
        ),
        ExportPreset(
            id: "linkedin-vertical",
            name: "LinkedIn Vertical (9:16)",
            platform: .linkedin,
            container: .mp4,
            video: .h264(10),
            raster: .fixed(width: 1080, height: 1920),
            aspect: .v9x16,
            verticalFill: .centerCrop,
            audio: .aac(kbps: 192),
            subtitleDefault: .burnIn,
            faststart: true,
            notes: String(localized: "Mobile-first vertical. Burned-in subtitles recommended.")
        ),
    ]

    // MARK: Facebook (Meta: ≤30 fps, progressive, width divisible by 16)

    static let facebook: [ExportPreset] = [
        ExportPreset(
            id: "facebook-feed-1080p",
            name: "Facebook Feed 1080p",
            platform: .facebook,
            container: .mp4,
            video: .h264(12),
            raster: .fixed(width: 1920, height: 1080),
            aspect: .h16x9,
            fps: .capAt(30),
            audio: .aac(kbps: 192),
            subtitleDefault: .sidecar(.srt),
            faststart: true,
            notes: String(localized: "Meta caps feed video at 30 fps. Caption sidecars use the name.locale.srt convention (e.g. video.en_US.srt).")
        ),
        ExportPreset(
            id: "facebook-reels",
            name: "Facebook Reels / Stories (9:16)",
            platform: .facebook,
            container: .mp4,
            video: .h264(12),
            raster: .fixed(width: 1080, height: 1920),
            aspect: .v9x16,
            verticalFill: .centerCrop,
            fps: .capAt(30),
            audio: .aac(kbps: 192),
            subtitleDefault: .burnIn,
            faststart: true,
            notes: String(localized: "Vertical 1080×1920, ≤30 fps. Burned-in subtitles recommended for Reels.")
        ),
    ]

    // MARK: Instagram (no caption sidecar exists → burn-in forced)

    static let instagram: [ExportPreset] = [
        ExportPreset(
            id: "instagram-feed-square",
            name: "Instagram Feed (1:1)",
            platform: .instagram,
            container: .mp4,
            video: .h264(8),
            raster: .fixed(width: 1080, height: 1080),
            aspect: .square1x1,
            verticalFill: .centerCrop,
            audio: .aac(kbps: 192),
            subtitleDefault: .burnIn,
            sidecarAllowed: false,
            faststart: true,
            notes: String(localized: "Instagram has no caption upload — subtitles must be burned in.")
        ),
        ExportPreset(
            id: "instagram-feed-45",
            name: "Instagram Feed (4:5)",
            platform: .instagram,
            container: .mp4,
            video: .h264(8),
            raster: .fixed(width: 1080, height: 1350),
            aspect: .v4x5,
            verticalFill: .centerCrop,
            audio: .aac(kbps: 192),
            subtitleDefault: .burnIn,
            sidecarAllowed: false,
            faststart: true,
            notes: String(localized: "1080×1350 portrait — maximum feed footprint.")
        ),
        ExportPreset(
            id: "instagram-reels",
            name: "Instagram Reels (9:16)",
            platform: .instagram,
            container: .mp4,
            video: .h264(8),
            raster: .fixed(width: 1080, height: 1920),
            aspect: .v9x16,
            verticalFill: .centerCrop,
            audio: .aac(kbps: 192),
            subtitleDefault: .burnIn,
            sidecarAllowed: false,
            faststart: true,
            notes: String(localized: "H.264 High L4.2, ≥30 fps. No caption upload — burn subtitles in.")
        ),
    ]

    // MARK: TikTok (no caption sidecar → burn-in forced; >20 Mbps discarded)

    static let tiktok: [ExportPreset] = [
        ExportPreset(
            id: "tiktok-vertical",
            name: "TikTok (9:16)",
            platform: .tiktok,
            container: .mp4,
            video: .h264(12),
            raster: .fixed(width: 1080, height: 1920),
            aspect: .v9x16,
            verticalFill: .centerCrop,
            fps: .capAt(30),
            audio: .aac(kbps: 192),
            subtitleDefault: .burnIn,
            sidecarAllowed: false,
            faststart: true,
            notes: String(localized: "8–15 Mbps VBR sweet spot; files over ~20 Mbps get re-encoded hard. 30 fps constant recommended. No caption upload — burn subtitles in.")
        ),
    ]

    // MARK: X / Twitter

    static let x: [ExportPreset] = [
        ExportPreset(
            id: "x-1080p",
            name: "X 1080p (16:9)",
            platform: .x,
            container: .mp4,
            video: .h264(10),
            raster: .fixed(width: 1920, height: 1080),
            aspect: .h16x9,
            audio: .aac(kbps: 192),
            subtitleDefault: .sidecar(.srt),
            faststart: true,
            notes: String(localized: "≤512 MB / 140 s on free accounts. SRT captions upload via Media Studio.")
        ),
        ExportPreset(
            id: "x-vertical",
            name: "X Vertical (9:16)",
            platform: .x,
            container: .mp4,
            video: .h264(10),
            raster: .fixed(width: 1080, height: 1920),
            aspect: .v9x16,
            verticalFill: .centerCrop,
            audio: .aac(kbps: 192),
            subtitleDefault: .burnIn,
            faststart: true,
            notes: String(localized: "1080×1920 vertical. Burned-in subtitles recommended.")
        ),
    ]

    // MARK: Local / QC deliverables

    static let localQC: [ExportPreset] = [
        ExportPreset(
            id: "qt-qc-c608",
            name: String(localized: "QuickTime QC (ProRes 422 + CC track)"),
            platform: .local,
            container: .mov,
            video: .proRes(.proRes422),
            audio: .pcm24,
            subtitleDefault: .soft(.cea608),
            notes: String(localized: "Broadcast QC deliverable: CEA-608 closed-caption track (c608), toggled in QuickTime Player — not burned in.")
        ),
        ExportPreset(
            id: "mkv-archival",
            name: String(localized: "MKV Archive (subtitle tracks)"),
            platform: .local,
            container: .mkv,
            video: .h264(10),         // used only when "Re-encode video" is on
            audio: .passthrough,
            subtitleDefault: .soft(.srt),
            copyVideo: true,
            notes: String(localized: "By default the source video/audio are copied as-is (no quality loss) with your subtitle tracks embedded as selectable streams. Turn on Re-encode video to transcode to H.264 at a chosen bitrate.")
        ),
        ExportPreset(
            id: "mp4-movtext",
            name: String(localized: "MP4 + selectable subtitles (mov_text)"),
            platform: .local,
            container: .mp4,
            video: .h264(10),
            audio: .aac(kbps: 192),
            subtitleDefault: .soft(.movText),
            faststart: true,
            notes: String(localized: "Soft tx3g subtitle track — selectable in QuickTime, Apple TV and VLC. Most web platforms ignore it; use sidecars there.")
        ),
    ]
}
