import XCTest
import AVFoundation
import CoreGraphics
import AlphaSubCore
@testable import AlphaSubRender

/// Regression tests for the export color shift (washed-out picture vs the
/// master in pro players): the composer must pass source pixel values
/// through numerically unchanged. Both frames are decoded through the same
/// AVAssetImageGenerator path, so any drift here was introduced by the
/// export pipeline, not the comparison.
final class ColorFidelityTests: XCTestCase {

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
            .appendingPathComponent("alphasub-color-\(UUID().uuidString).\(ext)")
        outputs.append(url)
        return url
    }

    private func centerPixel(of url: URL, at seconds: Double) async throws -> (r: Int, g: Int, b: Int) {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (image, _) = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * 4 * h)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let p = (h / 2) * w * 4 + (w / 4) * 4   // off-center: away from any subtitle
        return (Int(data[p]), Int(data[p + 1]), Int(data[p + 2]))
    }

    private func assertColorMatch(_ a: (r: Int, g: Int, b: Int), _ b: (r: Int, g: Int, b: Int),
                                  tolerance: Int, _ message: String) {
        XCTAssertLessThanOrEqual(abs(a.r - b.r), tolerance, "\(message) — R \(a) vs \(b)")
        XCTAssertLessThanOrEqual(abs(a.g - b.g), tolerance, "\(message) — G \(a) vs \(b)")
        XCTAssertLessThanOrEqual(abs(a.b - b.b), tolerance, "\(message) — B \(a) vs \(b)")
    }

    /// ProRes master with an ACTIVE overlay (so frames flow through the
    /// CoreImage composite, not the pass-through) must keep source color.
    func testProResCompositePreservesColor() async throws {
        guard let preset = PresetCatalog.builtIn.first(where: { $0.id == "prores-422" }) else {
            XCTFail("preset missing"); return
        }
        var effective = preset
        effective.subtitleDefault = .burnIn
        var job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mov"), preset: effective)
        var track = Track(name: "T", subtitles: [
            Subtitle(startTime: Timecode(h: 0, m: 0, s: 0, f: 0, frameRate: .fps25),
                     endTime: Timecode(h: 0, m: 0, s: 2, f: 0, frameRate: .fps25),
                     textBlocks: [TextBlock(plainText: "COLOR")]),
        ])
        track.frameRate = .fps25
        job.burnInTrack = track

        try await VideoExportEngine().run(job) { _ in }

        let source = try await centerPixel(of: fixtureURL, at: 1.0)
        let exported = try await centerPixel(of: job.outputURL, at: 1.0)
        // ProRes 422 at these flat colors is visually lossless; ±6 covers
        // 4:2:2 chroma resampling. A gamma shift moves values 20–40 steps.
        assertColorMatch(source, exported, tolerance: 6,
                         "ProRes composite shifted color")
    }

    /// H.264 with scaling (non-identity geometry, CI path) must keep color.
    func testH264ScaledExportPreservesColor() async throws {
        guard let preset = PresetCatalog.builtIn.first(where: { $0.id == "youtube-1080p" }) else {
            XCTFail("preset missing"); return
        }
        var effective = preset
        effective.subtitleDefault = SubtitleMode.none
        let job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mp4"), preset: effective)

        try await VideoExportEngine().run(job) { _ in }

        let source = try await centerPixel(of: fixtureURL, at: 1.0)
        let exported = try await centerPixel(of: job.outputURL, at: 1.0)
        // H.264 8-bit 4:2:0 on flat color: ±10. Gamma shift = 20–40 steps.
        assertColorMatch(source, exported, tolerance: 10,
                         "H.264 scaled export shifted color")
    }

    /// The output must carry the source's color tags, not a hardcoded set.
    func testExportPropagatesSourceColorTags() async throws {
        guard let preset = PresetCatalog.builtIn.first(where: { $0.id == "youtube-1080p" }) else {
            XCTFail("preset missing"); return
        }
        var effective = preset
        effective.subtitleDefault = SubtitleMode.none
        let job = VideoExportJob(sourceURL: fixtureURL, outputURL: outputURL("mp4"), preset: effective)
        try await VideoExportEngine().run(job) { _ in }

        func tags(_ url: URL) async throws -> (String?, String?, String?) {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first,
                  let desc = try await track.load(.formatDescriptions).first else { return (nil, nil, nil) }
            func ext(_ key: CFString) -> String? {
                CMFormatDescriptionGetExtension(desc, extensionKey: key) as? String
            }
            return (ext(kCMFormatDescriptionExtension_ColorPrimaries),
                    ext(kCMFormatDescriptionExtension_TransferFunction),
                    ext(kCMFormatDescriptionExtension_YCbCrMatrix))
        }
        let src = try await tags(fixtureURL)
        let out = try await tags(job.outputURL)
        if src.0 != nil {
            XCTAssertEqual(out.0, src.0, "primaries tag should match the source")
            XCTAssertEqual(out.2, src.2, "matrix tag should match the source")
        }
    }
}

/// The writer accepts only a whitelist of color-tag values; source files can
/// carry others ("UseGamma" from Resolve, "SMPTE_ST_428_1" from DCDM) which
/// made AVAssetWriterInput throw. Sanitizer must map them to legal values.
final class WriterColorTagSanitizerTests: XCTestCase {

    func testKnownTagsPassThrough() {
        let out = WriterColorTags.sanitize(
            ["primaries": "P3_D65", "transfer": "SMPTE_ST_2084_PQ", "matrix": "ITU_R_2020"])
        XCTAssertEqual(out?[AVVideoColorPrimariesKey] as? String, "P3_D65")
        XCTAssertEqual(out?[AVVideoTransferFunctionKey] as? String, "SMPTE_ST_2084_PQ")
        XCTAssertEqual(out?[AVVideoYCbCrMatrixKey] as? String, "ITU_R_2020")
    }

    func testUnknownTransferFallsBackTo709() {
        let out = WriterColorTags.sanitize(
            ["primaries": "ITU_R_709_2", "transfer": "UseGamma", "matrix": "ITU_R_709_2"])
        XCTAssertEqual(out?[AVVideoTransferFunctionKey] as? String, "ITU_R_709_2")
    }

    func testDCDMTagsFallBackTo709() {
        let out = WriterColorTags.sanitize(
            ["primaries": "P3_DCI", "transfer": "SMPTE_ST_428_1", "matrix": "ITU_R_709_2"])
        XCTAssertEqual(out?[AVVideoColorPrimariesKey] as? String, "ITU_R_709_2")
        XCTAssertEqual(out?[AVVideoTransferFunctionKey] as? String, "ITU_R_709_2")
    }

    func testIncompleteTagsReturnNil() {
        XCTAssertNil(WriterColorTags.sanitize(["primaries": "ITU_R_709_2"]))
    }
}
