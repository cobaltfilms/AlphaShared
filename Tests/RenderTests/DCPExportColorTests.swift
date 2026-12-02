import XCTest
import AVFoundation
import CoreVideo
import AlphaSubCore
import AlphaSubColor
@testable import AlphaSubRender

/// The DCP direct-decode export path used to hard-code Rec.709 at both ends:
/// the decoder converted to it and the writer tagged it, and the two agreed
/// only because nobody had ever changed either. Now the preset picks the
/// space, so these tests check the choice survives the whole way to the file's
/// format description.
final class DCPExportColorTests: XCTestCase {

    /// A DCP source that hands back a fixed colour, in whatever space it says
    /// it is in. Enough to drive the engine's DCP path without a real package.
    private struct StubDCPSource: DCPExportSource {
        let audioURL: URL? = nil
        let sourceSize = CGSize(width: 128, height: 96)
        let frameCount = 12
        let fps: Double = 24
        let colorSpace: ColorSpace
        /// BGRA of the colour every frame is filled with.
        let fill: (b: UInt8, g: UInt8, r: UInt8)

        func frame(at index: Int) async throws -> CVPixelBuffer {
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(kCFAllocatorDefault,
                                             Int(sourceSize.width), Int(sourceSize.height),
                                             kCVPixelFormatType_32BGRA,
                                             [kCVPixelBufferCGImageCompatibilityKey: true,
                                              kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary,
                                             &buffer)
            guard status == kCVReturnSuccess, let pixelBuffer = buffer else {
                throw VideoExportError.sourceUnreadable("stub buffer allocation failed")
            }
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
            if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
                let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
                let pointer = base.assumingMemoryBound(to: UInt8.self)
                for y in 0..<Int(sourceSize.height) {
                    for x in 0..<Int(sourceSize.width) {
                        let p = y * stride + x * 4
                        pointer[p] = fill.b
                        pointer[p + 1] = fill.g
                        pointer[p + 2] = fill.r
                        pointer[p + 3] = 255
                    }
                }
            }
            colorSpace.tag(pixelBuffer)
            return pixelBuffer
        }
    }

    private var outputs: [URL] = []

    override func tearDown() {
        for url in outputs { try? FileManager.default.removeItem(at: url) }
        outputs = []
    }

