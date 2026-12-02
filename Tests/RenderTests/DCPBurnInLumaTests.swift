import XCTest
import AVFoundation
import CoreVideo
import AlphaSubCore
import AlphaSubColor
@testable import AlphaSubRender

/// Paul, 2026-09-11: a video exported from a DCP with burned-in subtitles
/// pulsed — the picture's luma changed whenever a subtitle was on screen. The
/// DCP's frames arrive tagged with the exact space they were converted into
/// (`ColorSpace.tag`); a frame without a subtitle reached the writer with that
/// tag, and one with a subtitle reached it as a fresh, untagged composite. The
/// writer colour-matched the first and not the second.
///
/// The subtitle is on for the first second only; a pixel away from it is read
/// at 0.5 s (composited) and 1.5 s (passed through) from the same file.
final class DCPBurnInLumaTests: XCTestCase {

    private struct TaggedDCPSource: DCPExportSource {
        let audioURL: URL? = nil
        let sourceSize = CGSize(width: 640, height: 360)
        let frameCount = 48
        let fps: Double = 24
        let colorSpace: ColorSpace

        func frame(at index: Int) async throws -> CVPixelBuffer {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 640, 360, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferCGImageCompatibilityKey: true,
                                 kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &buffer)
            guard let pixels = buffer else { throw VideoExportError.sourceUnreadable("stub") }
            CVPixelBufferLockBaseAddress(pixels, [])
            let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(pixels)
            for y in 0..<360 { for x in 0..<640 {
                let p = y * stride + x * 4
                base[p] = 70; base[p + 1] = 110; base[p + 2] = 150; base[p + 3] = 255   // B G R A
            } }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            // As the DCP playback layer hands its frames over.
            colorSpace.tag(pixels)
            return pixels
        }
    }

    private var outputs: [URL] = []

    override func tearDown() {
        for url in outputs { try? FileManager.default.removeItem(at: url) }
        outputs = []
    }

    func testEveryExportSpaceHoldsItsLumaWhenASubtitleComesAndGoes() async throws {
        var failures: [String] = []
        for space in ColorSpace.allCases {
            let preset = try XCTUnwrap(PresetCatalog.builtIn.first { $0.id == "prores-422" })
            var effective = preset
            effective.subtitleDefault = .burnIn
            effective.colorSpace = space
            let output = FileManager.default.temporaryDirectory
                .appendingPathComponent("alphasub-dcpluma-\(UUID().uuidString).mov")
            outputs.append(output)
            var job = VideoExportJob(sourceURL: output, outputURL: output, preset: effective)
            job.dcpSource = TaggedDCPSource(colorSpace: space)
            var track = Track(name: "T", subtitles: [
                Subtitle(startTime: Timecode(h: 0, m: 0, s: 0, f: 0, frameRate: .fps24),
                         endTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
                         textBlocks: [TextBlock(plainText: "LUMA")]),
            ])
            track.frameRate = .fps24
            job.burnInTrack = track
            do {
                try await VideoExportEngine().run(job) { _ in }
            } catch {
                failures.append("\(space.rawValue): export failed — \(error.localizedDescription)")
                continue
            }
            let with = try await pixel(of: output, at: 0.5)
            let without = try await pixel(of: output, at: 1.5)
            let worst = max(abs(with.r - without.r), abs(with.g - without.g), abs(with.b - without.b))
            print("DCP LUMA \(space.rawValue): with subtitle \(with), without \(without), Δ\(worst)")
            if worst > 2 {
                failures.append("\(space.rawValue): \(with) with a subtitle, \(without) without (Δ\(worst))")
            }
        }
        XCTAssertTrue(failures.isEmpty, "The picture changes when a subtitle comes and goes:\n" + failures.joined(separator: "\n"))
    }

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
