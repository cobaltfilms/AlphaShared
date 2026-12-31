import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead
import AlphaSubDCPPlayback
import AlphaSubRender
@testable import AlphaSubVideoExport

/// The whole way, on a real package: a master queued as the Export Video
/// window queues it, run to its end, and the file read back.
///
/// The other tests of the export's sound each hold one end: the extraction
/// makes 24 bits, the engine writes the 24 bits it is given, the queue gives
/// a file back. None of them shows that the job is handed the 24-bit file and
/// not the 16-bit one the player made of the same mix — the fall-back that
/// was the defect — nor that nothing is left in the cache once a real render
/// has ended. This one does, sample for sample.
///
/// Needs a short DCP with a 5.1 in `ALPHASHARED_FIXTURES`, and the decoder;
/// skipped without them.
@MainActor
final class ExportSoundEndToEndTests: XCTestCase {

    private var scratch: URL!
    private var composition: DCPComposition!

    override func setUpWithError() throws {
        #if !arch(arm64)
        throw XCTSkip("no direct decode on this Mac")
        #else
        try XCTSkipIf(FFTool.ffmpeg == nil || FFTool.ffprobe == nil, "no ffmpeg to read the file with")
        try XCTSkipIf(!GrokDecoder().isAvailable, "no Grok decoder: no direct decode")
        let fm = FileManager.default
        let package = ["reels-smpte-ov", "feature-smpte-ov"].map { PrivateFixtures.fixture($0) }.first { url in
            (fm.fileExists(atPath: url.appendingPathComponent("ASSETMAP.xml").path)
                || fm.fileExists(atPath: url.appendingPathComponent("ASSETMAP").path))
                && ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).contains { $0.lowercased().hasSuffix(".mxf") }
        }
        guard let package else {
            throw XCTSkip(PrivateFixtures.skipMessage("reels-smpte-ov", in: PrivateFixtures.fixturesVariable))
        }
        let read = try DCPPackageReader.read(packageURL: package).composition
        let frames = read.reels.reduce(0) { $0 + $1.durationEditUnits }
        try XCTSkipIf(Double(frames) / read.editRate > 120, "longer than two minutes: this test exports all of it")
        try XCTSkipIf(read.reels.contains { $0.picture?.keyID != nil || $0.sound?.keyID != nil },
                      "encrypted: this test brings no key")
        composition = read
        scratch = fm.temporaryDirectory
            .appendingPathComponent("export-sound-whole-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        #endif
    }

