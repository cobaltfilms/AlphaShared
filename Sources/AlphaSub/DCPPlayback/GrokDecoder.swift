import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import AlphaSubCore

// MARK: - Grok JPEG2000 subprocess decoder
//
// Decodes a single DCP picture frame (JPEG2000 Part-1 / HTJ2K codestream) to
// pixels by shelling out to Grok's `grk_decompress` CLI. Grok is AGPL-3.0, so
// it is used STRICTLY as a bundled subprocess binary — never linked into the
// AlphaSub app — the same aggregation boundary AlphaSub uses for ffmpeg. The
// Swift here only `exec`s it.
//
// GOTCHA baked into the design: Grok 20.3.7's intra-frame multithreaded T1
// decode used to SEGFAULT on DCI (Rsiz=3) cinema streams, so playback pinned
// `-H 1`. Re-verified against the bundled 20.3.7 build (full reel, byte-
// identical output, zero crashes): multithreading is safe now and ~2.5x
// faster at preview reduce (-H 4 ≈ 17 ms vs -H 1 ≈ 37 ms for a 2K frame),
// so decodes run multithreaded by default. Safety net: any decode that dies
// by SIGNAL is retried once single-threaded, so a pathological stream falls
// back to the historically rock-solid mode instead of failing.

public struct GrokDecoder: Sendable {

    public enum DecodeError: LocalizedError {
        case grokMissing
        case decodeFailed(String)
        case badOutput

        public var errorDescription: String? {
            switch self {
            case .grokMissing:
                return String(localized: "The Grok JPEG2000 decoder (grk_decompress) wasn't found. It ships with AlphaSUB; reinstall the latest release, or install it with `brew install grokj2k`.")
            case .decodeFailed(let m):
                return String(localized: "JPEG2000 decode failed: \(m)")
            case .badOutput:
                return String(localized: "The JPEG2000 decoder produced an unreadable image.")
            }
        }
    }

    /// Test/override hook: an explicit path to `grk_decompress`.
    public var binaryOverride: String?
    /// Process QoS for the `grk_decompress` subprocess. `.userInitiated` keeps
    /// decode on the performance cores; `.utility` would push it to the
    /// efficiency cores and roughly double seek latency.
    public var qualityOfService: QualityOfService
    /// Intra-frame thread count passed via `-H`. Multithreaded by default
    /// (see the header comment); a crash-by-signal retries once at `-H 1`.
    public var threadCount: Int

    public init(binaryOverride: String? = nil,
                qualityOfService: QualityOfService = .userInitiated,
                threadCount: Int = GrokDecoder.defaultThreadCount) {
        self.binaryOverride = binaryOverride
        self.qualityOfService = qualityOfService
        self.threadCount = max(1, threadCount)
    }

    /// Decode threads per frame — ONE. Measured on two real DCI packages
    /// (DecodeIntegrityTests, 2026-07-30): -H 4 is *slower* than -H 1 on a 2K
    /// frame (110.6 ms vs 103.7 ms), because the cost is the process, not the
    /// entropy decode. Multithreading therefore buys nothing measurable while
    /// re-entering the code path that historically corrupted or crashed on
    /// DCI Part-1 streams. Parallelism comes from decoding several FRAMES at
    /// once instead. Callers can still opt in via `threadCount:`.
    public static var defaultThreadCount: Int { 1 }

