import XCTest
import AVFoundation
import CoreVideo
import CryptoKit
@testable import AlphaSubDCPWrite
import AlphaSubJ2K
import AlphaSubDCPPlayback

/// Video → DCP throughput on a REAL master. Skipped unless
/// `ALPHADCP_BENCH_SOURCE` names a video file; run it in release, because a
/// debug build exaggerates the Swift pixel loops:
///
///     ALPHADCP_BENCH_SOURCE=/path/master.mov \
///       swift test -c release --filter TranscodeThroughputBenchmark
///
/// Optional: `ALPHADCP_BENCH_FRAMES` (240), `ALPHADCP_BENCH_FIRST` (7200),
/// `ALPHADCP_BENCH_CF` / `ALPHADCP_BENCH_TPF` (the transcoder's own defaults),
/// `ALPHADCP_BENCH_GRK` (a grk_compress; default the one in this checkout),
/// `ALPHADCP_BENCH_DUMP` — a directory that receives the planar DCDM frames
/// the encoder is fed, so two Grok builds can be compared on identical input;
/// `ALPHADCP_BENCH_J2C` — a codestream for `testPlaybackDecodeDigest`.
final class TranscodeThroughputBenchmark: XCTestCase {

    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private func int(_ key: String) -> Int? { env[key].flatMap(Int.init) }

    private var source: URL {
        get throws {
            guard let path = env["ALPHADCP_BENCH_SOURCE"] else {
                throw XCTSkip("set ALPHADCP_BENCH_SOURCE to a video file")
            }
            return URL(fileURLWithPath: path)
        }
    }

    private let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24)

    /// The serial half of the encode loop on its own: AVFoundation decode plus
    /// the DCDM conversion, exactly as the transcoder runs them on one thread.
    /// If this alone is slower than the encode, Grok is not the bottleneck.
    func testReadAndConvertOnly() throws {
        let source = try self.source
        let frames = int("ALPHADCP_BENCH_FRAMES") ?? 240
        let first = int("ALPHADCP_BENCH_FIRST") ?? 7200
        let dump = env["ALPHADCP_BENCH_DUMP"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let dump { try FileManager.default.createDirectory(at: dump, withIntermediateDirectories: true) }

        let asset = AVURLAsset(url: source)
        let track = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBALE,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
        ])
        output.alwaysCopiesSampleData = false
        let fps = Double(track.nominalFrameRate)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: Double(first) / fps, preferredTimescale: 600_000),
                                       duration: .positiveInfinity)
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        let converter = DCDMFrameConverter(profile: profile, sourceSpace: .rec709,
                                           adaptation: .bradford, sourceCrop: nil)

        var decodeTime = 0.0, convertTime = 0.0, done = 0
        while done < frames {
            let more: Bool = try autoreleasepool {
                let t0 = CFAbsoluteTimeGetCurrent()
                guard let sample = output.copyNextSampleBuffer(),
                      let buffer = CMSampleBufferGetImageBuffer(sample) else { return false }
                let t1 = CFAbsoluteTimeGetCurrent()
                let planar = try converter.planarFrame(from: buffer)
                let t2 = CFAbsoluteTimeGetCurrent()
                decodeTime += t1 - t0; convertTime += t2 - t1
                if let dump {
                    try planar.write(to: dump.appendingPathComponent(String(format: "%05d.raw", done)))
                }
                return true
            }
            if !more { break }
            done += 1
        }
        reader.cancelReading()
        let total = decodeTime + convertTime
        print(String(format: "BENCH read+convert: %d frames, decode %.1f ms/f, convert %.1f ms/f -> %.1f fps serial",
                     done, decodeTime / Double(done) * 1000, convertTime / Double(done) * 1000,
                     Double(done) / total))
    }

    /// The whole transcoder, timed to the end of the encode phase (the wrap is
    /// reported separately — it is I/O, not the codec).
    func testTranscode() throws {
        let source = try self.source
        let frames = int("ALPHADCP_BENCH_FRAMES") ?? 240
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("v2dcp-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        var request = VideoToDCPTranscoder.Request(
            source: source, profile: profile, sourceSpace: .rec709,
            firstFrame: int("ALPHADCP_BENCH_FIRST") ?? 7200, frameCount: frames,
            outputURL: scratch.appendingPathComponent("picture.mxf"),
            scratchDirectory: scratch.appendingPathComponent("frames", isDirectory: true))
        if let cf = int("ALPHADCP_BENCH_CF") { request.concurrentFrames = cf }
        if let tpf = int("ALPHADCP_BENCH_TPF") { request.threadsPerFrame = tpf }
        // Name the Grok under test: a test runner does not find the package's
        // bundled copy and would silently fall back to Homebrew's.
        request.encoderBinary = env["ALPHADCP_BENCH_GRK"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/AlphaSubToolBinaries/Resources/grok/grk_compress").path

        let clock = Clock()
        let start = CFAbsoluteTimeGetCurrent()
        let result = try VideoToDCPTranscoder().run(request) { phase, _, _ in
            if phase == .wrapping { clock.markWrap() }
            return true
        }
        let end = CFAbsoluteTimeGetCurrent()
        let encodeEnd = clock.wrapStart ?? end
        print(String(format: "BENCH transcode %@ cf=%d tpf=%d: %d frames, encode %.2f s -> %.1f fps, wrap %.2f s, largest %d B",
                     request.encoderBinary ?? "?", request.concurrentFrames, request.threadsPerFrame, result.frameCount,
                     encodeEnd - start, Double(result.frameCount) / (encodeEnd - start),
                     end - encodeEnd, result.largestFrameBytes))
        XCTAssertTrue(result.isWithinBudget(profile))
    }

    /// The playback decoder's own path (GrokDecoder, bundled Grok): prints a
    /// SHA-1 of the planar samples, to compare with another Grok build's.
    /// `ALPHADCP_BENCH_J2C` names a codestream.
    func testPlaybackDecodeDigest() throws {
        guard let path = env["ALPHADCP_BENCH_J2C"] else {
            throw XCTSkip("set ALPHADCP_BENCH_J2C to a .j2c file")
        }
        let frame = try GrokDecoder().decodeToPlanar(Data(contentsOf: URL(fileURLWithPath: path)))
        let digest = Insecure.SHA1.hash(data: frame.planarData).map { String(format: "%02x", $0) }.joined()
        print("BENCH playback decode sha1 \(digest) (\(frame.planarData.count) B)")
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var wrapStart: CFAbsoluteTime?
        func markWrap() {
            lock.lock(); defer { lock.unlock() }
            if wrapStart == nil { wrapStart = CFAbsoluteTimeGetCurrent() }
        }
    }
}
