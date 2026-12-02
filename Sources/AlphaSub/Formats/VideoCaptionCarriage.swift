import Foundation
import AlphaSubCore

// MARK: - Captions inside video files
//
// One entry point over the two carriers, chosen by file extension: H.264 SEI in
// MP4/MOV, and an ST 436 ANC track in MXF OP1a.

public enum VideoCaptionCarriage {

    public static let fileExtensions = ["mp4", "m4v", "mov", "mxf"]

    public static func supports(_ url: URL) -> Bool { fileExtensions.contains(url.pathExtension.lowercased()) }

    private static func isMXF(_ url: URL) -> Bool { url.pathExtension.lowercased() == "mxf" }

    /// Frame count and rate of the video, to line cue times up with the picture.
    public static func info(of url: URL) throws -> (frames: Int, rate: FrameRate) {
        isMXF(url) ? try MXFCaptionCarriage.info(of: url) : try H264CaptionCarriage.info(of: url)
    }

    /// The timecode of the picture's first frame, assuming it begins on an hour (or at zero)
    /// when the cues sit beyond the picture's own length, as 01:00:00:00 programmes do.
    public static func inferredStart(for track: Track, in info: (frames: Int, rate: FrameRate)) -> Timecode {
        let rate = info.rate
        let first = track.subtitles.map {
            $0.startTime.frameRate == rate ? $0.startTime.totalFrames
                : Timecode.fromSeconds($0.startTime.seconds, frameRate: rate, rounding: .nearest).totalFrames
        }.min() ?? 0
        guard first >= Int64(info.frames) else { return Timecode(totalFrames: 0, frameRate: rate) }
        let framesPerHour = Int64(3600 * rate.nominalFPS)
        return Timecode(totalFrames: first / framesPerHour * framesPerHour, frameRate: rate)
    }

    public static func embed(_ track: Track, from source: URL, to destination: URL, startTimecode: Timecode?,
                             include608: Bool = true, include708: Bool = true) throws {
        if isMXF(source) {
            try MXFCaptionCarriage.embed(track, from: source, to: destination, startTimecode: startTimecode,
                                         include608: include608, include708: include708)
        } else {
            try H264CaptionCarriage.embed(track, from: source, to: destination, startTimecode: startTimecode,
                                          include608: include608, include708: include708)
        }
    }

    public static func extract(from url: URL, startTimecode: Timecode?, language: LanguageCode? = nil) throws -> [Track] {
        isMXF(url) ? try MXFCaptionCarriage.extract(from: url, startTimecode: startTimecode, language: language)
                   : try H264CaptionCarriage.extract(from: url, startTimecode: startTimecode, language: language)
    }
}