    /// Resolved path to `grk_decompress`: an explicit override, then a bundled
    /// copy in the app's Resources (`grok/grk_decompress`), then Homebrew /
    /// system locations for development builds.
    public var resolvedBinary: String? {
        if let binaryOverride { return binaryOverride }
        if let bundled = Self.bundledPath() { return bundled }
        let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/opt/local/bin"]
        for dir in dirs {
            let p = "\(dir)/grk_decompress"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    public var isAvailable: Bool { resolvedBinary != nil }

    private static func bundledPath() -> String? {
        let fm = FileManager.default
        let rel = "grok/grk_decompress"
        for root in AppPaths.bundledToolRoots {
            let p = root.appendingPathComponent(rel)
            if fm.isExecutableFile(atPath: p.path) { return p.path }
        }
        return nil
    }

    /// A raw decoded frame: planar, component-major, native-endian 16-bit (or
    /// 8-bit) samples straight from Grok. For DCI content this is X'Y'Z' at
    /// 12-bit stored in 16 — colour conversion to display RGB happens
    /// downstream (deliberately, on the GPU).
    public struct DecodedFrame: Sendable {
        public let info: J2KCodestreamInfo
        /// `componentCount` planes, each `width*height` samples, in order.
        /// 16-bit samples are little-endian (Grok `rawl`).
        public let planarData: Data
    }

    /// The largest raw frame decoded: 8K, four 16-bit components, fits. A
    /// few hundred bytes of codestream can describe a huge blank image, and
    /// the decoder's output is held in memory whole (security review
    /// 2026-12-02, L-1); a DCI frame is 53 MB.
    public static let maxPlanarBytes = 512 << 20

    /// FAST PATH (~15 ms for a 2K frame at preview reduce): decode a J2K
    /// codestream to planar raw samples via `--out-fmt rawl` — no TIFF/PNG
    /// encode. The geometry comes from the
    /// codestream's own SIZ, so the returned buffer is fully described.
    /// Multithreaded (`-H threadCount`); on a crash-by-signal, retries once
    /// single-threaded (the historical DCI segfault mode).
    public func decodeToPlanar(_ codestream: Data, reduce: Int = 0) throws -> DecodedFrame {
        guard let grok = resolvedBinary else { throw DecodeError.grokMissing }
        let fullInfo = try J2KCodestreamInfo(codestream: codestream)
        let info = fullInfo.reduced(by: reduce)
        guard info.planarByteCount <= Self.maxPlanarBytes else {
            throw DecodeError.decodeFailed("a \(info.width)×\(info.height) frame is larger than this player decodes")
        }

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-dcp", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let stem = UUID().uuidString
        let inURL = tmp.appendingPathComponent("\(stem).j2k")
        // `.rawl`, not `.raw`: Grok takes the format from the extension and
        // `.raw` is big-endian whatever `--out-fmt` says.
        let outURL = tmp.appendingPathComponent("\(stem).rawl")
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }
        try codestream.write(to: inURL)

        // rawl = little-endian planar, written to a file rather than stdout.
        // A pipe was the obvious channel and the wrong one: Grok writes its
        // output in small pieces, and on some Macs each write into a pipe is
        // dear once several decoders run — on one M4 Max, ten parallel 2K
        // decodes took 5.7 s through pipes against 0.9 s to files, so playback
        // decoded at 16 fps and showed none (2026-12-09). The file is read
        // straight back and deleted, normally before it ever leaves the cache.
        // `-r` decodes at a reduced resolution (each level halves the canvas)
        // for fast preview.
        var args = ["-i", inURL.path, "--out-fmt", "rawl", "-o", outURL.path]
        if reduce > 0 { args += ["-r", String(reduce)] }

        // stdout carries only Grok's own messages now; keep a little.
        var run = try runGrok(grok, arguments: args, threads: threadCount, maxOutput: 1 << 20)
        if run.crashed && threadCount > 1 {
            try? FileManager.default.removeItem(at: outURL)
            run = try runGrok(grok, arguments: args, threads: 1, maxOutput: 1 << 20)
        }

        guard run.status == 0 else {
            throw DecodeError.decodeFailed(run.errorTail.isEmpty
                ? "grk_decompress exited \(run.status)" : run.errorTail)
        }
        // Never read more than the frame can be: past that the decode is
        // wrong anyway (L-1).
        let written = (try? outURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
        guard written == info.planarByteCount else {
            throw DecodeError.decodeFailed(
                "raw output \(max(0, written)) B ≠ expected \(info.planarByteCount) B "
                + "(\(info.width)×\(info.height)×\(info.componentCount)@\(info.precision)b)")
        }
        let planar = try Data(contentsOf: outURL)
        guard planar.count == info.planarByteCount else {
            throw DecodeError.decodeFailed("raw output changed while it was read")
        }
        return DecodedFrame(info: info, planarData: planar)
    }

    /// One `grk_decompress` invocation. Drains stdout and stderr on dedicated
    /// threads so a large frame can't deadlock the pipe while the process
    /// writes — and so the drains cannot be starved by the caller's own
    /// thread pool: this runs on a Swift-concurrency cooperative thread (one
    /// per concurrent decode), and export decodes on EVERY core. When all
    /// pool threads are parked in this read, a `DispatchQueue.async` drain
    /// never gets a thread, the child blocks writing to a full stdout pipe,
    /// stderr never reaches EOF, and the export wedges at 0% with zero CPU
    /// (2026-08-17: reproduced; `sample` showed every cooperative thread in
    /// this read and 14 grk children blocked in `__swrite` on stdout).
    /// A real `Thread` runs regardless of pool state.
    /// `maxOutput`: stdout past this many bytes is not kept, and the decoder
    /// is stopped. stderr keeps only its last 64 KB — only the tail is shown.
    private func runGrok(_ grok: String, arguments: [String], threads: Int, maxOutput: Int? = nil) throws
        -> (status: Int32, crashed: Bool, output: Data, errorTail: String, outputCapped: Bool) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: grok)
        proc.qualityOfService = qualityOfService
        proc.arguments = arguments + ["-H", String(max(1, threads))]
        // Grok 20.4.17+ also decodes through its new "Mercury" path when it
        // was built with Rust, as the bundled copy is (for the encoder). On
        // 240 real 2K frames it was no faster here, and it rounds the 9/7
        // inverse differently: ±1 code on ~0.16% of samples. With it off the
        // samples are byte-for-byte those of 20.4.15 (measured 2026-11-12).
        // It is also the part of Grok that changed most upstream that month,
        // hangs and deadlocks included, so playback stays on the classic path.
        var environment = ProcessInfo.processInfo.environment
        environment["GRK_MERCURY"] = "0"
        proc.environment = environment
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        var outData = Data()
        var errData = Data()
        var outputCapped = false
        let group = DispatchGroup()
        group.enter()
        group.enter()
        // Read in chunks to EOF either way, so the child never blocks on a
        // full pipe; what is kept is bounded.
        let outThread = Thread {
            let handle = outPipe.fileHandleForReading
            while case let chunk = handle.availableData, !chunk.isEmpty {
                if let limit = maxOutput, outData.count + chunk.count > limit {
                    if !outputCapped, proc.isRunning { proc.terminate() }
                    outputCapped = true
                    continue
                }
                outData.append(chunk)
            }
            group.leave()
        }
        let errThread = Thread {
            let handle = errPipe.fileHandleForReading
            while case let chunk = handle.availableData, !chunk.isEmpty {
                errData.append(chunk)
                if errData.count > 128 << 10 { errData = errData.suffix(64 << 10) }
            }
            group.leave()
        }
        outThread.qualityOfService = qualityOfService
        errThread.qualityOfService = qualityOfService
        outThread.start()
        errThread.start()
        do { try proc.run() } catch {
            // No child ever owned the pipes' write ends, so the drains would
            // never see EOF — close them and join before throwing.
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            group.wait()
            throw DecodeError.decodeFailed(error.localizedDescription)
        }
        proc.waitUntilExit()
        group.wait()

        let tail = String(data: errData, encoding: .utf8)?
            .split(separator: "\n").suffix(3).joined(separator: " ") ?? ""
        return (proc.terminationStatus,
                proc.terminationReason == .uncaughtSignal && !outputCapped,
                outData, tail, outputCapped)
    }

