import Foundation
import CoreVideo
import AlphaSubCore

// MARK: - ffmpeg raw-frame pipe sink
//
// Encode path for codecs AVFoundation cannot write (DNxHD/DNxHR): composed
// BGRA frames stream to ffmpeg's stdin as rawvideo; audio comes from the
// source file as ffmpeg's second input (never piped), so A/V stay aligned
// with one process and no interleaving logic. ffmpeg's `dnxhd` encoder is
// LGPL — no GPL components are invoked (see scripts/build-ffmpeg-lgpl.sh).

final class FFmpegPipeSink {

    enum PipeError: LocalizedError {
        case ffmpegMissing
        case launchFailed(String)
        case encodeFailed(status: Int32, stderr: String)

        var errorDescription: String? {
            switch self {
            case .ffmpegMissing:
                return String(localized: "ffmpeg is required for this codec but wasn't found. Install the latest AlphaSUB release (which bundles ffmpeg) or install ffmpeg with Homebrew.")
            case .launchFailed(let m):
                return String(localized: "Could not start the ffmpeg encoder. \(m)")
            case .encodeFailed(let status, let stderr):
                let tail = stderr.split(separator: "\n").suffix(4).joined(separator: "\n")
                return String(localized: "ffmpeg encoding failed (exit \(status)).\n\(tail)")
            }
        }
    }

    private let process = Process()
    private let stdinPipe = Pipe()
    private let stderrPipe = Pipe()
    private let stderrLog = PipeAccumulator()
    private var stderrDrain: PipeDrain?
    private let bytesPerFrame: Int
    private let width: Int
    private let height: Int

    init(job: VideoExportJob, outputSize: CGSize, fps: Double, hasAudio: Bool) throws {
        guard let ffmpeg = FFTool.ffmpeg else { throw PipeError.ffmpegMissing }

        width = Int(outputSize.width)
        height = Int(outputSize.height)
        bytesPerFrame = width * height * 4

        var args: [String] = [
            "-y", "-hide_banner", "-nostdin",
            // Input 0: composed frames on stdin.
            "-f", "rawvideo", "-pix_fmt", "bgra",
            "-s", "\(width)x\(height)", "-r", ffRate(fps),
            "-i", "pipe:0",
        ]
        if hasAudio {
            args += ["-i", job.sourceURL.path, "-map", "0:v:0", "-map", "1:a:0"]
        } else {
            args += ["-map", "0:v:0"]
        }

        switch job.preset.video.codec {
        case .proRes4444XQ:
            // AVFoundation rejects "ap4x"; ffmpeg's prores_ks profile 5 is
            // the LGPL 4444 XQ encoder.
            args += ["-c:v", "prores_ks", "-profile:v", "5", "-pix_fmt", "yuv444p10le"]
        default:
            guard let profile = job.preset.video.dnxProfile else {
                throw VideoExportError.codecUnsupported(job.preset.video.codec.displayName)
            }
            args += ["-c:v", "dnxhd"]
            if profile.isHR {
                args += ["-profile:v", profile.rawValue, "-pix_fmt", pixelFormat(for: profile)]
            } else {
                // DNxHD proper: fixed bitrate ladder, 8-bit 4:2:2, 1080/720 rasters only.
                let mbps = profile.rawValue.split(separator: "_").last.flatMap { Int($0) } ?? 120
                args += ["-b:v", "\(mbps)M", "-pix_fmt", "yuv422p"]
            }
        }

        if hasAudio {
            args += ["-c:a", "pcm_s24le", "-ar", "48000"]
        }

        args += ["-f", job.preset.container == .mxf ? "mxf" : "mov", job.outputURL.path]

        try? FileManager.default.removeItem(at: job.outputURL)
        configure(tool: ffmpeg, arguments: args)
    }

    /// Test seam: any tool in ffmpeg's place, fed frames of `width`×`height`.
    init(tool: String, arguments: [String], width: Int, height: Int) {
        self.width = width
        self.height = height
        bytesPerFrame = width * height * 4
        configure(tool: tool, arguments: arguments)
    }

    private func configure(tool: String, arguments: [String]) {
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = stdinPipe
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice
        // A write to an ffmpeg that has died returns EPIPE instead of raising
        // SIGPIPE, whose default action ends the app in the middle of an
        // export. This descriptor only: the rest of the process is untouched.
        _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    private func ffRate(_ fps: Double) -> String {
        // Exact rational forms for the NTSC family; plain decimal otherwise.
        switch fps {
        case 23.9...23.99: return "24000/1001"
        case 29.9...29.99: return "30000/1001"
        case 59.9...59.99: return "60000/1001"
        default:
            return fps == fps.rounded() ? String(Int(fps)) : String(fps)
        }
    }

    private func pixelFormat(for profile: DNxProfile) -> String {
        switch profile {
        case .dnxhrLB, .dnxhrSQ, .dnxhrHQ: return "yuv422p"
        case .dnxhrHQX: return "yuv422p10le"
        case .dnxhr444: return "yuv444p10le"
        default: return "yuv422p"
        }
    }

    func start() throws {
        do {
            try process.run()
        } catch {
            throw PipeError.launchFailed(error.localizedDescription)
        }
        // Read on a thread of its own to the end, and joined in `finish`:
        // a readabilityHandler cleared there did not wait for a call still
        // appending, and `finish` then appended the rest at the same time.
        let log = stderrLog
        stderrDrain = PipeDrain(stderrPipe.fileHandleForReading) { log.append($0) }
    }

    /// Writes one composed frame. Blocking write gives natural backpressure
    /// against the encoder. Row padding is stripped so exactly width×4 bytes
    /// per row reach the pipe.
    func append(_ pixelBuffer: CVPixelBuffer) throws {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw VideoExportError.writerFailed("frame buffer unreadable")
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let rowBytes = width * 4
        let handle = stdinPipe.fileHandleForWriting
        do {
            if bytesPerRow == rowBytes {
                let data = Data(bytesNoCopy: base, count: bytesPerFrame, deallocator: .none)
                try handle.write(contentsOf: data)
            } else {
                var frame = Data(capacity: bytesPerFrame)
                for row in 0..<height {
                    frame.append(Data(bytesNoCopy: base.advanced(by: row * bytesPerRow),
                                      count: rowBytes, deallocator: .none))
                }
                try handle.write(contentsOf: frame)
            }
        } catch {
            throw failure(writing: error)
        }
    }

    /// A frame could not be written: ffmpeg has gone (EPIPE) or is going.
    /// Its exit status and the end of its stderr say why; "broken pipe" does
    /// not, and the caller's error path only cancels. Closing stdin first
    /// lets an ffmpeg that is somehow still alive reach its end and exit.
    private func failure(writing error: Error) -> Error {
        try? stdinPipe.fileHandleForWriting.close()
        process.waitUntilExit()
        stderrDrain?.wait()
        guard process.terminationStatus != 0 else { return error }
        return PipeError.encodeFailed(status: process.terminationStatus,
                                      stderr: stderrLog.string ?? "")
    }

    func cancel() {
        try? stdinPipe.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }

    func finish() throws {
        try? stdinPipe.fileHandleForWriting.close()
        process.waitUntilExit()
        stderrDrain?.wait()
        guard process.terminationStatus == 0 else {
            throw PipeError.encodeFailed(
                status: process.terminationStatus,
                stderr: stderrLog.string ?? "")
        }
    }
}
