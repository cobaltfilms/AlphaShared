import Foundation
import AlphaSubCore

// MARK: - ffmpeg mux passes
//
// Stream-copy container work that AVFoundation can't do: Matroska with
// multiple subtitle tracks, and mov_text (tx3g) soft subs in MP4/MOV.
// Subtitle inputs are temp files produced by the regular SRT/ASS exporters.
// Everything here is `-c copy` + subtitle codec conversion — LGPL-clean.

enum FFmpegMuxer {

    enum MuxError: LocalizedError {
        case ffmpegMissing
        case sourceMissing(String)
        case muxFailed(status: Int32, stderr: String, command: String)

        var errorDescription: String? {
            switch self {
            case .ffmpegMissing:
                return String(localized: "ffmpeg is required for this container but wasn't found. Install the latest AlphaSUB release (which bundles ffmpeg) or install ffmpeg with Homebrew.")
            case .sourceMissing(let path):
                return String(localized: "The source video is no longer available at \(path). Reload the video and try again.")
            case .muxFailed(let status, let stderr, let command):
                // The full reason matters for support: keep the last real
                // stderr lines and the exact invocation.
                let tail = stderr.split(separator: "\n")
                    .filter { !$0.hasPrefix("frame=") }
                    .suffix(8).joined(separator: "\n")
                return String(localized: "Muxing failed (exit \(status)).\n\(tail)\n[command: ffmpeg \(command)]")
            }
        }
    }

    struct SubtitleInput {
        let fileURL: URL
        /// "srt" or "ass" — matches the temp file's format.
        let codec: String
        let language: String
        let title: String
        let isDefault: Bool
    }

    /// Muxes `videoURL`'s streams plus subtitle tracks into a Matroska file.
    /// Video/audio are stream-copied, never re-encoded.
    static func muxMKV(videoURL: URL, subtitles: [SubtitleInput], to outputURL: URL) throws {
        guard FileManager.default.fileExists(atPath: videoURL.path) else {
            throw MuxError.sourceMissing(videoURL.path)
        }
        var args: [String] = ["-y", "-hide_banner", "-nostdin", "-i", videoURL.path]
        for sub in subtitles {
            args += ["-i", sub.fileURL.path]
        }
        args += ["-map", "0:v:0", "-map", "0:a?"]
        for (idx, _) in subtitles.enumerated() {
            args += ["-map", "\(idx + 1):0"]
        }
        args += ["-c", "copy"]
        for (idx, sub) in subtitles.enumerated() {
            args += ["-c:s:\(idx)", sub.codec,
                     "-metadata:s:s:\(idx)", "language=\(iso639_2(sub.language))",
                     "-metadata:s:s:\(idx)", "title=\(sub.title)"]
            args += ["-disposition:s:\(idx)", sub.isDefault ? "default" : "0"]
        }
        args += ["-f", "matroska", outputURL.path]
        try run(args)
    }

    /// Adds a mov_text (tx3g) subtitle track to an already-encoded MP4/MOV,
    /// replacing the file in place.
    static func addMovText(to videoURL: URL, subtitle: SubtitleInput) throws {
        let temp = videoURL.deletingLastPathComponent()
            .appendingPathComponent(".movtext-\(UUID().uuidString).\(videoURL.pathExtension)")
        var args: [String] = [
            "-y", "-hide_banner", "-nostdin",
            "-i", videoURL.path, "-i", subtitle.fileURL.path,
            "-map", "0", "-map", "1:0",
            "-c", "copy", "-c:s", "mov_text",
            "-metadata:s:s:0", "language=\(iso639_2(subtitle.language))",
            "-movflags", "+faststart",
        ]
        args += [temp.path]
        do {
            try run(args)
            _ = try FileManager.default.replaceItemAt(videoURL, withItemAt: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    /// Best-effort BCP-47 → ISO 639-2 for container language tags (MP4
    /// requires 3-letter codes; MKV accepts either but 639-2 is the norm).
    static func iso639_2(_ tag: String) -> String {
        let base = tag.split(separator: "-").first.map(String.init) ?? tag
        if base.count == 3 { return base.lowercased() }
        let locale = Locale(identifier: base)
        if let three = locale.language.languageCode?.identifier(.alpha3) {
            return three
        }
        return base.isEmpty ? "und" : base.lowercased()
    }

    // MARK: Process plumbing

    private static func run(_ args: [String]) throws {
        guard let ffmpeg = FFTool.ffmpeg else { throw MuxError.ffmpegMissing }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = args
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let stderr = String(data: stderrData, encoding: .utf8) ?? ""
            // Full transcript to Console.app for support diagnostics.
            FileHandle.standardError.write(Data("[AlphaSub mux] ffmpeg \(args.joined(separator: " "))\n\(stderr)\n".utf8))
            throw MuxError.muxFailed(status: process.terminationStatus,
                                     stderr: stderr,
                                     command: args.joined(separator: " "))
        }
    }
}
