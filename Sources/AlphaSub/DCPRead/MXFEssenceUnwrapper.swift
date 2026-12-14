import Foundation
import AlphaSubCore

/// Unwraps a DCP essence MXF back into the files that went into it: picture as
/// a JPEG 2000 frame sequence, sound as WAV, subtitles as their ST 428-7 XML
/// plus the fonts and PNGs the document references.
///
/// This is a delivery and QC operation, not playback — the app reads essence
/// directly for that. It exists because "send me the subtitle XML out of this
/// package" and "give me the reel as frames" are things labs are asked for
/// weekly, and the alternative is a command line and a manual.
///
/// The work is done by the bundled `asdcp-unwrap` (asdcplib), which already
/// ships for ClairMeta validation and encrypted-sound decryption — the same
/// binary, driven the same way `DCPMediaExtractor.decryptSoundMXF` drives it.
public enum MXFEssenceUnwrapper {

    public enum UnwrapError: LocalizedError {
        case toolMissing
        case notAFile
        case failed(String)
        case cancelled
        case wroteNothing

        public var errorDescription: String? {
            switch self {
            case .toolMissing:
                // On an Intel Mac the tool is present but arm64-only — the
                // bundled build comes from an Apple Silicon release machine.
                // Saying "missing" there sends the user looking for a broken
                // download; naming the real cause points at the one thing that
                // actually fixes it.
                #if arch(x86_64)
                return String(localized: "AlphaSUB bundles asdcp-unwrap for Apple Silicon only, so it cannot run on this Intel Mac. Install asdcplib (\"brew install asdcplib\") and AlphaSUB will use that copy.")
                #else
                return String(localized: "The bundled asdcp-unwrap tool is missing from this build.")
                #endif
            case .notAFile:
                return String(localized: "That is not a readable MXF file.")
            case .failed(let detail):
                return String(localized: "Unwrapping the MXF failed. \(detail)")
            case .cancelled:
                return String(localized: "Unwrapping was cancelled.")
            case .wroteNothing:
                return String(localized: "The MXF unwrapped to nothing — it may contain no essence this tool can read.")
            }
        }
    }

    /// Where `asdcp-unwrap` lives: the bundled copy first, then a Homebrew
    /// install for a development machine. Same resolution order as
    /// `DCPMediaExtractor`, deliberately — two answers to "where is the tool"
    /// is one too many.
    public static func resolvedTool(override: String? = nil) -> String? {
        if let override { return override }
        if let dir = DCPValidator.bundledAsdcpDirectory() {
            return dir + "/asdcp-unwrap"
        }
        for candidate in ["/opt/homebrew/bin/asdcp-unwrap", "/usr/local/bin/asdcp-unwrap"]
        where ExecutableArchitecture.canExecute(atPath: candidate) {
            return candidate
        }
        return nil
    }

    /// The directory an unwrap of `mxf` should write into by default: beside
    /// the package, named after the asset. Beside rather than inside — a
    /// package with extra files in it is no longer the package that was
    /// validated.
    public static func defaultDestination(for mxf: URL, packageRoot: URL? = nil) -> URL {
        let base = (packageRoot ?? mxf.deletingLastPathComponent()).deletingLastPathComponent()
        return base.appendingPathComponent(mxf.deletingPathExtension().lastPathComponent + " unwrapped",
                                           isDirectory: true)
    }

