import XCTest
import AVFoundation
import CoreGraphics
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubRender

// MARK: - Catalog invariants (phase 2 additions)

final class CatalogPhase2Tests: XCTestCase {

    func testInstagramAndTikTokForceBurnIn() {
        for preset in PresetCatalog.builtIn
        where preset.platform == .instagram || preset.platform == .tiktok {
            XCTAssertFalse(preset.sidecarAllowed, "\(preset.id): no caption sidecar exists on this platform")
            XCTAssertEqual(preset.subtitleDefault, SubtitleMode.burnIn, "\(preset.id): default must be burn-in")
        }
    }

    func testReferencePresetsBurnTimecodeAndWatermark() {
        let refs = PresetCatalog.builtIn.filter { $0.platform == .reference }
        XCTAssertFalse(refs.isEmpty)
        for preset in refs {
            XCTAssertTrue(preset.bitc && preset.watermark, "\(preset.id): reference files carry BITC + watermark")
        }
    }

    func testFacebookCapsAt30fps() {
        for preset in PresetCatalog.builtIn where preset.platform == .facebook {
            guard case .capAt(let cap) = preset.fps else {
                XCTFail("\(preset.id): Meta requires ≤30 fps"); continue
            }
            XCTAssertEqual(cap, 30)
        }
    }

    func testVerticalPresetsUseVerticalRasters() {
        for preset in PresetCatalog.builtIn where preset.aspect == .v9x16 {
            guard case .fixed(let w, let h) = preset.raster else {
                XCTFail("\(preset.id): vertical presets need a fixed raster"); continue
            }
            XCTAssertLessThan(w, h, "\(preset.id): raster should be portrait")
        }
    }
}

// MARK: - Sidecar naming

final class SidecarNamingTests: XCTestCase {

    private func track(language: String) -> Track {
        Track(name: "T", language: LanguageCode(language))
    }

    func testFacebookUsesLocaleSuffix() {
        XCTAssertEqual(SidecarEmitter.suffix(for: track(language: "en-US"), platform: .facebook), "en_US")
        XCTAssertEqual(SidecarEmitter.suffix(for: track(language: "fr"), platform: .facebook), "fr_FR")
    }

    func testOtherPlatformsUsePlainTag() {
        XCTAssertEqual(SidecarEmitter.suffix(for: track(language: "fr"), platform: .youtube), "fr")
        XCTAssertEqual(SidecarEmitter.suffix(for: track(language: ""), platform: .youtube), "und")
    }
}

// MARK: - BITC / watermark renderers

final class BurnInRendererTests: XCTestCase {

    func testBITCChangesEveryFrame() throws {
        let renderer = TimecodeBurnRenderer(
            startTimecode: Timecode(h: 1, m: 0, s: 0, f: 0, frameRate: .fps25),
            outputSize: CGSize(width: 1920, height: 1080),
            position: .top)
        let a = try XCTUnwrap(renderer.overlay(forSourceFrame: 0))
        let b = try XCTUnwrap(renderer.overlay(forSourceFrame: 1))
        XCTAssertFalse(pixelsEqual(a.image, b.image), "frame counter must advance")
    }

    func testBITCPositionTopVsBottom() throws {
        let size = CGSize(width: 1920, height: 1080)
        let start = Timecode(h: 0, m: 0, s: 0, f: 0, frameRate: .fps25)
        let top = try XCTUnwrap(TimecodeBurnRenderer(startTimecode: start, outputSize: size,
                                                     position: .top).overlay(forSourceFrame: 0))
        let bottom = try XCTUnwrap(TimecodeBurnRenderer(startTimecode: start, outputSize: size,
                                                        position: .bottom).overlay(forSourceFrame: 0))
        XCTAssertLessThan(top.origin.y, size.height / 2)
        XCTAssertGreaterThan(bottom.origin.y, size.height / 2)
    }

    func testWatermarkRenders() throws {
        let overlay = try XCTUnwrap(WatermarkRenderer.overlay(
            options: WatermarkOptions(), outputSize: CGSize(width: 1920, height: 1080)))
        XCTAssertGreaterThan(overlay.image.width, 100)
    }

    private func pixelsEqual(_ a: CGImage, _ b: CGImage) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }
        func bytes(_ img: CGImage) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: img.width * img.height * 4)
            let ctx = CGContext(data: &data, width: img.width, height: img.height,
                                bitsPerComponent: 8, bytesPerRow: img.width * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            return data
        }
        return bytes(a) == bytes(b)
    }
}

// MARK: - CEA-608 encoder

final class CEA608EncoderTests: XCTestCase {

