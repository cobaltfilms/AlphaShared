import XCTest
import AVFoundation
import AlphaSubCore
@testable import AlphaSubRender

// MARK: - Phase 3: ffmpeg paths (DNx, MKV, mov_text)
//
// These tests exercise real ffmpeg via FFTool and skip cleanly when no
// ffmpeg/ffprobe is installed (CI without Homebrew).

final class Phase3FFmpegTests: XCTestCase {

    private var fixtureURL: URL!
    private var outputs: [URL] = []

    override func setUpWithError() throws {
        try XCTSkipIf(FFTool.ffmpeg == nil || FFTool.ffprobe == nil,
                      "ffmpeg/ffprobe not installed — skipping ffmpeg-path tests")
        fixtureURL = try TestMovieFactory.makeMovie()
    }

    override func tearDown() {
        if let fixtureURL { try? FileManager.default.removeItem(at: fixtureURL) }
        for url in outputs { try? FileManager.default.removeItem(at: url) }
        outputs = []
    }

    private func outputURL(_ ext: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-p3-\(UUID().uuidString).\(ext)")
        outputs.append(url)
        return url
    }

    private func track(_ name: String, lang: String, text: String) -> Track {
        var track = Track(name: name, language: LanguageCode(lang), subtitles: [
            Subtitle(startTime: Timecode(h: 0, m: 0, s: 0, f: 10, frameRate: .fps25),
                     endTime: Timecode(h: 0, m: 0, s: 1, f: 15, frameRate: .fps25),
                     textBlocks: [TextBlock(plainText: text)]),
        ])
        track.frameRate = .fps25
        return track
    }

    // MARK: ffprobe helper

    private struct ProbedStream: Decodable {
        let codec_name: String?
        let codec_type: String
        let profile: String?
        let width: Int?
        let height: Int?
        let disposition: [String: Int]?
        let tags: [String: String]?
    }
    private struct ProbeResult: Decodable { let streams: [ProbedStream] }

    private func probe(_ url: URL) throws -> [ProbedStream] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: FFTool.ffprobe!)
        process.arguments = ["-v", "error", "-print_format", "json",
                             "-show_streams", url.path]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return try JSONDecoder().decode(ProbeResult.self, from: data).streams
    }

    /// Decodes every frame of every stream and expects no error. Through
    /// ffprobe's frame count, not `ffmpeg -f null`: the bundled LGPL ffmpeg
    /// has no raw video encoder for the null muxer to feed, and these tests
    /// now run the bundled tools rather than Homebrew's.
    private func assertDecodesClean(_ url: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: FFTool.ffprobe!)
        process.arguments = ["-v", "error", "-count_frames",
                             "-show_entries", "stream=nb_read_frames",
                             "-of", "csv=p=0", url.path]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let counts = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(stderr.isEmpty, "decode errors: \(String(data: stderr, encoding: .utf8) ?? "")")
        let frames = counts.split(whereSeparator: \.isNewline).compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        XCTAssertFalse(frames.isEmpty, "no stream decoded: \(counts)")
        XCTAssertTrue(frames.allSatisfy { $0 > 0 }, "a stream decoded no frames: \(counts)")
    }

    // MARK: Tests

    func testDNxHRSQEncodeToMXF() async throws {
        guard let preset = PresetCatalog.builtIn.first(where: { $0.id == "dnxhr-sq" }) else {
            XCTFail("preset missing"); return
        }
        var effective = preset
        effective.subtitleDefault = .burnIn
        var job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mxf"), preset: effective)
        job.burnInTrack = track("Burn", lang: "en", text: "DNX BURN-IN")

        try await VideoExportEngine().run(job) { _ in }

        let streams = try probe(job.outputURL)
        let video = try XCTUnwrap(streams.first { $0.codec_type == "video" })
        XCTAssertEqual(video.codec_name, "dnxhd")
        XCTAssertTrue(video.profile?.lowercased().contains("dnxhr") ?? false,
                      "expected a DNxHR profile, got \(video.profile ?? "nil")")
        XCTAssertEqual(video.width, 640)
        let audio = streams.first { $0.codec_type == "audio" }
        XCTAssertNotNil(audio, "source audio should be carried into the MXF")
        try assertDecodesClean(job.outputURL)
    }

    func testMKVArchivalCopiesVideoAndEmbedsTracks() async throws {
        guard let preset = PresetCatalog.builtIn.first(where: { $0.id == "mkv-archival" }) else {
            XCTFail("preset missing"); return
        }
        var job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mkv"), preset: preset)
        job.softSubTracks = [
            track("English", lang: "en", text: "HELLO"),
            track("Français", lang: "fr", text: "BONJOUR"),
        ]

        try await VideoExportEngine().run(job) { _ in }

        let streams = try probe(job.outputURL)
        let video = try XCTUnwrap(streams.first { $0.codec_type == "video" })
        XCTAssertEqual(video.codec_name, "h264", "video must be stream-copied, not re-encoded")
        let subs = streams.filter { $0.codec_type == "subtitle" }
        XCTAssertEqual(subs.count, 2, "expected two embedded subtitle tracks")
        XCTAssertEqual(subs.first?.tags?["language"], "eng")
        XCTAssertEqual(subs.last?.tags?["language"], "fra")
        XCTAssertEqual(subs.first?.disposition?["default"], 1)
        XCTAssertEqual(subs.last?.disposition?["default"], 0)
    }

    func testMovTextTrackInMP4() async throws {
        guard let preset = PresetCatalog.builtIn.first(where: { $0.id == "mp4-movtext" }) else {
            XCTFail("preset missing"); return
        }
        var job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mp4"), preset: preset)
        job.softSubTracks = [track("English", lang: "en", text: "SOFT SUBS")]

        try await VideoExportEngine().run(job) { _ in }

        let streams = try probe(job.outputURL)
        let subs = streams.filter { $0.codec_type == "subtitle" }
        XCTAssertEqual(subs.count, 1)
        XCTAssertEqual(subs.first?.codec_name, "mov_text")
        XCTAssertEqual(subs.first?.tags?["language"], "eng")
        // Video was H.264-encoded by the native sink, then remuxed.
        XCTAssertEqual(streams.first { $0.codec_type == "video" }?.codec_name, "h264")
    }

    /// Regression for the 2026-07-25 crash: selecting ProRes 4444 XQ and
    /// exporting aborted the app (AVAssetWriterInput NSException on "ap4x").
    /// XQ must route through ffmpeg's prores_ks and produce a real ap4x file.
    func testProRes4444XQEncodesViaFFmpeg() async throws {
        guard let preset = PresetCatalog.builtIn.first(where: { $0.id == "prores-4444xq" }) else {
            XCTFail("preset missing"); return
        }
        var effective = preset
        effective.subtitleDefault = SubtitleMode.none
        let job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mov"), preset: effective)

        try await VideoExportEngine().run(job) { _ in }

        let streams = try probe(job.outputURL)
        let video = try XCTUnwrap(streams.first { $0.codec_type == "video" })
        XCTAssertEqual(video.codec_name, "prores")
        XCTAssertTrue(video.profile?.lowercased().contains("xq") ?? false,
                      "expected 4444 XQ profile, got \(video.profile ?? "nil")")
    }

    func testISO639Mapping() {
        XCTAssertEqual(FFmpegMuxer.iso639_2("en"), "eng")
        XCTAssertEqual(FFmpegMuxer.iso639_2("fr-FR"), "fra")
        XCTAssertEqual(FFmpegMuxer.iso639_2("deu"), "deu")
        XCTAssertEqual(FFmpegMuxer.iso639_2(""), "und")
    }
}

