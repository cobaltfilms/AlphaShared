import XCTest
import AVFoundation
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

    /// Two passes on one encrypted sound — a re-read still running when the
    /// composition is loaded again — each decrypt to a file of their own: one
    /// shared by name was rewritten and deleted under the other's ffmpeg.
    func testTwoPassesOnOneEncryptedSoundDecryptToFilesOfTheirOwn() throws {
        let frames = 48
        let mxf = scratch.appendingPathComponent("\(UUID().uuidString).mxf")
        _ = try SMPTEMXFWriter.writeSilence(channels: 6, editRateNum: 24, durationFrames: frames,
                                            interOpLabels: false, assetUUID: UUID(), to: mxf)
        let keyID = UUID()
        var sound = DCPAssetRef(kind: .sound, editRateNum: 24, intrinsicDuration: frames,
                                duration: frames, filePath: mxf.path)
        sound.keyID = keyID
        let composition = DCPComposition(standard: .smpte, title: "encrypted",
                                         reels: [DCPReel(sound: sound)])
        defer { try? FileManager.default.removeItem(at: DCPMediaExtractor.cacheDirectory(for: composition)) }

        // A stand-in asdcp-unwrap: says where it writes, writes part of the
        // "plaintext", waits so the two passes overlap, then all of it.
        let log = scratch.appendingPathComponent("outputs.log")
        let tool = scratch.appendingPathComponent("asdcp-unwrap")
        try """
            #!/bin/sh
            echo "$4" >> "\(log.path)"
            head -c 100 "$3" > "$4"
            sleep 0.5
            cat "$3" > "$4"
            """.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)

        var results: [Result<URL, Error>?] = [nil, nil]
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 2) { pass in
            let extractor = DCPMediaExtractor()
            extractor.contentKeys = [keyID: Data(repeating: 0x42, count: 16)]
            extractor.asdcpUnwrapOverride = tool.path
            let result = Result { try extractor.extractDiscreteAudio(composition: composition, channelLimit: nil) }
            lock.lock(); results[pass] = result; lock.unlock()
        }

        let outputs = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(outputs.count, 2)
        XCTAssertEqual(Set(outputs).count, 2, "the two passes decrypted to one file: \(outputs)")
        for result in results {
            let wav = try XCTUnwrap(result).get()
            let data = try Data(contentsOf: wav)
            XCTAssertEqual(data.count, 44 + frames * 2_000 * 6 * 2)
            XCTAssertTrue(data.dropFirst(44).allSatisfy { $0 == 0 }, "silence in, silence out")
        }
        let leftovers = try FileManager.default.contentsOfDirectory(
            atPath: DCPMediaExtractor.cacheDirectory(for: composition).path).filter { $0.hasPrefix("decrypt-") }
        XCTAssertEqual(leftovers, [], "decrypted essence left on disk")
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

    private func le64(_ d: Data, _ at: Int) -> Int {
        Int(d.subdata(in: at ..< at + 8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }.littleEndian)
    }

    // MARK: Past 4 GiB

    func testPlainWAVUpToTheLimitRF64Past() {
        let limit = DCPMediaExtractor.plainWAVDataLimit
        let plain = DCPMediaExtractor.wavHeader(dataBytes: limit, channels: 6, sampleRate: 48_000, bitsPerSample: 16)
        XCTAssertEqual(plain.count, 44)
        XCTAssertEqual(String(data: plain.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(le32(plain, 4), Int(UInt32.max))
        XCTAssertEqual(le32(plain, 40), limit)

        let past = limit + 12   // one more sample frame of 5.1
        let rf64 = DCPMediaExtractor.wavHeader(dataBytes: past, channels: 6, sampleRate: 48_000, bitsPerSample: 16)
        XCTAssertEqual(rf64.count, 80)
        XCTAssertEqual(String(data: rf64.prefix(4), encoding: .ascii), "RF64")
        XCTAssertEqual(le32(rf64, 4), Int(UInt32.max))
        XCTAssertEqual(String(data: rf64.subdata(in: 12 ..< 16), encoding: .ascii), "ds64")
        XCTAssertEqual(le32(rf64, 16), 28)
        XCTAssertEqual(le64(rf64, 20), 72 + past)        // the file less 8 bytes
        XCTAssertEqual(le64(rf64, 28), past)
        XCTAssertEqual(le64(rf64, 36), past / 12)
        XCTAssertEqual(String(data: rf64.subdata(in: 48 ..< 52), encoding: .ascii), "fmt ")
        XCTAssertEqual(String(data: rf64.subdata(in: 72 ..< 76), encoding: .ascii), "data")
        XCTAssertEqual(le32(rf64, 76), Int(UInt32.max))
    }

    /// The duration AVFoundation — what the transport plays through — reads
    /// from each header, on sparse files that occupy no disk.
    private func duration(dataBytes: Int, channels: Int) async throws -> Double {
        let url = scratch.appendingPathComponent("\(UUID().uuidString).wav")
        let header = DCPMediaExtractor.wavHeader(dataBytes: dataBytes, channels: channels,
                                                 sampleRate: 48_000, bitsPerSample: 16)
        FileManager.default.createFile(atPath: url.path, contents: header)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(header.count + dataBytes))
        try handle.close()
        return try await AVURLAsset(url: url).load(.duration).seconds
    }

    func testAVFoundationReadsTheFullLengthOnBothSidesOfTheLimit() async throws {
        // 5.1 at 48 kHz, 16-bit: 576,000 bytes a second.
        let below = 7_000 * 576_000          // 4.03 GB, 116.7 min
        let above = 8_681 * 576_000          // 5.0 GB, 144.7 min
        XCTAssertLessThan(below, DCPMediaExtractor.plainWAVDataLimit)
        let short = try await duration(dataBytes: below, channels: 6)
        XCTAssertEqual(short, 7_000, accuracy: 0.01)
        let long = try await duration(dataBytes: above, channels: 6)
        XCTAssertEqual(long, 8_681, accuracy: 0.01, "past 4 GiB the sound must not stop early")
        // 7.1 crosses the limit sooner.
        let eight = try await duration(dataBytes: 6_000 * 768_000, channels: 8)
        XCTAssertEqual(eight, 6_000, accuracy: 0.01)
    }

    // MARK: Failure, cancellation, two passes at once

    private func scratchLeftovers(_ composition: DCPComposition) -> [String] {
        let dir = DCPMediaExtractor.cacheDirectory(for: composition)
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".raw") }
    }

    func testAFailedPassCachesNothingAndLeavesNoScratch() throws {
        var reels = [try silentReel(frames: 48, reelFrames: 48)]
        reels.append(DCPReel(picture: DCPAssetRef(kind: .picture, editRateNum: 24, intrinsicDuration: 48, duration: 48),
                             sound: DCPAssetRef(kind: .sound, editRateNum: 24, intrinsicDuration: 48, duration: 48,
                                                filePath: scratch.appendingPathComponent("missing.mxf").path)))
        let composition = DCPComposition(standard: .smpte, title: "failed", reels: reels)
        defer { try? FileManager.default.removeItem(at: DCPMediaExtractor.cacheDirectory(for: composition)) }
        XCTAssertThrowsError(try DCPMediaExtractor().extractDiscreteAudio(composition: composition, channelLimit: 6))
        XCTAssertNil(DCPMediaExtractor.cachedDiscreteAudioURL(for: composition, channelLimit: 6))
        XCTAssertEqual(scratchLeftovers(composition), [])
    }

    func testACancelledPassCachesNothingAndLeavesNoScratch() throws {
        // Long enough to be caught running: forty reels, each its own ffmpeg.
        let reel = try silentReel(frames: 2_400, reelFrames: 2_400)
        let composition = DCPComposition(standard: .smpte, title: "cancelled",
                                         reels: Array(repeating: reel, count: 40))
        defer { try? FileManager.default.removeItem(at: DCPMediaExtractor.cacheDirectory(for: composition)) }
        let extractor = DCPMediaExtractor()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { extractor.cancel() }
        XCTAssertThrowsError(try extractor.extractDiscreteAudio(composition: composition, channelLimit: 6)) { error in
            guard case DCPMediaExtractor.ExtractError.cancelled = error else {
                return XCTFail("expected a cancellation, got \(error)")
            }
        }
        XCTAssertNil(DCPMediaExtractor.cachedDiscreteAudioURL(for: composition, channelLimit: 6))
        XCTAssertEqual(scratchLeftovers(composition), [])
    }

    func testTwoPassesAtOnceEachWriteTheirOwnScratch() throws {
        let reel = try silentReel(frames: 480, reelFrames: 480)
        let composition = DCPComposition(standard: .smpte, title: "twice", reels: Array(repeating: reel, count: 4))
        defer { try? FileManager.default.removeItem(at: DCPMediaExtractor.cacheDirectory(for: composition)) }
        let expected = 44 + 4 * 480 * 2_000 * 6 * 2
        let results = UnsafeMutableBufferPointer<Int>.allocate(capacity: 2)
        defer { results.deallocate() }
        DispatchQueue.concurrentPerform(iterations: 2) { i in
            let url = try? DCPMediaExtractor().extractDiscreteAudio(composition: composition, channelLimit: 6)
            results[i] = url.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? -1
        }
        XCTAssertEqual(Array(results), [expected, expected])
        let wav = try XCTUnwrap(DCPMediaExtractor.cachedDiscreteAudioURL(for: composition, channelLimit: 6))
        XCTAssertEqual(try Data(contentsOf: wav).count, expected)
        XCTAssertEqual(scratchLeftovers(composition), [])
    }
}
