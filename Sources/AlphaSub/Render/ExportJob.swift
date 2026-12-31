import Foundation
import CoreGraphics
import AlphaSubCore
import AlphaSubUI

// MARK: - Export job

/// Everything the engine needs to render one deliverable. All document state
/// (subtitles, appearance) is *snapshotted* into the job so the export is
/// unaffected by edits made while it runs.
public struct VideoExportJob: Identifiable {
    public var id = UUID()
    public var sourceURL: URL
    public var outputURL: URL
    public var preset: ExportPreset

    /// Track whose cues are burned into the pixels (when the preset's
    /// subtitle mode is `.burnIn`). Bilingual tracks burn both lines.
    public var burnInTrack: Track?
    /// Tracks written as sidecar files next to the video.
    public var sidecarTracks: [Track] = []
    /// Track written as a QuickTime CEA-608 closed-caption (c608) track
    /// (subtitle mode `.soft(.cea608)`, MOV only).
    public var captionTrack: Track?
    /// Tracks embedded as soft-subtitle streams (MKV SRT/ASS tracks, or the
    /// mov_text track for MP4/MOV).
    public var softSubTracks: [Track] = []

    public var appearance = SubtitleAppearance()
    /// Set when the burn-in track came out of a DCP: the export then draws it
    /// through the player's own renderer instead of the viewer's compositor,
    /// which is the only way the two can agree on a package's own look.
    public var dcpOverlayStyle: DCPOverlayStyle?
    /// The CPL's declared stored/active picture areas, for the same reason the
    /// player needs them: a Vposition is a fraction of the ACTIVE picture.
    public var storedPictureSize: CGSize?
    public var activePictureSize: CGSize?
    public var display = SubtitleDisplaySettings()
    public var activeInsets = PlayerMath.ActivePictureInsets()
    /// Seconds subtracted from cue times before lookup (same convention as
    /// playback and DeckLink output).
    public var timecodeOffset: Double = 0
    /// Horizontal pan for `.centerCrop` vertical fills: -1 (left) … 1 (right).
    public var panOffset: Double = 0

    /// Burnt-in timecode window (reference files). nil = no BITC.
    public var bitc: BITCOptions?
    /// Burnt-in watermark text (reference files). nil = no watermark.
    public var watermark: WatermarkOptions?

    /// Direct DCP decode source (arm64 + Grok path). When non-nil, the engine
    /// reads frames from this source instead of opening `sourceURL` with
    /// AVAssetReader. `sourceURL` still carries the extracted audio WAV so
    /// audio-driven mux passes keep working. nil on Intel (proxy path).
    public var dcpSource: DCPExportSource?

    /// The sound a DCP export carries. The engine follows the WAV it is
    /// handed — two channels or six — and this is what the queue row says.
    public var dcpSound: DCPExportSound = .stereoMix
    /// True when the picture comes from the 720p viewing proxy and not from
    /// the DCP's own frames: said in the queue row, because the file is then
    /// 720 lines high whatever the preset is called.
    public var rendersFromProxy = false

    public init(sourceURL: URL, outputURL: URL, preset: ExportPreset) {
        self.sourceURL = sourceURL
        self.outputURL = outputURL
        self.preset = preset
    }
}

/// The sound of a file exported from a DCP.
///
/// A DCP's sound is a 5.1 (or wider) and the export used to carry only the
/// two-channel fold-down made for listening at a desk — a ProRes "master" of
/// a 5.1 feature came out in stereo, and nothing on screen said so.
public enum DCPExportSound: String, Sendable, CaseIterable, Codable {
    /// The fold-down to two channels: centre and surrounds at −3 dB, no LFE.
    case stereoMix
    /// The DCP's six channels, each as it is: L, R, C, LFE, Ls, Rs.
    case surround51

    /// Channels in the file.
    public var channelCount: Int { self == .surround51 ? 6 : 2 }
}

/// Burnt-in timecode window options. The frame counter follows the SOURCE
/// frame rate (before any fps-cap decimation) so the window matches the
/// master frame-for-frame.
public struct BITCOptions {
    public enum Position: String, Codable, CaseIterable { case top, bottom }
    /// Override start timecode. nil = the source's embedded timecode track
    /// (via VideoProbe), falling back to zero.
    public var startTimecode: Timecode?
    public var position: Position = .top

    public init(startTimecode: Timecode? = nil, position: Position = .top) {
        self.startTimecode = startTimecode
        self.position = position
    }
}

public struct WatermarkOptions {
    public enum VerticalPlacement: String, Codable, CaseIterable {
        case top, middle, bottom
        public var displayName: String {
            switch self {
            case .top: return String(localized: "Top")
            case .middle: return String(localized: "Middle")
            case .bottom: return String(localized: "Bottom")
            }
        }
    }
    public enum HorizontalPlacement: String, Codable, CaseIterable {
        case left, center, right
        public var displayName: String {
            switch self {
            case .left: return String(localized: "Left")
            case .center: return String(localized: "Center")
            case .right: return String(localized: "Right")
            }
        }
    }

    public var text: String
    /// 0…1 overlay opacity (density).
    public var opacity: Double
    public var vertical: VerticalPlacement
    public var horizontal: HorizontalPlacement

    public init(text: String = String(localized: "REFERENCE — NOT FOR BROADCAST"),
                opacity: Double = 0.25,
                vertical: VerticalPlacement = .middle,
                horizontal: HorizontalPlacement = .center) {
        self.text = text
        self.opacity = opacity
        self.vertical = vertical
        self.horizontal = horizontal
    }
}

public struct ExportProgress {
    public enum Phase: String { case preparing, encoding, finishing }
    public var phase: Phase
    /// 0…1 across the whole job.
    public var fraction: Double
    /// Encoded frames per second of wall-clock time (0 while preparing).
    public var fps: Double
    public var framesWritten: Int
    public var totalFrames: Int
    /// Optional custom status line (e.g. a DCP authoring phase). When set, the
    /// queue row shows this instead of the frames/fps readout.
    public var label: String?

    public init(phase: Phase, fraction: Double, fps: Double, framesWritten: Int,
                totalFrames: Int, label: String? = nil) {
        self.phase = phase
        self.fraction = fraction
        self.fps = fps
        self.framesWritten = framesWritten
        self.totalFrames = totalFrames
        self.label = label
    }
}

public enum VideoExportError: LocalizedError {
    case sourceUnreadable(String)
    case noVideoTrack
    case codecUnsupported(String)
    case writerFailed(String)
    case cancelled
    /// The sound taken from a DCP for the export could not be read; the
    /// system's own words, when it gave any.
    case soundUnreadable(String?)

    public var errorDescription: String? {
        switch self {
        case .soundUnreadable(let detail):
            let sentence = String(localized: "The sound taken from the DCP could not be read: nothing was exported.")
            return detail.map { "\(sentence) \($0)" } ?? sentence
        case .sourceUnreadable(let m):
            return String(localized: "The source video could not be read. \(m)")
        case .noVideoTrack:
            return String(localized: "The source file contains no video track.")
        case .codecUnsupported(let name):
            return String(localized: "This Mac cannot encode \(name).")
        case .writerFailed(let m):
            return String(localized: "Writing the exported video failed. \(m)")
        case .cancelled:
            return String(localized: "Export cancelled.")
        }
    }
}
