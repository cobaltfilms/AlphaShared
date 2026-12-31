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
        /// One colour component, not the frame: `bytes` is that component's
        /// size and `limit` DCI's ceiling for one component.
        case componentOverBudget(bytes: Int, limit: Int)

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
            case .componentOverBudget(let bytes, let limit):
                let bytesText = "\(bytes)", limitText = "\(limit)"
                return String(localized: "One colour component of a frame came out at \(bytesText) bytes, over the DCI ceiling of \(limitText) bytes for a component.")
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
    /// frame's budget, and no colour component of which is over DCI's own
    /// 200 Mb/s (see `componentBudget`) — as far as the codestream can be
    /// read: one that is not laid out as a cinema codestream is answered
    /// for by its size alone (see `componentBytes`), and logged once.
    ///
    /// `stopWhen` is asked before each encode after the first: a frame that
    /// misses a ceiling is encoded again, up to six times, and a cancelled
    /// export used to wait for all of them. True ends it there with
    /// `CancellationError` — the caller, who asked, knows why.
    @discardableResult
    public func encode(planar: Data, profile: DCIProfile, to output: URL,
                       stopWhen: (() -> Bool)? = nil) throws -> Int {
        try encode(planar: planar, profile: profile, to: output,
                   componentLimit: componentBudget(for: profile), stopWhen: stopWhen)
    }

    /// `encode` with the component ceiling given: the tests set it a few
    /// bytes under what the tool makes of a frame, which is the miss a
    /// feature showed at 24 fps and cannot be had on demand.
    @discardableResult
    func encode(planar: Data, profile: DCIProfile, to output: URL, componentLimit: Int,
                stopWhen: (() -> Bool)? = nil) throws -> Int {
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
        // more. One retry is the rule for a frame a few bytes over; six is
        // a bound, not an expectation.
        //
        // The component ceiling is the second thing a frame can miss, and
        // `-r` says nothing about it. Grok holds each component to 1,041,666
        // bytes whenever Rsiz names a cinema profile — the 24 fps figure, at
        // every frame rate, and with the same either-side landing. So a frame
        // that lives in one component (black and white, or close to it) came
        // out 3 to 11 bytes over at 24 fps on 49 frames of a feature, and at
        // 25, 30 or 48 fps would be 4 to 25 % over on every dense frame
        // (measured against Grok 20.4.25, 2026-12-30). Such a frame is aimed
        // lower as a whole until its largest component fits: one more encode
        // at 24 fps, two as a rule at the other rates and up to four for a
        // frame that is partly in colour (150 synthetic frames, 25 to 60
        // fps: 29 took one encode, 95 two, 24 three, 2 four). The first
        // frame that fits is kept, so such a frame can end a few percent
        // under what it could have had; that was measured at 0.1 dB on
        // film-like grain and is the price of not encoding it yet again.
        let budget = frameBudget(for: profile)
        // What a component is aimed at once it has missed: half a percent
        // under, because the other components give way first and leave it
        // more than its share of the smaller frame.
        let componentAim = componentLimit - max(64, componentLimit / 200)
        var target = budget
        var bytes = 0
        var largest = 0
        var componentMisses = 0
        for attempt in 0..<6 {
            // Between two tries of one frame, not before the first: whoever
            // starts a frame has just looked.
            if attempt > 0, stopWhen?() == true { throw CancellationError() }
            bytes = try runOnce(binary: binary, planar: planar,
                                arguments: arguments(for: profile, output: output, budget: target),
                                output: output)
            if let components = Self.componentBytes(ofCodestreamAt: output) {
                largest = components.max() ?? 0
            } else {
                largest = 0
                _ = Self.unreadableCodestreamLogged
            }
            let overFrame = bytes - budget
            let overComponent = largest - componentLimit
            if overFrame <= 0 && overComponent <= 0 { return bytes }

            var next = target
            if overFrame > 0 {
                next = target - (overFrame + max(64, budget / 1000))
            }
            if overComponent > 0 {
                componentMisses += 1
                let aim: Int
                switch componentMisses {
                case 1:
                    // The component keeps its share of a smaller frame.
                    aim = Int(Double(bytes) * Double(componentAim) / Double(largest))
                case 2:
                    // It kept more than its share: the others shrank first.
                    aim = bytes - 4 * (largest - componentAim)
                default:
                    // A frame no larger than the limit holds no component
                    // over it.
                    aim = componentAim
                }
                next = min(next, max(aim, componentAim))
            }
            // Always down, whatever the arithmetic above made of an odd frame.
            if next >= target { next = target - max(64, budget / 1000) }
            target = next
            if target < 1 { break }
        }
        if bytes <= budget, largest > componentLimit {
            throw EncodeError.componentOverBudget(bytes: largest, limit: componentLimit)
        }
        throw EncodeError.overBudget(bytes: bytes, limit: budget)
    }

    /// Said once a run, the first time the tool's answer cannot be read for
    /// its components: from then on only a frame's size is being checked —
    /// another build of the tool, or a layout this parser does not know.
    private static let unreadableCodestreamLogged: Void = {
        NSLog("J2KEncoder: the codestream's tile-parts could not be read; the per-component DCI ceiling is not being checked")
    }()

    /// Bytes one colour component of a frame of `profile` may take: DCI's
    /// 200 Mb/s, whatever data rate the picture as a whole was given.
    public func componentBudget(for profile: DCIProfile) -> Int {
        profile.frameRate.maximumComponentBytes
    }

    /// The bytes of each colour component the ceiling is counted on, read
    /// from a cinema codestream: its first three tile-parts, SOT marker to
    /// the next one — "including all relevant tile-part headers", as DCI
    /// counts them. At 2K a tile-part is a component; at 4K the first three
    /// are the 2K portion of each, which is what the ceiling is set on, and
    /// the three after them are the rest.
    ///
    /// Nil for anything that is not laid out that way. The encoder then
    /// answers for the frame's size alone, as it did before it looked here:
    /// a frame it cannot read is not a reason to stop an export.
    public static func componentBytes(of codestream: Data) -> [Int]? {
        let sizes = tilePartBytes(of: codestream)
        return sizes.count >= 3 ? Array(sizes.prefix(3)) : nil
    }

    static func componentBytes(ofCodestreamAt url: URL) -> [Int]? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return componentBytes(of: data)
    }

    /// Every tile-part's length, in order: the main header's marker segments
    /// are walked to the first SOT, then each SOT's Psot leads to the next.
    /// Walked, not searched for: 0xFF90 also turns up inside a marker
    /// segment's own bytes.
    static func tilePartBytes(of codestream: Data) -> [Int] {
        let bytes = [UInt8](codestream)
        func word(_ i: Int) -> Int { Int(bytes[i]) << 8 | Int(bytes[i + 1]) }
        guard bytes.count >= 4, word(0) == 0xFF4F else { return [] }
        var i = 2
        while i + 4 <= bytes.count, word(i) != 0xFF90 {
            guard bytes[i] == 0xFF else { return [] }
            i += 2 + word(i + 2)
        }
        var sizes: [Int] = []
        while i + 12 <= bytes.count, word(i) == 0xFF90 {
            let psot = word(i + 6) << 16 | word(i + 8)
            if psot == 0 {
                // The last tile-part may leave its length out: it runs to EOC.
                let end = bytes.count >= 2 && word(bytes.count - 2) == 0xFFD9 ? bytes.count - 2 : bytes.count
                sizes.append(max(0, end - i))
                break
            }
            // A length that is too short to hold its own header, or that
            // runs past the data, is not a codestream this can answer for.
            guard psot >= 14, i + psot <= bytes.count else { return [] }
            sizes.append(psot)
            i += psot
        }
        return sizes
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
