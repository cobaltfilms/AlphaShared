import XCTest
import AVFoundation
import CoreGraphics
import AlphaSubCore
@testable import AlphaSubRender

/// End-to-end engine tests against a generated fixture movie (no binaries in
/// git; see TestMovieFactory). Each test renders a real file and inspects it
/// with AVFoundation.
final class VideoExportEngineTests: XCTestCase {

    private var fixtureURL: URL!
    private var outputs: [URL] = []

    override func setUpWithError() throws {
        fixtureURL = try TestMovieFactory.makeMovie()
    }

    override func tearDown() {
        if let fixtureURL { try? FileManager.default.removeItem(at: fixtureURL) }
        for url in outputs { try? FileManager.default.removeItem(at: url) }
        outputs = []
    }

    private func outputURL(_ ext: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-render-out-\(UUID().uuidString).\(ext)")
        outputs.append(url)
        return url
    }

    private func burnInTrack(text: String = "EXPORT BURN-IN TEST") -> Track {
        var track = Track(name: "Test", subtitles: [
            Subtitle(startTime: Timecode(h: 0, m: 0, s: 0, f: 10, frameRate: .fps25),
                     endTime: Timecode(h: 0, m: 0, s: 1, f: 15, frameRate: .fps25),
                     textBlocks: [TextBlock(plainText: text)]),
        ])
        track.frameRate = .fps25
        return track
    }

    // MARK: - Probing helpers

    private func videoInfo(of url: URL) async throws -> (codec: FourCharCode, size: CGSize, duration: Double) {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "probe", code: 1)
        }
        let descs = try await track.load(.formatDescriptions)
        guard let desc = descs.first else { throw NSError(domain: "probe", code: 2) }
        let codec = CMFormatDescriptionGetMediaSubType(desc)
        let size = try await track.load(.naturalSize)
        let duration = try await asset.load(.duration).seconds
        return (codec, size, duration)
    }

    private func frame(of url: URL, at seconds: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = true
        let (image, _) = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
        return image
    }

    /// Fraction of pixels in the bottom third that are NOT the fixture's blue.
    private func nonBlueFractionInBottomThird(of image: CGImage) -> Double {
        let w = image.width, h = image.height
        let bytesPerRow = w * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * h)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: bytesPerRow, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var nonBlue = 0, total = 0
        for row in (h * 2 / 3)..<h {
            for col in 0..<w {
                let p = row * bytesPerRow + col * 4
                let r = Int(data[p]), g = Int(data[p + 1]), b = Int(data[p + 2])
                total += 1
                // Fixture blue is approximately R20 G60 B200 (sRGB-converted
                // tolerance is generous; burnt-in white text is far away).
                if abs(r - 20) > 60 || abs(g - 60) > 60 || abs(b - 200) > 60 { nonBlue += 1 }
            }
        }
        return total > 0 ? Double(nonBlue) / Double(total) : 0
    }

    // MARK: - Tests

    func testProResProxyMasterWithBurnIn() async throws {
        guard let preset = PresetCatalog.builtIn.first(where: { $0.id == "prores-proxy" }) else {
            XCTFail("preset missing"); return
        }
        var effective = preset
        effective.subtitleDefault = .burnIn
        var job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mov"), preset: effective)
        job.burnInTrack = burnInTrack()

        try await VideoExportEngine().run(job) { _ in }

        let info = try await videoInfo(of: job.outputURL)
        XCTAssertEqual(info.codec, FourCharCode(0x6170636F), "expected ProRes Proxy 'apco'")
        XCTAssertEqual(info.size.width, 640)
        XCTAssertEqual(info.size.height, 360)
        XCTAssertEqual(info.duration, 2.0, accuracy: 0.1)

        // Burn-in visible while the cue is active…
        let during = try await frame(of: job.outputURL, at: 1.0)
        XCTAssertGreaterThan(nonBlueFractionInBottomThird(of: during), 0.005,
                             "expected burned-in text in the bottom third at t=1.0")
        // …and gone after it ends.
        let after = try await frame(of: job.outputURL, at: 1.9)
        XCTAssertLessThan(nonBlueFractionInBottomThird(of: after), 0.001,
                          "expected clean frame after the cue ends")
    }

    func testYouTube1080pPresetScalesAndEncodesH264() async throws {
        guard let preset = PresetCatalog.builtIn.first(where: { $0.id == "youtube-1080p" }) else {
            XCTFail("preset missing"); return
        }
        var effective = preset
        effective.subtitleDefault = SubtitleMode.none
        let job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mp4"), preset: effective)

        try await VideoExportEngine().run(job) { _ in }

        let info = try await videoInfo(of: job.outputURL)
        XCTAssertEqual(info.codec, FourCharCode(0x61766331), "expected H.264 'avc1'")
        XCTAssertEqual(info.size.width, 1920)
        XCTAssertEqual(info.size.height, 1080)
        XCTAssertEqual(info.duration, 2.0, accuracy: 0.1)
    }

    func testVerticalShortsPresetCropsToFill() async throws {
        guard let preset = PresetCatalog.builtIn.first(where: { $0.id == "youtube-shorts" }) else {
            XCTFail("preset missing"); return
        }
        var effective = preset
        effective.subtitleDefault = SubtitleMode.none
        let job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mp4"), preset: effective)

        try await VideoExportEngine().run(job) { _ in }

        let info = try await videoInfo(of: job.outputURL)
        XCTAssertEqual(info.size.width, 1080)
        XCTAssertEqual(info.size.height, 1920)
        // centerCrop: the 16:9 source fills the full 9:16 canvas — the frame
        // center must still be the fixture blue (no black bars in the middle).
        let mid = try await frame(of: job.outputURL, at: 0.5)
        let w = mid.width, h = mid.height
        var data = [UInt8](repeating: 0, count: w * 4 * h)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(mid, in: CGRect(x: 0, y: 0, width: w, height: h))
        let p = (h / 2) * w * 4 + (w / 2) * 4
        XCTAssertGreaterThan(Int(data[p + 2]), 120, "center pixel should be fixture blue, not letterbox black")
    }

    func testCancellationRemovesPartialOutput() async throws {
        guard let preset = PresetCatalog.builtIn.first(where: { $0.id == "prores-422" }) else {
            XCTFail("preset missing"); return
        }
        let job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mov"), preset: preset)
        let task = Task { try await VideoExportEngine().run(job) { _ in } }
        // Give it a moment to start, then cancel mid-flight.
        try await Task.sleep(nanoseconds: 150_000_000)
        task.cancel()
        do {
            try await task.value
            // A 2 s fixture can legitimately finish before the cancel lands.
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: job.outputURL.path),
                           "partial output should be deleted on cancel")
        }
    }
}
