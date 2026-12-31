import XCTest
import AVFoundation
import AlphaSubCore
import AlphaSubColor
@testable import AlphaSubRender

/// A DCP's sound is a 5.1 and the export carried only the two-channel
/// fold-down made for listening at a desk: a ProRes "master" of a 5.1 package
/// came out in stereo (seen 2026-12-31). The engine now writes what the WAV
/// it is handed holds — two channels, or the DCP's six.
///
/// What matters most with six is that none changes place: the centre of a
/// film is its dialogue, and a file with the dialogue in the LFE plays, looks
/// right in every probe and is wrong. So each channel here carries a level
/// of its own, and the file is read back channel by channel.
final class SurroundExportTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("surround-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// Grey frames, and the WAV to mux with them.
    private struct StubDCPSource: DCPExportSource {
        let audioURL: URL?
        let sourceSize = CGSize(width: 256, height: 144)
        let frameCount = 12
        let fps: Double = 24
        let colorSpace: ColorSpace = .rec709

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
                memset(base, 0x60, CVPixelBufferGetDataSize(pixelBuffer))
            }
            return pixelBuffer
        }
    }

    /// The level channel `index` holds, the same in every sample: 1000 for
    /// the first channel, 2000 for the second, and so on.
    private func level(_ index: Int) -> Int16 { Int16((index + 1) * 1000) }

    /// Half a second of 16-bit PCM at 48 kHz behind a plain 44-byte header,
    /// which is how the extractor writes the sound it takes from a DCP: a
    /// channel count and no channel mask.
    private func writeWAV(channels: Int, name: String) throws -> URL {
        let frames = 24_000
        var pcm = Data(capacity: frames * channels * 2)
        for _ in 0..<frames {
            for channel in 0..<channels {
                withUnsafeBytes(of: level(channel).littleEndian) { pcm.append(contentsOf: $0) }
            }
        }
        var header = Data()
        func append32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { header.append(contentsOf: $0) } }
        func append16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { header.append(contentsOf: $0) } }
        header.append(contentsOf: Array("RIFF".utf8)); append32(UInt32(36 + pcm.count))
        header.append(contentsOf: Array("WAVE".utf8))
        header.append(contentsOf: Array("fmt ".utf8)); append32(16)
        append16(1); append16(UInt16(channels)); append32(48_000)
        append32(UInt32(48_000 * channels * 2)); append16(UInt16(channels * 2)); append16(16)
        header.append(contentsOf: Array("data".utf8)); append32(UInt32(pcm.count))
        let url = scratch.appendingPathComponent(name)
        try (header + pcm).write(to: url)
        return url
    }

    private func export(presetID: String, wav: URL, name: String) async throws -> URL {
        var preset = try XCTUnwrap(PresetCatalog.builtIn.first { $0.id == presetID }, presetID)
        preset.subtitleDefault = .none
        let out = scratch.appendingPathComponent(name)
        var job = VideoExportJob(sourceURL: wav, outputURL: out, preset: preset)
        job.dcpSource = StubDCPSource(audioURL: wav)
        try await VideoExportEngine().run(job) { _ in }
        return out
    }

    /// The file's sound as it is stored: how many channels, under which
    /// layout, and the level found in each, a quarter of a second in.
    private func sound(of url: URL) async throws -> (channels: Int, layout: AudioChannelLayoutTag?,
                                                     bitmap: AudioChannelBitmap?, levels: [Int]) {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(tracks.first, "no sound in the file")
        let descriptions = try await track.load(.formatDescriptions)
        let description = try XCTUnwrap(descriptions.first)
        let format = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee)
        let channels = Int(format.mChannelsPerFrame)
        var layoutSize = 0
        let stored = CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &layoutSize)?.pointee
        let layout = stored?.mChannelLayoutTag
        let bitmap = stored?.mChannelBitmap

        // Read without naming a channel count or a layout: the channels come
        // in the order the file keeps them, with nothing re-mapped on the way.
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading(), reader.error?.localizedDescription ?? "")
        var samples = [Int16]()
        while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
            var length = 0
            var pointer: UnsafeMutablePointer<Int8>?
            CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
                                        totalLengthOut: &length, dataPointerOut: &pointer)
            guard let pointer else { continue }
            pointer.withMemoryRebound(to: Int16.self, capacity: length / 2) {
                samples.append(contentsOf: UnsafeBufferPointer(start: $0, count: length / 2))
            }
        }
        let frame = 12_000
        XCTAssertGreaterThan(samples.count, (frame + 1) * channels, "the file's sound is shorter than its picture")
        guard samples.count > (frame + 1) * channels else { return (channels, layout, bitmap, []) }
        return (channels, layout, bitmap, (0..<channels).map { Int(samples[frame * channels + $0]) })
    }

    /// ProRes through AVAssetWriter, as every ProRes 422 preset is written.
    func testAProResKeepsTheSixChannelsOfA51EachInItsPlace() async throws {
        let wav = try writeWAV(channels: 6, name: "six.wav")
        let out = try await export(presetID: "prores-422lt", wav: wav, name: "six.mov")
        let sound = try await sound(of: out)
        XCTAssertEqual(sound.channels, 6)
        XCTAssertEqual(sound.layout, kAudioChannelLayoutTag_MPEG_5_1_A, "L R C LFE Ls Rs")
        XCTAssertEqual(sound.levels, (0..<6).map { Int(level($0)) },
                       "a channel changed place, or level, between the WAV and the file")
    }

    /// ProRes 4444 XQ, the first master of the list, is written by ffmpeg
    /// into a QuickTime file: the same six channels, read back by the
    /// system as a 5.1 would be.
    func testAProRes4444XQKeepsTheSixChannelsOfA51EachInItsPlace() async throws {
        try XCTSkipIf(FFTool.ffmpeg == nil, "no ffmpeg to encode ProRes 4444 XQ with")
        let wav = try writeWAV(channels: 6, name: "six.wav")
        let out = try await export(presetID: "prores-4444xq", wav: wav, name: "six-xq.mov")
        let sound = try await sound(of: out)
        XCTAssertEqual(sound.channels, 6)
        XCTAssertEqual(sound.levels, (0..<6).map { Int(level($0)) },
                       "a channel changed place, or level, between the WAV and the file")
        // ffmpeg names the layout by its channels and not by a tag: the
        // same six, in the same order.
        XCTAssertEqual(sound.layout, kAudioChannelLayoutTag_UseChannelBitmap)
        XCTAssertEqual(sound.bitmap, [.bit_Left, .bit_Right, .bit_Center, .bit_LFEScreen,
                                      .bit_LeftSurround, .bit_RightSurround], "L R C LFE Ls Rs")
    }

    /// DNxHR through ffmpeg, the other road a master takes.
    func testADNxHRKeepsTheSixChannelsOfA51EachInItsPlace() async throws {
        try XCTSkipIf(FFTool.ffmpeg == nil, "no ffmpeg to encode DNxHR with")
        let wav = try writeWAV(channels: 6, name: "six.wav")
        let out = try await export(presetID: "dnxhr-sq", wav: wav, name: "six-dnx.mov")
        // Read back with ffmpeg: AVFoundation does not open a DNxHR file
        // on a Mac without the Avid codecs.
        let ffmpeg = try XCTUnwrap(FFTool.ffmpeg)
        let raw = scratch.appendingPathComponent("six-dnx.raw")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = ["-v", "error", "-y", "-i", out.path, "-map", "0:a:0",
                             "-f", "s16le", "-c:a", "pcm_s16le", raw.path]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let pcm = try Data(contentsOf: raw)
        // Six channels of 16 bits for half a second, no more and no less:
        // with another channel count the size would not be this one.
        XCTAssertEqual(pcm.count, 24_000 * 6 * 2, "not six channels for the length of the picture")
        let frame = 12_000
        let levels = (0..<6).map { channel -> Int in
            let offset = (frame * 6 + channel) * 2
            return Int(Int16(littleEndian: pcm.subdata(in: offset..<offset + 2)
                .withUnsafeBytes { $0.loadUnaligned(as: Int16.self) }))
        }
        XCTAssertEqual(levels, (0..<6).map { Int(level($0)) },
                       "a channel changed place, or level, between the WAV and the file")
    }

    /// The value channel `index` holds in a 24-bit file: its low byte is not
    /// zero, so a 16-bit stage anywhere on the way shows.
    private func level24(_ index: Int) -> Int { (index + 1) * 0x010203 }

    /// Half a second of 24-bit, six-channel PCM: what the extractor hands
    /// the engine for a DCP's 5.1.
    private func write24BitWAV(name: String) throws -> URL {
        let frames = 24_000, channels = 6
        var pcm = Data(capacity: frames * channels * 3)
        for _ in 0..<frames {
            for channel in 0..<channels {
                let value = UInt32(level24(channel))
                pcm.append(contentsOf: [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF)])
            }
        }
        var header = Data()
        func append32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { header.append(contentsOf: $0) } }
        func append16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { header.append(contentsOf: $0) } }
        header.append(contentsOf: Array("RIFF".utf8)); append32(UInt32(36 + pcm.count))
        header.append(contentsOf: Array("WAVE".utf8))
        header.append(contentsOf: Array("fmt ".utf8)); append32(16)
        append16(1); append16(UInt16(channels)); append32(48_000)
        append32(UInt32(48_000 * channels * 3)); append16(UInt16(channels * 3)); append16(24)
        header.append(contentsOf: Array("data".utf8)); append32(UInt32(pcm.count))
        let url = scratch.appendingPathComponent(name)
        try (header + pcm).write(to: url)
        return url
    }

    /// The six 24-bit values of the file's sound a quarter of a second in,
    /// read with ffmpeg at the size they are stored.
    private func values24(of url: URL) throws -> [Int] {
        let ffmpeg = try XCTUnwrap(FFTool.ffmpeg)
        let raw = scratch.appendingPathComponent("\(UUID().uuidString).raw")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = ["-v", "error", "-y", "-i", url.path, "-map", "0:a:0",
                             "-f", "s24le", "-c:a", "pcm_s24le", raw.path]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let pcm = try Data(contentsOf: raw)
        XCTAssertEqual(pcm.count, 24_000 * 6 * 3, "not six channels of 24 bits for the length of the picture")
        guard pcm.count == 24_000 * 6 * 3 else { return [] }
        let frame = 12_000
        return (0..<6).map { channel in
            let offset = (frame * 6 + channel) * 3
            return Int(pcm[offset]) | Int(pcm[offset + 1]) << 8 | Int(pcm[offset + 2]) << 16
        }
    }

    /// A DCP's sound is 24-bit. The first six-channel export was fed the
    /// 16-bit file the player listens to: the track said 24 bits and its
    /// samples had lost the low eight (seen on the files of 2026-12-31, the
    /// same as the package at 16 bits and not at 24).
    func testAProResKeepsAll24BitsOfEachSample() async throws {
        try XCTSkipIf(FFTool.ffmpeg == nil, "no ffmpeg to read the sound back with")
        let wav = try write24BitWAV(name: "six-24.wav")
        let out = try await export(presetID: "prores-422lt", wav: wav, name: "six-24.mov")
        XCTAssertEqual(try values24(of: out), (0..<6).map { level24($0) },
                       "a sample lost bits between the WAV and the file")
    }

    /// The same through ffmpeg, as DNxHR and ProRes 4444 XQ are written.
    func testADNxHRKeepsAll24BitsOfEachSample() async throws {
        try XCTSkipIf(FFTool.ffmpeg == nil, "no ffmpeg to encode DNxHR with")
        let wav = try write24BitWAV(name: "six-24.wav")
        let out = try await export(presetID: "dnxhr-sq", wav: wav, name: "six-24-dnx.mov")
        XCTAssertEqual(try values24(of: out), (0..<6).map { level24($0) },
                       "a sample lost bits between the WAV and the file")
    }

    /// A sound that is there and cannot be opened gave a file with no sound
    /// at all, and no error: the export now stops and says so.
    func testASoundThatCannotBeOpenedStopsTheExport() async throws {
        let broken = scratch.appendingPathComponent("broken.wav")
        try Data("not a sound file".utf8).write(to: broken)
        do {
            _ = try await export(presetID: "prores-422lt", wav: broken, name: "broken.mov")
            XCTFail("a file was written without the sound it was asked to carry")
        } catch let error as VideoExportError {
            guard case .soundUnreadable = error else { return XCTFail("\(error)") }
        }
    }

    /// A job that asks for the six channels is not written from two.
    func testASixChannelJobIsNotWrittenFromATwoChannelFile() async throws {
        let wav = try writeWAV(channels: 2, name: "two.wav")
        var preset = try XCTUnwrap(PresetCatalog.builtIn.first { $0.id == "prores-422lt" })
        preset.subtitleDefault = .none
        var job = VideoExportJob(sourceURL: wav, outputURL: scratch.appendingPathComponent("not-six.mov"),
                                 preset: preset)
        job.dcpSource = StubDCPSource(audioURL: wav)
        job.dcpSound = .surround51
        do {
            try await VideoExportEngine().run(job) { _ in }
            XCTFail("a two-channel file was written for a job that asked for the 5.1")
        } catch let error as VideoExportError {
            guard case .soundUnreadable = error else { return XCTFail("\(error)") }
        }
    }

    /// The fold-down is two channels in, two out, as it was.
    func testTheStereoFoldDownIsStillTwoChannels() async throws {
        let wav = try writeWAV(channels: 2, name: "two.wav")
        let out = try await export(presetID: "prores-422lt", wav: wav, name: "two.mov")
        let sound = try await sound(of: out)
        XCTAssertEqual(sound.channels, 2)
        XCTAssertEqual(sound.levels, [1000, 2000])
    }

    /// The choice says how many channels it means.
    func testTheSoundChoiceCountsItsChannels() {
        XCTAssertEqual(DCPExportSound.stereoMix.channelCount, 2)
        XCTAssertEqual(DCPExportSound.surround51.channelCount, 6)
    }
}