    private func outputURL() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-dcpcolor-\(UUID().uuidString).mov")
        outputs.append(url)
        return url
    }

    private func colorTags(of url: URL) async throws -> (primaries: String?, transfer: String?, matrix: String?) {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
              let desc = try await track.load(.formatDescriptions).first else {
            return (nil, nil, nil)
        }
        func extension_(_ key: CFString) -> String? {
            CMFormatDescriptionGetExtension(desc, extensionKey: key) as? String
        }
        return (extension_(kCMFormatDescriptionExtension_ColorPrimaries),
                extension_(kCMFormatDescriptionExtension_TransferFunction),
                extension_(kCMFormatDescriptionExtension_YCbCrMatrix))
    }

    private func export(colorSpace: ColorSpace, presetColorSpace: ColorSpace?) async throws -> URL {
        guard var preset = PresetCatalog.builtIn.first(where: { $0.id == "prores-422" }) else {
            throw XCTSkip("prores-422 preset missing")
        }
        preset.subtitleDefault = SubtitleMode.none
        preset.colorSpace = presetColorSpace
        var job = VideoExportJob(sourceURL: outputURL(), outputURL: outputURL(), preset: preset)
        job.dcpSource = StubDCPSource(colorSpace: colorSpace, fill: (b: 40, g: 128, r: 200))
        try await VideoExportEngine().run(job) { _ in }
        return job.outputURL
    }

    func testOutputIsTaggedWithTheSourcesDeclaredSpace() async throws {
        let url = try await export(colorSpace: .p3D65, presetColorSpace: .p3D65)
        let tags = try await colorTags(of: url)
        XCTAssertEqual(tags.primaries, AVVideoColorPrimaries_P3_D65,
                       "a P3-D65 export must not be tagged Rec.709")
        XCTAssertEqual(tags.matrix, AVVideoYCbCrMatrix_ITU_R_709_2)
    }

    func testRec709OutputKeepsRec709Tags() async throws {
        let url = try await export(colorSpace: .rec709, presetColorSpace: .rec709)
        let tags = try await colorTags(of: url)
        XCTAssertEqual(tags.primaries, AVVideoColorPrimaries_ITU_R_709_2)
        XCTAssertEqual(tags.transfer, AVVideoTransferFunction_ITU_R_709_2)
    }

    func testDCPPixelsSurviveTheExportUnchanged() async throws {
        // The engine must not apply a second colour transform on top of the
        // one the decoder already did.
        let url = try await export(colorSpace: .rec709, presetColorSpace: .rec709)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (image, _) = try await generator.image(at: CMTime(seconds: 0.2, preferredTimescale: 600))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8,
                                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        // ProRes 422 on a flat colour: +-6 covers chroma resampling.
        XCTAssertEqual(Int(pixel[0]), 200, accuracy: 6, "R shifted")
        XCTAssertEqual(Int(pixel[1]), 128, accuracy: 6, "G shifted")
        XCTAssertEqual(Int(pixel[2]), 40, accuracy: 6, "B shifted")
    }

    // MARK: Tag mapping

    func testEveryColorSpaceMapsToLegalWriterTags() {
        for space in ColorSpace.allCases {
            let tags = WriterColorTags.tags(for: space)
            let primaries = tags[AVVideoColorPrimariesKey] as? String
            let transfer = tags[AVVideoTransferFunctionKey] as? String
            let matrix = tags[AVVideoYCbCrMatrixKey] as? String
            XCTAssertTrue(WriterColorTags.primaries.contains(primaries ?? ""), space.rawValue)
            XCTAssertTrue(WriterColorTags.transfer.contains(transfer ?? ""), space.rawValue)
            XCTAssertTrue(WriterColorTags.matrix.contains(matrix ?? ""), space.rawValue)
        }
    }

    func testWideGamutSpacesKeepTheirPrimaries() {
        for space in [ColorSpace.dciP3, .p3D65] {
            let tags = WriterColorTags.tags(for: space)
            XCTAssertEqual(tags[AVVideoColorPrimariesKey] as? String,
                           AVVideoColorPrimaries_P3_D65, space.rawValue)
        }
        for space in [ColorSpace.sRGB, .rec709, .rec709Gamma22] {
            let tags = WriterColorTags.tags(for: space)
            XCTAssertEqual(tags[AVVideoColorPrimariesKey] as? String,
                           AVVideoColorPrimaries_ITU_R_709_2, space.rawValue)
        }
    }

    // MARK: Preset plumbing

    func testPresetColorSpaceIsOptionalAndDefaultsToUnset() {
        let plain = ExportPreset(id: "t", name: "t", platform: .custom, container: .mov,
                                 video: .proRes(.proRes422), audio: .pcm24)
        XCTAssertNil(plain.colorSpace, "unset must mean leave the source alone")
    }

    func testMasteringPresetsDeclareRec709() throws {
        for id in ["prores-422hq", "dnxhr-hqx", "reference-h264"] {
            let preset = try XCTUnwrap(PresetCatalog.builtIn.first { $0.id == id })
            XCTAssertEqual(preset.colorSpace, .rec709, id)
        }
        let wide = try XCTUnwrap(PresetCatalog.builtIn.first { $0.id == "prores-422hq-p3d65" })
        XCTAssertEqual(wide.colorSpace, .p3D65)
    }

    func testPresetsWithoutAColorSpaceStillDecodeFromLegacyJSON() throws {
        // User presets are persisted as JSON; one written before this field
        // existed must still load, or every custom preset vanishes on update.
        // Built by encoding a current preset and deleting the key, so the
        // fixture cannot drift out of step with the rest of the model.
        var source = ExportPreset(id: "user-1", name: "Mine", platform: .custom,
                                  container: .mov, video: .proRes(.proRes422),
                                  audio: .pcm24, colorSpace: .p3D65, isBuiltIn: false)
        source.colorSpace = .p3D65
        let encoded = try JSONSerialization.jsonObject(
            with: try JSONEncoder().encode(source)) as? [String: Any] ?? [:]
        XCTAssertNotNil(encoded["colorSpace"], "the field must be persisted at all")
        var legacy = encoded
        legacy.removeValue(forKey: "colorSpace")

        let data = try JSONSerialization.data(withJSONObject: legacy)
        let preset = try JSONDecoder().decode(ExportPreset.self, from: data)
        XCTAssertNil(preset.colorSpace)
        XCTAssertEqual(preset.id, "user-1")
    }
}