extension Phase3FFmpegTests {
    /// Three embedded tracks (user report 2026-07-25: "mkv muxing failed
    /// (tried to embed 3 subtitle tracks)").
    func testMKVArchivalWithThreeTracks() async throws {
        guard let preset = PresetCatalog.builtIn.first(where: { $0.id == "mkv-archival" }) else {
            XCTFail("preset missing"); return
        }
        var job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mkv"), preset: preset)
        job.softSubTracks = [
            track("English", lang: "en", text: "HELLO"),
            track("Français", lang: "fr", text: "BONJOUR"),
            track("Nederlands", lang: "nl", text: "HALLO"),
        ]
        try await VideoExportEngine().run(job) { _ in }
        let subs = try probe(job.outputURL).filter { $0.codec_type == "subtitle" }
        XCTAssertEqual(subs.count, 3)
        XCTAssertEqual(subs.map { $0.tags?["language"] }, ["eng", "fra", "nld"])
    }
}

extension Phase3FFmpegTests {
    /// MKV with "Re-encode video" on: video must be H.264 at the chosen
    /// bitrate (not stream-copied), subs still embedded.
    func testMKVReencodeAtManualBitrate() async throws {
        guard var preset = PresetCatalog.builtIn.first(where: { $0.id == "mkv-archival" }) else {
            XCTFail("preset missing"); return
        }
        preset.copyVideo = false
        preset.video = .h264(3)   // manual 3 Mbps override
        var job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mkv"), preset: preset)
        job.softSubTracks = [track("English", lang: "en", text: "REENCODED")]

        try await VideoExportEngine().run(job) { _ in }

        let streams = try probe(job.outputURL)
        XCTAssertEqual(streams.first { $0.codec_type == "video" }?.codec_name, "h264")
        XCTAssertEqual(streams.filter { $0.codec_type == "subtitle" }.count, 1)
        // 3 Mbps × 2 s fixture ≈ ≤1.5 MB; a copy of the source would differ.
        let size = try FileManager.default.attributesOfItem(atPath: job.outputURL.path)[.size] as? Int ?? 0
        XCTAssertGreaterThan(size, 10_000)
        XCTAssertLessThan(size, 3_000_000, "expected a ~3 Mbps re-encode, got \(size) bytes")
    }
}