    private func cue(_ text: String) -> Subtitle {
        Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps25),
                 endTime: Timecode(h: 0, m: 0, s: 2, f: 0, frameRate: .fps25),
                 textBlocks: [TextBlock(plainText: text)])
    }

    func testPairsStructure() {
        let pairs = CEA608Encoder.pairs(for: cue("HI"))
        // Doubled preamble, RCL, mid-row, one text pair, caption-off.
        XCTAssertEqual(pairs.count, 6)
        XCTAssertEqual(pairs[0].0, pairs[1].0)
        XCTAssertEqual(pairs[2].0, 0x14); XCTAssertEqual(pairs[2].1, 0x20)
        XCTAssertEqual(pairs[4].0, UInt8(ascii: "H")); XCTAssertEqual(pairs[4].1, UInt8(ascii: "I"))
        XCTAssertEqual(pairs[5].0, 0x14); XCTAssertEqual(pairs[5].1, 0x2A)
    }

    func testOddParity() {
        // 0x14 has two set bits → parity bit must be set.
        XCTAssertEqual(CEA608Encoder.withOddParity(0x14), 0x94)
        // 0x20 has one set bit (already odd) → unchanged.
        XCTAssertEqual(CEA608Encoder.withOddParity(0x20), 0x20)
    }

    func testSCCRoundTripThroughImporter() throws {
        var track = Track(name: "CC", subtitles: [cue("HELLO WORLD")])
        track.frameRate = .fps25
        let data = try SCCExporter.export([track], options: nil)
        let back = try SCCImporter.import(data, options: nil)
        let sub = try XCTUnwrap(back.first?.subtitles.first)
        XCTAssertTrue(sub.plainText.uppercased().contains("HELLO"),
                      "SCC round-trip lost text: \(sub.plainText)")
    }
}

// MARK: - End-to-end phase 2 renders

final class Phase2EngineTests: XCTestCase {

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
            .appendingPathComponent("alphasub-p2-\(UUID().uuidString).\(ext)")
        outputs.append(url)
        return url
    }

    /// Fraction of clearly non-blue pixels in a horizontal band of the frame.
    private func nonBlueFraction(_ image: CGImage, band: ClosedRange<Double>) -> Double {
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * 4 * h)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var nonBlue = 0, total = 0
        for row in Int(Double(h) * band.lowerBound)..<Int(Double(h) * band.upperBound) {
            for col in 0..<w {
                let p = row * w * 4 + col * 4
                let r = Int(data[p]), g = Int(data[p + 1]), b = Int(data[p + 2])
                total += 1
                if abs(r - 20) > 60 || abs(g - 60) > 60 || abs(b - 200) > 60 { nonBlue += 1 }
            }
        }
        return total > 0 ? Double(nonBlue) / Double(total) : 0
    }

    private func frame(of url: URL, at seconds: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (image, _) = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
        return image
    }

    func testReferenceFileBurnsBITCAndWatermark() async throws {
        guard let preset = PresetCatalog.builtIn.first(where: { $0.id == "reference-h264" }) else {
            XCTFail("preset missing"); return
        }
        var effective = preset
        effective.subtitleDefault = SubtitleMode.none
        var job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mp4"), preset: effective)
        job.bitc = BITCOptions(position: .top)
        job.watermark = WatermarkOptions()

        try await VideoExportEngine().run(job) { _ in }

        let mid = try await frame(of: job.outputURL, at: 1.0)
        XCTAssertGreaterThan(nonBlueFraction(mid, band: 0.03...0.15), 0.002,
                             "expected BITC window near the top")
        XCTAssertGreaterThan(nonBlueFraction(mid, band: 0.42...0.58), 0.002,
                             "expected watermark text in the middle")
    }

    func testBlurPadVerticalHasNonBlackBars() async throws {
        let preset = ExportPreset(
            id: "test-blurpad", name: "BlurPad", platform: .custom,
            container: .mp4, video: .h264(8),
            raster: .fixed(width: 1080, height: 1920), aspect: .v9x16,
            verticalFill: .blurPad, audio: .aac(kbps: 128),
            subtitleDefault: SubtitleMode.none, faststart: true)
        let job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mp4"), preset: preset)

        try await VideoExportEngine().run(job) { _ in }

        let mid = try await frame(of: job.outputURL, at: 0.5)
        // Sample the top bar: blurPad = blurred blue (not black letterbox).
        let w = mid.width, h = mid.height
        var data = [UInt8](repeating: 0, count: w * 4 * h)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(mid, in: CGRect(x: 0, y: 0, width: w, height: h))
        let p = (h / 8) * w * 4 + (w / 2) * 4
        let blue = Int(data[p + 2])
        XCTAssertGreaterThan(blue, 40, "top bar should be blurred picture, not black (b=\(blue))")
    }

    func testQuickTimeQCWritesClosedCaptionTrack() async throws {
        guard let preset = PresetCatalog.builtIn.first(where: { $0.id == "qt-qc-c608" }) else {
            XCTFail("preset missing"); return
        }
        var job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mov"), preset: preset)
        var track = Track(name: "CC", subtitles: [
            Subtitle(startTime: Timecode(h: 0, m: 0, s: 0, f: 10, frameRate: .fps25),
                     endTime: Timecode(h: 0, m: 0, s: 1, f: 15, frameRate: .fps25),
                     textBlocks: [TextBlock(plainText: "CAPTION TEST")]),
        ])
        track.frameRate = .fps25
        job.captionTrack = track

        try await VideoExportEngine().run(job) { _ in }

        let asset = AVURLAsset(url: job.outputURL)
        let ccTracks = try await asset.loadTracks(withMediaType: .closedCaption)
        XCTAssertEqual(ccTracks.count, 1, "expected a c608 closed-caption track")
        // And the picture must be clean — captions are NOT burned in.
        let mid = try await frame(of: job.outputURL, at: 1.0)
        XCTAssertLessThan(nonBlueFraction(mid, band: 0.6...1.0), 0.001,
                          "closed captions must not be burned into the picture")
    }
}
