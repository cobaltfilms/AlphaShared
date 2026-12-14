import XCTest
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPPlayback
import AlphaSubDCPWrite
import AlphaSubDCPNaming
import AlphaSubCore

/// Where the wait between "Play this CPL" and the first picture goes, stage by
/// stage. A benchmark, not a correctness test: opt in with
/// `ALPHASUB_PERF_TESTS=1`, on a machine you have quietened.
///
/// The long case is synthesised — a feature-length package is in no
/// repository — as sound only: 75 minutes of 5.1 written as six 429-3 reels.
/// PCM costs ffmpeg the same whatever the samples are, so silence measures the
/// extraction honestly.
final class PlaybackStartTimingTests: XCTestCase {

    private func requirePerf() throws {
        guard ProcessInfo.processInfo.environment["ALPHASUB_PERF_TESTS"] == "1" else {
            throw XCTSkip("Benchmark. Run with ALPHASUB_PERF_TESTS=1 on an idle machine.")
        }
    }

    private func time<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try body()
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        print(String(format: "[playback-start] %@: %.0f ms", label, ms))
        return value
    }

    private func timeAsync<T>(_ label: String, _ body: () async throws -> T) async rethrows -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try await body()
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        print(String(format: "[playback-start] %@: %.0f ms", label, ms))
        return value
    }

    /// 75 minutes of six-channel sound in six reels, extracted the way "Play
    /// this CPL" extracts it.
    func testFeatureLengthSoundExtraction() throws {
        try requirePerf()
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("playback-start-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let reelFrames = 18_000            // 12.5 min at 24 fps
        var reels: [DCPReel] = []
        try time("write 6 × 12.5 min silent 5.1 MXF (setup)") {
            for i in 0..<6 {
                let url = scratch.appendingPathComponent("sound-\(i).mxf")
                _ = try SMPTEMXFWriter.writeSilence(channels: 6, editRateNum: 24,
                                                    durationFrames: reelFrames,
                                                    interOpLabels: false, assetUUID: UUID(),
                                                    to: url)
                reels.append(DCPReel(sound: DCPAssetRef(kind: .sound, editRateNum: 24,
                                                        intrinsicDuration: reelFrames,
                                                        duration: reelFrames,
                                                        filePath: url.path)))
            }
        }
        let composition = DCPComposition(standard: .smpte, title: "timing", reels: reels)
        defer { try? FileManager.default.removeItem(at: DCPMediaExtractor.cacheDirectory(for: composition)) }

        _ = time("probe channel count") {
            DCPMediaExtractor.channelCount(of: reels[0].sound!.filePath!)
        }
        let wav = try time("extract discrete sound, 6 ch (cold)") {
            try DCPMediaExtractor().extractDiscreteAudio(composition: composition, channelLimit: 6)
        }
        let size = (try? wav.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        print("[playback-start] WAV: \(size / 1_000_000) MB")
        // ffmpeg alone, every reel to a discarded pipe: what is left of the
        // stage above is the scratch file and its copy into the WAV.
        if let ffmpeg = FFTool.ffmpeg {
            time("ffmpeg decode alone, all reels, discarded") {
                for reel in reels {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: ffmpeg)
                    p.arguments = ["-y", "-hide_banner", "-nostdin", "-v", "error",
                                   "-i", reel.sound!.filePath!, "-map", "0:a:0", "-ar", "48000",
                                   "-f", "wav", "-c:a", "pcm_s16le", "/dev/null"]
                    try? p.run(); p.waitUntilExit()
                }
            }
        }
        _ = time("cached lookup") {
            DCPMediaExtractor.cachedDiscreteAudioURL(for: composition, channelLimit: 6)
        }
    }

    /// The public demo package: picture open, first frame, a frame mid-reel,
    /// and its sound — each stage on its own clock.
    func testDemoPackageStages() async throws {
        try requirePerf()
        let root = try PrivateFixtures.requireFixture("demo-dcp/film")
        let package = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("ASSETMAP.xml").path) }
        guard let package else { throw XCTSkip("no package in demo-dcp/film") }
        var composition = try time("read package") {
            try DCPPackageReader.read(packageURL: package).composition
        }
        composition.uuid = UUID()       // a cold cache, removed below
        defer { try? FileManager.default.removeItem(at: DCPMediaExtractor.cacheDirectory(for: composition)) }

        let segments = try time("open picture readers") {
            try composition.reels.compactMap { reel -> DCPFrameSource.PictureSegment? in
                guard let path = reel.picture?.filePath else { return nil }
                return .init(reader: try MXFPictureReader(url: URL(fileURLWithPath: path)),
                             entryPoint: reel.picture?.entryPoint ?? 0,
                             duration: reel.durationEditUnits)
            }
        }
        let source = try time("frame source (index + reduce probe)") {
            try DCPFrameSource(segments: segments)
        }
        let frames = await source.frameCount
        let level = await source.reduceLevel
        print("[playback-start] reduce level \(level), \(frames) frames")
        _ = try await timeAsync("first frame") { try await source.frame(at: 0) }
        _ = try await timeAsync("frame mid-composition (seek)") { try await source.frame(at: frames / 2) }
        _ = try time("extract discrete sound (cold)") {
            try DCPMediaExtractor().extractDiscreteAudio(composition: composition)
        }
    }
}