    /// Decodes a J2K codestream to a CGImage. The returned image carries the
    /// raw decoded samples (X'Y'Z' for DCI content) — colour management to
    /// display RGB is applied downstream, deliberately, so the player can do
    /// it accurately on the GPU. TIFF preserves the 12/16-bit precision.
    /// Multithreaded with a single-threaded retry on crash-by-signal.
    public func decodeToCGImage(_ codestream: Data) throws -> CGImage {
        guard let grok = resolvedBinary else { throw DecodeError.grokMissing }
        // The same geometry checks as the planar path: a few hundred bytes
        // can describe a huge blank picture (L-1).
        let info = try J2KCodestreamInfo(codestream: codestream)
        guard info.planarByteCount <= Self.maxPlanarBytes else {
            throw DecodeError.decodeFailed("a \(info.width)×\(info.height) frame is larger than this player decodes")
        }

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-dcp", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let stem = UUID().uuidString
        let inURL = tmp.appendingPathComponent("\(stem).j2k")
        let outURL = tmp.appendingPathComponent("\(stem).tif")
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }
        try codestream.write(to: inURL)

        let args = ["-i", inURL.path, "-o", outURL.path]
        var run = try runGrok(grok, arguments: args, threads: threadCount)
        if run.crashed && threadCount > 1 {
            run = try runGrok(grok, arguments: args, threads: 1)
        }

        guard run.status == 0,
              FileManager.default.fileExists(atPath: outURL.path) else {
            throw DecodeError.decodeFailed(run.errorTail.isEmpty
                ? "grk_decompress exited \(run.status)" : run.errorTail)
        }

        guard let src = CGImageSourceCreateWithURL(outURL as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw DecodeError.badOutput
        }
        return image
    }
}
