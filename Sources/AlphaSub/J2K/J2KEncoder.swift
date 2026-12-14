import Foundation
import AlphaSubCore

// MARK: - Grok JPEG2000 subprocess encoder
//
// The mirror of `GrokDecoder`, and under the same licence boundary: Grok is
// AGPL-3.0, so `grk_compress` is a bundled SUBPROCESS binary and never linked
// into the app. The Swift here only builds an argv.
//
// Input is planar 16-bit little-endian samples on stdin (`--in-fmt rawl`),
// which is what `ColorPipeline.convertToPlanar` already produces: X plane,
// then Y, then Z, `bitDepth` significant bits in each 16-bit sample. That was
// verified against the tool rather than assumed — grok's raw reader is planar,
// not interleaved, and feeding it interleaved data produces a picture that
// decodes without error and is wrong.
//
// Output goes to a FILE, never stdout, which is what makes writing a whole
// frame into the pipe safe: the child never blocks on an output pipe nobody
// is draining, so there is no deadlock to avoid.

public struct J2KEncoder: Sendable {

    public enum EncodeError: LocalizedError {
        case encoderMissing
        case encodeFailed(String)
        case sourceSizeMismatch(expected: Int, got: Int)
        case overBudget(bytes: Int, limit: Int)

        public var errorDescription: String? {
            switch self {
            case .encoderMissing:
                return String(localized: "The Grok JPEG2000 encoder (grk_compress) wasn't found. It ships with the app; reinstall the latest release, or install it with `brew install grokj2k`.")
            case .encodeFailed(let m):
                return String(localized: "JPEG2000 encode failed: \(m)")
            case .sourceSizeMismatch(let expected, let got):
                return String(localized: "The frame is \(got) bytes but the picture size needs \(expected).")
            case .overBudget(let bytes, let limit):
                let bytesText = "\(bytes)", limitText = "\(limit)"
                return String(localized: "A frame came out at \(bytesText) bytes, over its \(limitText)-byte budget.")
            }
        }
    }

    /// Test/override hook: an explicit path to `grk_compress`.
    public var binaryOverride: String?
    /// Threads per frame, passed as `-H`. Unlike the decoder — where the cost
    /// is the process, not the entropy coding — encoding really does scale:
    /// a 2K DCI frame takes ~56 ms at 8 threads. Parallelism across frames
    /// still beats parallelism within one — by far: the transcoder runs one
    /// single-threaded process per core (see `concurrentFrames`).
    public var threadCount: Int
    public var qualityOfService: QualityOfService
    /// The picture's data rate, in bits per second. DCI's 250 Mb/s is both
    /// the default and the ceiling: asking for more still gets 250.
    public var bitRate: Int

    public init(binaryOverride: String? = nil,
                threadCount: Int = 4,
                qualityOfService: QualityOfService = .userInitiated,
                bitRate: Int = DCIFrameRate.maximumBitRate) {
        self.binaryOverride = binaryOverride
        self.threadCount = max(1, threadCount)
        self.qualityOfService = qualityOfService
        self.bitRate = min(max(1, bitRate), DCIFrameRate.maximumBitRate)
    }

