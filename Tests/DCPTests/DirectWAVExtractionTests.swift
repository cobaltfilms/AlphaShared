import XCTest
import AlphaSubCore
import AlphaSubDCPNaming
@testable import AlphaSubDCPRead
import AlphaSubDCPWrite

/// The playback WAV is written header first, straight into place, instead of
/// being copied behind a header at the end (GitHub issue cobaltfilms/AlphaSub#6).
/// The header announces a length before a sample is read, so it has to be the
/// length that ends up in the file — reels padded and cut exactly as before.
final class DirectWAVExtractionTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        try XCTSkipIf(FFTool.ffmpeg == nil, "ffmpeg not installed")
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("direct-wav-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func silentReel(frames: Int, reelFrames: Int, channels: Int = 6) throws -> DCPReel {
        let url = scratch.appendingPathComponent("\(UUID().uuidString).mxf")
        _ = try SMPTEMXFWriter.writeSilence(channels: channels, editRateNum: 24,
                                            durationFrames: frames, interOpLabels: false,
                                            assetUUID: UUID(), to: url)
        // The reel's length comes from its picture: a sound file shorter than
        // its reel is padded, which is the case worth covering here.
        return DCPReel(picture: DCPAssetRef(kind: .picture, editRateNum: 24,
                                            intrinsicDuration: reelFrames, duration: reelFrames),
                       sound: DCPAssetRef(kind: .sound, editRateNum: 24, intrinsicDuration: frames,
                                          duration: frames, filePath: url.path))
    }

    private func le32(_ d: Data, _ at: Int) -> Int {
        Int(d.subdata(in: at ..< at + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
    }

    func testHeaderAnnouncesExactlyWhatFollows() throws {
        // Reel 1 full, reel 2 a sound file 12 frames short of its reel, reel 3
        // picture only: silence of its own length.
        var reels = [try silentReel(frames: 48, reelFrames: 48),
                     try silentReel(frames: 36, reelFrames: 48)]
        reels.append(DCPReel(picture: DCPAssetRef(kind: .picture, editRateNum: 24,
                                                  intrinsicDuration: 24, duration: 24)))
        let composition = DCPComposition(standard: .smpte, title: "direct", reels: reels)
        defer { try? FileManager.default.removeItem(at: DCPMediaExtractor.cacheDirectory(for: composition)) }

        let wav = try DCPMediaExtractor().extractDiscreteAudio(composition: composition, channelLimit: 6)
        let data = try Data(contentsOf: wav)

        let frames = (48 + 48 + 24) * 2_000          // 48 kHz at 24 fps
        let pcmBytes = frames * 6 * 2
        XCTAssertEqual(data.count, 44 + pcmBytes)
        XCTAssertEqual(String(data: data.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(le32(data, 4), 36 + pcmBytes)
        XCTAssertEqual(String(data: data.subdata(in: 36 ..< 40), encoding: .ascii), "data")
        XCTAssertEqual(le32(data, 40), pcmBytes)
        XCTAssertEqual(le32(data, 24), 48_000)
        XCTAssertTrue(data.dropFirst(44).allSatisfy { $0 == 0 }, "silence in, silence out")

        // No scratch left beside it, and the cache hands back the same file.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: wav.deletingLastPathComponent().path)
            .filter { $0.hasSuffix(".raw") }
        XCTAssertEqual(leftovers, [])
        XCTAssertEqual(DCPMediaExtractor.cachedDiscreteAudioURL(for: composition, channelLimit: 6), wav)
    }

    func testHeaderMatchesTheOneWrittenBefore() {
        // The bytes the copy-behind-a-header path wrote, for 1 s of 5.1.
        let header = DCPMediaExtractor.wavHeader(dataBytes: 576_000, channels: 6,
                                                 sampleRate: 48_000, bitsPerSample: 16)
        XCTAssertEqual(header.count, 44)
        XCTAssertEqual(le32(header, 16), 16)            // fmt chunk size
        XCTAssertEqual(le32(header, 28), 576_000)       // byte rate
        XCTAssertEqual(header[22], 6)                   // channels
        XCTAssertEqual(header[32], 12)                  // block align
        XCTAssertEqual(header[34], 16)                  // bits
    }
}
