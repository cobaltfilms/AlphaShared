import Foundation

// MARK: - ffmpeg / ffprobe discovery

/// Locates ffmpeg/ffprobe for the modules that shell out to them (MKV import,
/// audio extraction, video export/muxing). Lives in Core so App, Transcription
/// and Render share one copy.
public enum FFTool {
    private static let searchDirs = [
        "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/opt/local/bin", "/bin"
    ]

    /// Subdirectory inside the app bundle (or SPM resource bundle) where an
    /// optional bundled ffmpeg/ffprobe lives. See
    /// `Sources/AlphaSubToolBinaries/Resources/ffmpeg/README.md`.
    private static let bundledSubdir = "ffmpeg"

    /// Returns the absolute path of a bundled `name` (e.g. "ffmpeg") if one
    /// is present in the app bundle's Resources, otherwise `nil`.
    ///
    /// When AlphaSub is run via `swift build`, resources live next to the
    /// executable or inside the SPM-generated resource bundle; when packaged
    /// they live under `Contents/Resources`. We probe all of those.
    private static func bundledPath(_ name: String) -> String? {
        let fm = FileManager.default
        let rel = "\(bundledSubdir)/\(name)"
        for root in AppPaths.bundledToolRoots {
            let p = root.appendingPathComponent(rel)
            if fm.isExecutableFile(atPath: p.path) { return p.path }
        }
        return nil
    }

    /// Resolves `name` (e.g. "ffmpeg", "ffprobe") to an absolute path.
    ///
    /// Resolution order:
    ///   1. Bundled copy in the app bundle's Resources (see
    ///      `Resources/ffmpeg/`), so AlphaSub works without a Homebrew ffmpeg.
    ///   2. Well-known Homebrew/system directories.
    ///   3. `which` (honours the user's PATH).
    ///
    /// No longer `~/Library/Application Support/AlphaSub/ffmpeg/`: the
    /// retired FFmpegInstaller dropped an unverified download there, with its
    /// quarantine stripped, and anything that can write to that user folder
    /// could have it run (security review 2026-12-01, M7). Whatever is still
    /// in it is left alone on disk and never executed.
    public static func path(_ name: String) -> String? {
        for candidate in fixedCandidates(name)
        where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        // Fall back to `which` (honours the user's PATH).
        let which = Process()
        which.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        which.arguments = [name]
        let pipe = Pipe()
        which.standardOutput = pipe
        which.standardError = FileHandle.nullDevice
        // Read before waiting, so the answer never has to fit in the pipe
        // (see MXFProbe.probe) — and only once `which` is really running: a
        // pipe no process ever wrote to has no end to read up to.
        guard (try? which.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        which.waitUntilExit()
        if which.terminationStatus == 0,
           let out = String(data: data, encoding: .utf8)?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !out.isEmpty {
            return out
        }
        return nil
    }

    /// Every fixed location `path(_:)` tries, in order, before `which`.
    static func fixedCandidates(_ name: String) -> [String] {
        (bundledPath(name).map { [$0] } ?? []) + searchDirs.map { "\($0)/\(name)" }
    }

    public static var ffmpeg: String? { path("ffmpeg") }
    public static var ffprobe: String? { path("ffprobe") }
}