    override func tearDown() {
        if let composition {
            try? FileManager.default.removeItem(at: DCPMediaExtractor.cacheDirectory(for: composition))
        }
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    /// Queues a ProRes 422 HQ of the package with that sound, as the window
    /// does, and waits for it. Returns the file, and the sound the job held.
    private func export(_ sound: DCPExportSound) async throws -> (file: URL, held: URL) {
        let model = VideoExportModel()
        let master = try XCTUnwrap(PresetCatalog.builtIn.first { $0.id == "prores-422hq" })
        model.selectPreset(master)
        await model.refreshSound(for: composition)
        let input = VideoExportInput(dcpComposition: composition)
        try XCTSkipIf(!model.offersSurround(for: input, preset: master),
                      "not a 5.1 as far as can be told: the choice of the sound is not offered")
        model.dcpSound = sound
        let file = scratch.appendingPathComponent("\(UUID().uuidString).mov")

        model.enqueue(input: input, outputURL: file)

        let job = try XCTUnwrap(model.jobs.first?.id, "nothing was queued")
        let held = try XCTUnwrap(model.exportSounds.sound(of: job), "the job holds no sound of its own")
        XCTAssertEqual(held, VideoExportModel.exportSoundURL(for: composition, sound: sound))
        let deadline = Date().addingTimeInterval(900)
        waiting: while Date() < deadline {
            switch model.jobs[0].state {
            case .done: break waiting
            case .failed(let why): XCTFail("the export failed: \(why)"); break waiting
            case .cancelled: XCTFail("cancelled"); break waiting
            default: try await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        guard case .done = model.jobs[0].state else {
            XCTFail("the export did not end: \(model.jobs[0].state)")
            return (file, held)
        }
        // The run gives its sound back after it has said it is done.
        while ExportSoundLease.holderCount(of: held) > 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return (file, held)
    }

    private func run(_ tool: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
        return data
    }

    /// Codec, channels and sample size of the file's first sound track.
    private func soundTrack(of file: URL) throws -> [String: String] {
        let text = String(decoding: try run(try XCTUnwrap(FFTool.ffprobe), [
            "-v", "error", "-select_streams", "a:0",
            "-show_entries", "stream=codec_name,channels,bits_per_raw_sample",
            "-of", "default=noprint_wrappers=1", file.path]), as: UTF8.self)
        var found: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { found[String(parts[0])] = String(parts[1]) }
        }
        return found
    }

    /// The file's sound as it is stored, 24 bits a sample.
    private func samples(of file: URL) throws -> Data {
        let raw = scratch.appendingPathComponent("\(UUID().uuidString).raw")
        _ = try run(try XCTUnwrap(FFTool.ffmpeg), ["-v", "error", "-y", "-i", file.path, "-map", "0:a:0",
                                                   "-f", "s24le", "-c:a", "pcm_s24le", raw.path])
        return try Data(contentsOf: raw)
    }

    /// The exported sound is `reference`'s, sample for sample, as far as
    /// both go — and they go the same length to within a frame of picture.
    private func assertSame(_ exported: Data, as reference: URL, channels: Int,
                            file: StaticString = #filePath, line: UInt = #line) throws {
        let wav = try Data(contentsOf: reference)
        XCTAssertEqual(Int(wav[34]) | Int(wav[35]) << 8, 24, "the reference is not 24-bit", file: file, line: line)
        let mix = wav.subdata(in: 44..<wav.count)
        let frame = channels * 3
        let common = min(exported.count, mix.count) / frame * frame
        XCTAssertGreaterThan(common, 48_000 * frame / 2, "less than half a second to compare", file: file, line: line)
        XCTAssertLessThanOrEqual(abs(exported.count - mix.count), 48_000 * frame / 12,
                                 "the file's sound is not the length of the package's", file: file, line: line)
        XCTAssertTrue(exported.prefix(common) == mix.prefix(common),
                      "the file's samples are not the 24-bit ones of the package", file: file, line: line)
        // A sound with nothing in its low eight bits would pass the line
        // above from a 16-bit file too.
        let low = stride(from: 0, to: common, by: 3).contains { mix[$0] != 0 }
        XCTAssertTrue(low, "this package's sound has nothing below 16 bits: it proves nothing here", file: file, line: line)
    }

    func testAStereoMasterIsThe24BitMixAndLeavesNoSoundBehind() async throws {
        // What the player has made of the same mix, and keeps.
        let players = try DCPMediaExtractor().extractAudio(composition: composition)

        let (file, held) = try await export(.stereoMix)

        XCTAssertFalse(FileManager.default.fileExists(atPath: held.path), "the export's sound outlived the export")
        XCTAssertTrue(FileManager.default.fileExists(atPath: players.path), "the player's file is not the export's")
        let track = try soundTrack(of: file)
        XCTAssertEqual(track["codec_name"], "pcm_s24le")
        XCTAssertEqual(track["channels"], "2")
        // The mix made again, straight from the package, at 24 bits.
        let reference = try DCPMediaExtractor().extractAudio(composition: composition, bitsPerSample: 24)
        try assertSame(try samples(of: file), as: reference, channels: 2)
        // And not the player's: the same mix at 16 bits is another sound.
        let sixteen = try Data(contentsOf: players)
        XCTAssertEqual(Int(sixteen[34]) | Int(sixteen[35]) << 8, 16)
    }

    func testA51MasterIsThe24BitChannelsAndLeavesNoSoundBehind() async throws {
        let players = try DCPMediaExtractor().extractDiscreteAudio(composition: composition, channelLimit: 6)

        let (file, held) = try await export(.surround51)

        XCTAssertFalse(FileManager.default.fileExists(atPath: held.path), "the export's sound outlived the export")
        XCTAssertTrue(FileManager.default.fileExists(atPath: players.path), "the player's file is not the export's")
        let track = try soundTrack(of: file)
        XCTAssertEqual(track["codec_name"], "pcm_s24le")
        XCTAssertEqual(track["channels"], "6")
        let reference = try DCPMediaExtractor().extractDiscreteAudio(composition: composition, channelLimit: 6,
                                                                     bitsPerSample: 24)
        try assertSame(try samples(of: file), as: reference, channels: 6)
    }
}