    public var resolvedBinary: String? {
        if let binaryOverride { return binaryOverride }
        if let bundled = Self.bundledPath() { return bundled }
        for dir in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/opt/local/bin"] {
            let p = "\(dir)/grk_compress"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    public var isAvailable: Bool { resolvedBinary != nil }

    private static func bundledPath() -> String? {
        let fm = FileManager.default
        for root in AppPaths.bundledToolRoots {
            let p = root.appendingPathComponent("grok/grk_compress")
            if fm.isExecutableFile(atPath: p.path) { return p.path }
        }
        return nil
    }

    // MARK: Arguments

    /// Bytes one frame of `profile` may take at this encoder's data rate.
    public func frameBudget(for profile: DCIProfile) -> Int {
        profile.frameRate.frameBytes(atBitRate: bitRate)
    }

    /// The compression ratio Grok's `-r` needs for a codestream of `budget`
    /// bytes: the frame's significant bits over the budget's. Grok counts
    /// `bitDepth` bits a sample, not the 16 they travel in.
    public func compressionRatio(for profile: DCIProfile, budget: Int) -> Double {
        let (w, h) = profile.size
        let bits = Double(w * h * 3 * profile.bitDepth)
        return max(1, bits / (8 * Double(max(1, budget))))
    }

    /// The argv for one DCI-profile encode, without the input — that arrives
    /// on stdin. `budget` overrides the frame's byte target; nil is the
    /// encoder's own data rate.
    ///
    /// Grok's cinema flags (`-w` / `-x`) are not used, because they cannot
    /// run below the ceiling: they rate-control to 250 Mb/s over the frame
    /// rate they are given, ignore `-r` entirely, and read that rate as a
    /// whole number, so 30.5 fps is budgeted as 30 and comes out 16 KB over
    /// (measured against Grok 20.3.7, 2026-09-10). What they set is spelled
    /// out here instead, and the codestream matches theirs marker for marker:
    /// Rsiz 3 / 4, the 9-7 wavelet (`-I`), five decompositions at 2K and six
    /// at 4K, 32x32 code blocks, 256x256 precincts with 128x128 at the lowest
    /// resolution, CPRL, one tile-part per component, and TLM. Grok adds the
    /// Profile-4 progression-order change itself when Rsiz says 4. `-Z` is
    /// only honoured without the cinema flags — the other reason they are gone.
    public func arguments(for profile: DCIProfile, output: URL, budget: Int? = nil) -> [String] {
        let (w, h) = profile.size
        let decompositions = profile.isFourK ? 6 : 5
        let precincts = Array(repeating: "[256,256]", count: decompositions) + ["[128,128]"]
        let ratio = compressionRatio(for: profile, budget: budget ?? frameBudget(for: profile))
        return [
            "--in-fmt", "rawl",
            "-F", "\(w),\(h),3,\(profile.bitDepth),u",
            "-o", output.path,
            "-Z", profile.isFourK ? "4" : "3",
            "-I",
            "-n", String(decompositions + 1),
            "-b", "32,32",
            "-c", precincts.joined(separator: ","),
            "-p", "CPRL",
            "-u", "C",
            "-X",
            "-r", String(format: "%.4f", ratio),
            "-H", String(threadCount),
        ]
    }

    // MARK: Encoding

    /// Encodes one frame of planar samples into a JPEG2000 codestream at
    /// `output`. `planar` is `3 * width * height` `UInt16` values: X, then Y,
    /// then Z.
    ///
    /// Returns the codestream's size in bytes, which is never over the
    /// frame's budget.
    @discardableResult
    public func encode(planar: Data, profile: DCIProfile, to output: URL) throws -> Int {
        guard let binary = resolvedBinary else { throw EncodeError.encoderMissing }
        let (w, h) = profile.size
        let expected = w * h * 3 * MemoryLayout<UInt16>.size
        guard planar.count == expected else {
            throw EncodeError.sourceSizeMismatch(expected: expected, got: planar.count)
        }

        // Grok's rate control aims AT its target and lands either side of it:
        // on a real ProRes master, 6 to 14 bytes over the 24 fps ceiling on
        // some frames (2026-09-10). Over is what DCI forbids, so a frame that
        // misses is encoded again, aimed under by what it missed and a little
        // more. One retry is the rule; four is a bound, not an expectation.
        let budget = frameBudget(for: profile)
        var target = budget
        var bytes = 0
        for _ in 0..<4 {
            bytes = try runOnce(binary: binary, planar: planar,
                                arguments: arguments(for: profile, output: output, budget: target),
                                output: output)
            if bytes <= budget { return bytes }
            target -= (bytes - budget) + max(64, budget / 1000)
            if target < 1 { break }
        }
        throw EncodeError.overBudget(bytes: bytes, limit: budget)
    }

    /// One `grk_compress` run: the frame on stdin, the codestream to `output`.
    private func runOnce(binary: String, planar: Data, arguments: [String], output: URL) throws -> Int {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        process.qualityOfService = qualityOfService

        let input = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        // A grk_compress that dies before reading the frame must turn the
        // write into EPIPE (handled below), not SIGPIPE, which would end the
        // app. This descriptor only.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        try process.run()

        // Drain stderr on a separate queue. Grok is quiet on a clean encode,
        // but a warning long enough to fill the pipe buffer would otherwise
        // block the child while we are still writing its input, and both ends
        // would wait for the other forever.
        //
        // The group is not optional: reading the collector without waiting for
        // the drain to finish is a race that loses the message exactly when
        // there is one — the failing encode reports "exited with status 1" and
        // throws away the line saying why.
        let stderrData = UnsafeErrorCollector()
        let drain = DispatchGroup()
        drain.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrData.set(errors.fileHandleForReading.readDataToEndOfFile())
            drain.leave()
        }

        do {
            try planar.withUnsafeBytes { raw in
                try input.fileHandleForWriting.write(contentsOf: raw)
            }
        } catch {
            // A child that died early turns the write into EPIPE. Its own
            // stderr says why, and that is the message worth reporting.
            process.waitUntilExit()
            drain.wait()
            throw EncodeError.encodeFailed(stderrData.text(fallback: error.localizedDescription))
        }
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        drain.wait()

        guard process.terminationStatus == 0 else {
            throw EncodeError.encodeFailed(stderrData.text(
                fallback: String(localized: "grk_compress exited with status \(Int(process.terminationStatus)).")))
        }

        let size = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int) ?? nil
        guard let bytes = size, bytes > 0 else {
            throw EncodeError.encodeFailed(stderrData.text(
                fallback: String(localized: "The encoder produced no codestream.")))
        }
        return bytes
    }

    /// The same, returning the codestream rather than leaving it on disk.
    public func encode(planar: Data, profile: DCIProfile) throws -> Data {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphadcp-j2k", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let out = tmp.appendingPathComponent("\(UUID().uuidString).j2c")
        defer { try? FileManager.default.removeItem(at: out) }
        try encode(planar: planar, profile: profile, to: out)
        return try Data(contentsOf: out)
    }
}

/// A one-shot box for the stderr a background read produces, so the writing
/// thread can pick it up after `waitUntilExit`.
private final class UnsafeErrorCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ d: Data) { lock.lock(); data = d; lock.unlock() }

    func text(fallback: String) -> String {
        lock.lock(); let d = data; lock.unlock()
        let s = String(data: d, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return s.isEmpty ? fallback : s
    }
}
