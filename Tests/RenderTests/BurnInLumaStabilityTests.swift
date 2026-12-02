import XCTest
import AVFoundation
import CoreGraphics
import AlphaSubCore
@testable import AlphaSubRender

/// Paul, 2026-09-11: in a burned-in export the picture's luma changed while a
/// subtitle was on screen, so it pulsed on and off with the subtitles. A frame
/// with an overlay goes through the Core Image composite; a frame without one
/// is handed to the encoder as decoded. Both must reach the encoder as the
/// same pixels described the same way.
///
/// The subtitle is on for the first second only. A pixel away from it is read
/// at 0.5 s (composited) and 1.5 s (passed through) from the same export, and
/// the fixture is one flat colour throughout, so any difference between the
/// two came from the export.
final class BurnInLumaStabilityTests: XCTestCase {

    private var files: [URL] = []

    override func tearDown() {
        for url in files { try? FileManager.default.removeItem(at: url) }
        files = []
    }

    func testRec709MasterHoldsItsLuma() async throws {
        try await assertSteady(tags: TestMovieFactory.rec709Tags, presetID: "prores-422")
    }

    func testP3D65MasterHoldsItsLuma() async throws {
        try await assertSteady(tags: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ], presetID: "prores-422")
    }

    func testUntaggedMasterHoldsItsLuma() async throws {
        // Untagged, the decoder guesses the master's matrix, so only the
        // with/without comparison means anything.
        try await assertSteady(tags: nil, presetID: "prores-422", againstMaster: false)
    }

    func testH264ReferenceHoldsItsLuma() async throws {
        try await assertSteady(tags: TestMovieFactory.rec709Tags, presetID: "reference-h264")
    }

    func testP3D65ProResPresetHoldsItsLuma() async throws {
        try await assertSteady(tags: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ], presetID: "prores-422hq-p3d65")
    }

    // MARK: -

    private func assertSteady(tags: [String: Any]?, presetID: String, againstMaster: Bool = true,
                              file: StaticString = #filePath, line: UInt = #line) async throws {
        let source = try TestMovieFactory.makeMovie(colorTags: tags)
        files.append(source)
        let preset = try XCTUnwrap(PresetCatalog.builtIn.first { $0.id == presetID }, "preset \(presetID)")
        var effective = preset
        effective.subtitleDefault = .burnIn
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-luma-\(UUID().uuidString).\(preset.container == .mp4 ? "mp4" : "mov")")
        files.append(output)
        var job = VideoExportJob(sourceURL: source, outputURL: output, preset: effective)
        var track = Track(name: "T", subtitles: [
            Subtitle(startTime: Timecode(h: 0, m: 0, s: 0, f: 0, frameRate: .fps25),
                     endTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps25),
                     textBlocks: [TextBlock(plainText: "LUMA")]),
        ])
        track.frameRate = .fps25
        job.burnInTrack = track

        try await VideoExportEngine().run(job) { _ in }

        let withSubtitle = try await pixel(of: output, at: 0.5)
        let without = try await pixel(of: output, at: 1.5)
        let original = try await pixel(of: source, at: 1.5)
        // Same encoder, same flat colour, one file: the two should be the
        // same values. A tag mismatch moves them 10–40 steps.
        for (name, a, b) in [("R", withSubtitle.r, without.r), ("G", withSubtitle.g, without.g),
                             ("B", withSubtitle.b, without.b)] {
            XCTAssertLessThanOrEqual(abs(a - b), 2,
                "\(name) changes when the subtitle goes: \(withSubtitle) with it, \(without) without",
                file: file, line: line)
        }
        guard againstMaster else { return }
        for (name, a, b) in [("R", without.r, original.r), ("G", without.g, original.g),
                             ("B", without.b, original.b)] {
            XCTAssertLessThanOrEqual(abs(a - b), 6,
                "\(name) moved from the master: \(without) exported, \(original) master",
                file: file, line: line)
        }
    }

    /// A pixel halfway up and a quarter across: clear of a bottom subtitle.
    private func pixel(of url: URL, at seconds: Double) async throws -> (r: Int, g: Int, b: Int) {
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
        let p = (h / 2) * w * 4 + (w / 4) * 4
        return (Int(data[p]), Int(data[p + 1]), Int(data[p + 2]))
    }
}
