import Foundation
import AlphaSubCore
import ASDCPBridge

// MARK: - Making routed sources writable
//
// The routed sound writer is deliberately exact: it copies 24-bit samples
// through byte for byte and widens 16-bit ones by a shift, and refuses
// everything else by name. That is the right shape for the thing that
// produces a sound master — but it would make the app refuse a 44.1 kHz
// reference mix or a float stem that any editor would hand over, with nothing
// to do about it but go and convert the file by hand.
//
// So conversion happens HERE, once, before the writer sees anything: the
// bundled ffmpeg resamples and re-quantises into the export's scratch
// directory, and the writer still only ever sees 48 kHz integer PCM. The
// division matters — one place converts, one place writes, and neither
// silently does the other's job.
//
// Conformance is decided by `asdcpb_probe_wav`, which is the SAME parser the
// writer uses. Asking a second implementation "would this be accepted?" is
// how you end up converting files that did not need it and passing through
// files that did.

public enum RoutedSourcePrep {

    public struct WAVFormat: Sendable, Equatable {
        public var channelCount: Int
        public var bitsPerSample: Int
        public var sampleRateHz: Int
        /// Effective format code — 1 is integer PCM, 3 is float. An extensible
        /// (0xFFFE) file is already resolved through its SubFormat GUID, so a
        /// float stem cannot pass for PCM here.
        public var formatTag: Int
        public var frameCount: Int

        /// What the routed writer accepts without conversion.
        public var isWritableAsIs: Bool {
            formatTag == 1 && sampleRateHz == 48000
                && (bitsPerSample == 16 || bitsPerSample == 24)
        }
    }

    public enum PrepError: LocalizedError {
        case unreadable(String, String)
        case ffmpegMissing(String)
        case conversionFailed(String, String)

        public var errorDescription: String? {
            switch self {
            case .unreadable(let name, let reason):
                return String(localized: "“\(name)” could not be read as a WAV: \(reason)")
            case .ffmpegMissing(let name):
                return String(localized: "“\(name)” is not 48 kHz 24-bit PCM and ffmpeg was not found to convert it. Install the latest release, or convert the file to 48 kHz 24-bit PCM yourself.")
            case .conversionFailed(let name, let reason):
                return String(localized: "“\(name)” could not be converted to 48 kHz 24-bit PCM: \(reason)")
            }
        }
    }

    /// Test hook: run against a specific ffmpeg binary.
    public static var ffmpegOverride: String?

    public static func probe(_ url: URL) -> WAVFormat? {
        var channels: Int32 = 0, bits: Int32 = 0, rate: Int32 = 0, tag: Int32 = 0
        var frames: Int64 = 0
        var err = [CChar](repeating: 0, count: 512)
        let status = url.path.withCString {
            asdcpb_probe_wav($0, &channels, &bits, &rate, &tag, &frames, &err, 512)
        }
        guard status == 0, channels > 0 else { return nil }
        return WAVFormat(channelCount: Int(channels), bitsPerSample: Int(bits),
                         sampleRateHz: Int(rate), formatTag: Int(tag),
                         frameCount: Int(frames))
    }

    /// Resolves every source path to one the writer can read, converting the
    /// ones that need it into `scratch`.
    ///
    /// Returns a map from the ORIGINAL path to the path to write from, so the
    /// caller's routing keeps referring to the file the operator chose. Paths
    /// that need no conversion map to themselves; the map is complete, so a
    /// missing key is a bug rather than "no conversion needed".
    public static func prepare(sources: [String], scratch: URL,
                               progress: ((String) -> Void)? = nil) throws -> [String: String] {
        var resolved: [String: String] = [:]
        for path in sources where resolved[path] == nil {
            let url = URL(fileURLWithPath: path)
            let name = url.lastPathComponent
            guard let format = probe(url) else {
                throw PrepError.unreadable(name, String(localized: "not a readable RIFF/WAVE file"))
            }
            if format.isWritableAsIs {
                resolved[path] = path
                continue
            }
            guard let ffmpeg = ffmpegOverride ?? FFTool.ffmpeg else {
                throw PrepError.ffmpegMissing(name)
            }
            progress?(name)
            let converted = scratch.appendingPathComponent(
                "conformed-\(UUID().uuidString)-\(url.deletingPathExtension().lastPathComponent).wav")
            try convert(url, to: converted, ffmpeg: ffmpeg, name: name)
            resolved[path] = converted.path
        }
        return resolved
    }

    /// 48 kHz, 24-bit, channel count and channel ORDER untouched: the routing
    /// addresses channels by index, so a conversion that dropped or reordered
    /// them would silently re-route the mix.
    private static func convert(_ source: URL, to destination: URL,
                                ffmpeg: String, name: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = [
            "-nostdin", "-y",
            "-i", source.path,
            "-map", "0:a:0",
            "-map_metadata", "-1",
            "-c:a", "pcm_s24le",
            "-ar", "48000",
            destination.path,
        ]
        let errors = Pipe()
        process.standardError = errors
        // ffmpeg writes its output to the file; an unread stdout pipe could
        // only ever fill.
        process.standardOutput = FileHandle.nullDevice
        // Read the pipe while it runs: ffmpeg writes progress to stderr, and a
        // long conversion would otherwise fill the buffer and block for ever.
        // Read to its end and joined before `log` is looked at: a
        // readabilityHandler cleared after the exit did not wait for a call
        // still appending to it, and dropped whatever it had not read yet.
        var log = Data()
        do { try process.run() } catch {
            throw PrepError.conversionFailed(name, error.localizedDescription)
        }
        let drain = PipeDrain(errors.fileHandleForReading) { log.append($0) }
        process.waitUntilExit()
        drain.wait()

        guard process.terminationStatus == 0 else {
            let text = String(data: log, encoding: .utf8) ?? ""
            throw PrepError.conversionFailed(name, Self.lastLine(of: text))
        }
        // ffmpeg exits 0 on some failures it only warns about, and a file the
        // writer cannot read is not a conversion.
        guard let format = probe(destination), format.isWritableAsIs else {
            throw PrepError.conversionFailed(
                name, String(localized: "the converted file is still not 48 kHz 24-bit PCM"))
        }
    }

    /// ffmpeg's real complaint is the last non-empty line; the rest is banner.
    private static func lastLine(of text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.last ?? String(localized: "ffmpeg failed")
    }
}