    /// Unwraps `mxf` into `destination`, creating it if needed, and returns the
    /// files written.
    ///
    /// `contentKey` is the 16-byte AES key for encrypted (429-6) essence.
    ///
    /// The tool writes the main essence to the path it is given, but ancillary
    /// assets — the fonts and PNGs a subtitle document references — go to the
    /// WORKING DIRECTORY under their own asset UUIDs, which is the DCP naming
    /// convention. So the process runs *in* the destination, and everything it
    /// produced is collected afterwards rather than assumed.
    @discardableResult
    public static func unwrap(mxf: URL,
                              into destination: URL,
                              contentKey: Data? = nil,
                              toolOverride: String? = nil,
                              isCancelled: () -> Bool = { false }) throws -> [URL] {
        guard FileManager.default.isReadableFile(atPath: mxf.path) else {
            throw UnwrapError.notAFile
        }
        guard let tool = resolvedTool(override: toolOverride) else {
            throw UnwrapError.toolMissing
        }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let stem = mxf.deletingPathExtension().lastPathComponent
        let before = Set(contents(of: destination))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.currentDirectoryURL = destination
        var arguments: [String] = []
        if let contentKey {
            arguments += ["-k", contentKey.map { String(format: "%02x", $0) }.joined()]
        }
        // A relative prefix: the tool resolves it against the working
        // directory, which is where the ancillary assets land anyway.
        // A file named "-x.mxf" gives the stem "-x", which the tool would
        // read as an option (security review 2026-12-01, L8): "./-x" is the
        // same file to it and cannot be one.
        arguments += [mxf.path, stem.hasPrefix("-") ? "./" + stem : stem]
        process.arguments = arguments

        // Nothing reads the tool's stdout, so it goes nowhere rather than into
        // a pipe that fills; stderr is drained on its own thread while the
        // tool runs. A tool that writes more than the pipe holds (512 bytes
        // on a Mac short of kernel pipe memory) otherwise stops mid-write and
        // the unwrap waits for it for ever — see MXFProbe.probe.
        //
        // Only stderr's last 64 KB is kept (its last lines are all that is
        // shown), and cancellation is polled while the tool runs: it used to
        // be checked only once the tool had exited, so a tool stuck on a
        // crafted file could not be stopped (security review 2026-12-02,
        // L-1). There is no timeout — a feature reel takes minutes.
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        let errorTail = OutputTail(errors.fileHandleForReading, keeping: 64 << 10)
        var cancelled = false
        var terminatedAt: Date?
        while exited.wait(timeout: .now() + .milliseconds(200)) == .timedOut {
            if !cancelled, isCancelled() {
                cancelled = true
                terminatedAt = Date()
                process.terminate()
            }
            // A tool that ignores SIGTERM is killed after a grace period.
            if let since = terminatedAt, Date().timeIntervalSince(since) > killGraceSeconds {
                kill(process.processIdentifier, SIGKILL)
                terminatedAt = nil
            }
        }
        let errorOutput = errorTail.finish()
        if cancelled || isCancelled() { throw UnwrapError.cancelled }

        let written = Set(contents(of: destination)).subtracting(before)
        guard process.terminationStatus == 0 else {
            let tail = String(data: errorOutput, encoding: .utf8)?
                .split(separator: "\n").suffix(3).joined(separator: " ") ?? ""
            throw UnwrapError.failed(tail)
        }
        guard !written.isEmpty else { throw UnwrapError.wroteNothing }

        // A subtitle document comes out with no extension because the prefix is
        // taken literally. Nothing opens a file called "SUB_xyz"; give it the
        // one it deserves. Picture frames (.j2c) and sound (.wav) are already
        // named by the tool.
        var results: [URL] = []
        for url in written.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if url.pathExtension.isEmpty, url.lastPathComponent == stem, isXML(url) {
                let renamed = url.appendingPathExtension("xml")
                try? FileManager.default.removeItem(at: renamed)
                if (try? FileManager.default.moveItem(at: url, to: renamed)) != nil {
                    results.append(renamed)
                    continue
                }
            }
            results.append(url)
        }
        return results
    }

    /// How long a cancelled tool has to exit after SIGTERM before SIGKILL.
    static let killGraceSeconds: TimeInterval = 3

    /// Drains a pipe to EOF on its own thread, keeping only its last bytes.
    final class OutputTail: @unchecked Sendable {
        private var data = Data()
        private let done = DispatchSemaphore(value: 0)

        init(_ handle: FileHandle, keeping limit: Int) {
            let thread = Thread { [self] in
                // A pool per chunk: `availableData` is autoreleased, and the
                // thread's own pool would keep every chunk until EOF.
                while autoreleasepool(invoking: { () -> Bool in
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else { return false }
                    data.append(chunk)
                    if data.count > 2 * limit { data = data.suffix(limit) }
                    return true
                }) {}
                if data.count > limit { data = data.suffix(limit) }
                done.signal()
            }
            thread.start()
        }

        /// Waits for EOF and returns what was kept.
        func finish() -> Data {
            done.wait()
            return data
        }
    }

    private static func contents(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory,
                                                      includingPropertiesForKeys: nil)) ?? []
    }

    private static func isXML(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 512) else { return false }
        return MXFKLVReader.isSubtitleXMLHead(head)
    }
}
