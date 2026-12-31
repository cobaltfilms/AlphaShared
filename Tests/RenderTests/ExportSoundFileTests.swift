import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead
import AlphaSubDCPPlayback
import AlphaSubRender
@testable import AlphaSubVideoExport

/// The sound file an export from a DCP reads is the export's own: 24 bits,
/// whichever mix it is, and gone once no queued job needs it.
///
/// Two things seen on 2026-12-31. The stereo mix was the 16-bit file the
/// player listens to, written into a master's 24-bit track with the low
/// eight bits empty. And the 24-bit 5.1 of a feature, eight gigabytes that
/// only the export reads, stayed in the media cache after the export.
@MainActor
final class ExportSoundFileTests: XCTestCase {

    private var scratch: URL!
    private var compositions: [DCPComposition] = []

    override func setUpWithError() throws {
        try XCTSkipIf(FFTool.ffmpeg == nil || FFTool.ffprobe == nil, "no ffmpeg to read the sound with")
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("export-sound-file-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
        for composition in compositions {
            try? FileManager.default.removeItem(at: DCPMediaExtractor.cacheDirectory(for: composition))
        }
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func preset(_ id: String) throws -> ExportPreset {
        try XCTUnwrap(PresetCatalog.builtIn.first { $0.id == id }, id)
    }

    /// One second of six 24-bit channels, each holding one value throughout.
    private func soundFile(_ values: [Int]) throws -> URL {
        let frames = 48_000
        var pcm = Data(capacity: frames * values.count * 3)
        for _ in 0..<frames {
            for value in values {
                let v = UInt32(truncatingIfNeeded: value) & 0xFFFFFF
                pcm.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF)])
            }
        }
        let wav = scratch.appendingPathComponent("reel-\(UUID().uuidString).wav")
        try (DCPMediaExtractor.wavHeader(dataBytes: pcm.count, channels: values.count,
                                         sampleRate: 48_000, bitsPerSample: 24) + pcm).write(to: wav)
        return wav
    }

    /// A one-reel composition with that sound. The picture is on disk as far
    /// as the composition says: nothing in these tests decodes it.
    private func composition(_ title: String, sound values: [Int]) throws -> DCPComposition {
        var comp = DCPComposition(standard: .smpte, title: title, editRateNum: 24, editRateDen: 1)
        comp.reels = [DCPReel(picture: DCPAssetRef(kind: .picture, editRateNum: 24,
                                                   intrinsicDuration: 24, duration: 24,
                                                   filePath: "/nonexistent/picture-\(UUID().uuidString).mxf"),
                              sound: DCPAssetRef(kind: .sound, editRateNum: 24, intrinsicDuration: 24,
                                                 duration: 24, filePath: try soundFile(values).path))]
        comp.metadata.mainSoundConfiguration = "51/L,R,C,LFE,Ls,Rs"
        compositions.append(comp)
        return comp
    }

    /// The two 24-bit samples in the middle of a stereo WAV, signed.
    private func middleFrame(of url: URL) throws -> (bits: Int, channels: Int, left: Int, right: Int) {
        let data = try Data(contentsOf: url)
        let bits = Int(data[34]) | Int(data[35]) << 8
        let channels = Int(data[22]) | Int(data[23]) << 8
        let bytes = bits / 8
        func sample(_ offset: Int) -> Int {
            var v = 0
            for i in 0..<bytes { v |= Int(data[offset + i]) << (8 * i) }
            let sign = 1 << (bits - 1)
            return (v ^ sign) - sign
        }
        let middle = 44 + 24_000 * channels * bytes
        return (bits, channels, sample(middle), sample(middle + bytes))
    }

    // MARK: The stereo mix is the DCP's 24 bits

    /// Left and right alone: the fold-down takes them as they are, so every
    /// one of their 24 bits is in the export's file — and not in the 16-bit
    /// file the player made of the same mix, which the export used to read.
    func testAStereoMixExportKeepsThe24BitsOfTheDCP() async throws {
        let left = 0x010203, right = -0x020407
        let composition = try composition("depth of a stereo mix", sound: [left, right, 0, 0, 0, 0])

        // What the player has already made.
        let players = try DCPMediaExtractor().extractAudio(composition: composition)

        let url = try await VideoExportModel.ensureStereoMixAudio(for: composition, contentKeys: [:])
        let exported = try XCTUnwrap(url)
        XCTAssertNotEqual(exported, players, "the export was handed the player's 16-bit file")
        XCTAssertEqual(exported, VideoExportModel.exportSoundURL(for: composition, sound: .stereoMix),
                       "the file a queued job holds is the file its run reads")

        let frame = try middleFrame(of: exported)
        XCTAssertEqual(frame.bits, 24)
        XCTAssertEqual(frame.channels, 2)
        XCTAssertEqual(frame.left, left, "every bit of the left channel")
        XCTAssertEqual(frame.right, right, "every bit of the right channel")

        // The player's file is still there, still its own 16 bits.
        let played = try middleFrame(of: players)
        XCTAssertEqual(played.bits, 16)
        XCTAssertEqual(played.left, left >> 8)

        // A second export of the same composition reads the same file.
        let again = try await VideoExportModel.ensureStereoMixAudio(for: composition, contentKeys: [:])
        XCTAssertEqual(again, exported)
    }

    /// The centre goes into both sides 3 dB down, and the sum is worth more
    /// than sixteen bits: 0x100000 × 0.707 is 741 343 and a fraction, which a
    /// 16-bit file could only hold as 741 120.
    func testTheFoldedCentreIsSummedAt24Bits() async throws {
        let centre = 0x100000
        let composition = try composition("centre of a stereo mix", sound: [0, 0, centre, 0, 0, 0])

        let url = try await VideoExportModel.ensureStereoMixAudio(for: composition, contentKeys: [:])
        let frame = try middleFrame(of: try XCTUnwrap(url))

        let expected = Int((Double(centre) * 0.707).rounded())
        XCTAssertEqual(frame.bits, 24)
        XCTAssertEqual(frame.left, frame.right)
        XCTAssertLessThanOrEqual(abs(frame.left - expected), 2, "\(frame.left) for \(expected)")
        XCTAssertNotEqual(frame.left & 0xFF, 0, "the low eight bits carry the sum")
    }

    /// The 5.1's file is the one a queued 5.1 job holds.
    func testTheFileHeldForA51JobIsTheOneItsRunReads() async throws {
        let composition = try composition("held 5.1", sound: [1, 2, 3, 4, 5, 6].map { $0 * 0x010203 })
        let url = try await VideoExportModel.ensureSurroundAudio(for: composition, contentKeys: [:])
        XCTAssertEqual(url, VideoExportModel.exportSoundURL(for: composition, sound: .surround51))
        XCTAssertNotEqual(url, VideoExportModel.exportSoundURL(for: composition, sound: .stereoMix))
    }

    // MARK: What the cache's own housekeeping does with these files

    /// The same composition with other sound files: what the reel editor
    /// makes of it when a sound is replaced.
    private func withOtherSound(_ composition: DCPComposition, _ values: [Int]) throws -> DCPComposition {
        var other = composition
        other.reels[0].sound?.filePath = try soundFile(values).path
        return other
    }

    private func age(_ url: URL, days: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86_400)],
                                              ofItemAtPath: url.path)
    }

    /// A job holds the composition as it was queued. Its extraction used to
    /// prune every sound file that was not of those assets — the player's
    /// file for the composition as it is now among them.
    func testAnExportsExtractionLeavesThePlayersFilesAlone() async throws {
        let queued = try composition("queued, then edited", sound: [1, 2, 3, 4, 5, 6].map { $0 * 0x010203 })
        let edited = try withOtherSound(queued, [6, 5, 4, 3, 2, 1].map { $0 * 0x010203 })
        let players = try DCPMediaExtractor().extractAudio(composition: edited)
        let playersChannels = try DCPMediaExtractor().extractDiscreteAudio(composition: edited, channelLimit: 6)

        _ = try await VideoExportModel.ensureStereoMixAudio(for: queued, contentKeys: [:])
        _ = try await VideoExportModel.ensureSurroundAudio(for: queued, contentKeys: [:])

        XCTAssertTrue(FileManager.default.fileExists(atPath: players.path), "the player's mix")
        XCTAssertTrue(FileManager.default.fileExists(atPath: playersChannels.path), "the player's channels")
    }

    /// And the other way round: the player extracting the composition as it
    /// is now leaves a running export its sound — until the file is a day
    /// old, when no job can still be waiting to read it.
    func testThePlayersExtractionLeavesARunningExportsSoundForADay() async throws {
        let queued = try composition("queued, then played", sound: [1, 2, 3, 4, 5, 6].map { $0 * 0x010203 })
        let edited = try withOtherSound(queued, [6, 5, 4, 3, 2, 1].map { $0 * 0x010203 })
        let exports = try await VideoExportModel.ensureSurroundAudio(for: queued, contentKeys: [:])
        let stale = try DCPMediaExtractor().extractAudio(composition: queued)

        _ = try DCPMediaExtractor().extractAudio(composition: edited)
        XCTAssertTrue(FileManager.default.fileExists(atPath: exports.path), "a job may be about to read it")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path), "the player's old mix goes as before")

        try age(exports, days: 2)
        DCPMediaExtractor.pruneStaleAudioCaches(for: edited)
        XCTAssertFalse(FileManager.default.fileExists(atPath: exports.path), "its job is long gone")
    }

    /// The app was quit under a render: nothing gave the sound back. The
    /// cache's sweep takes it after a day, and only it.
    func testTheSweepTakesAnExportsSoundLeftByAQuit() async throws {
        let left = try composition("quit under a render", sound: [1, 2, 3, 4, 5, 6].map { $0 * 0x010203 })
        let exports = try await VideoExportModel.ensureSurroundAudio(for: left, contentKeys: [:])
        let made = try await VideoExportModel.ensureStereoMixAudio(for: left, contentKeys: [:])
        let mix = try XCTUnwrap(made)
        let players = try DCPMediaExtractor().extractAudio(composition: left)

        DCPMediaExtractor.sweepCache()
        XCTAssertTrue(FileManager.default.fileExists(atPath: exports.path), "made today: an export may be running")

        try age(exports, days: 2)
        try age(mix, days: 2)
        try age(players, days: 2)
        DCPMediaExtractor.sweepCache()
        XCTAssertFalse(FileManager.default.fileExists(atPath: exports.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mix.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: players.path), "the player's file is kept as before")
    }

    // MARK: Who holds the file

    /// What one queue holds is given back when the queue lets go of it.
    func testWhatAQueueHeldIsGivenBackWhenItGoes() throws {
        let file = scratch.appendingPathComponent("queue.wav")
        try Data("sound".utf8).write(to: file)
        var holds: ExportSoundHolds? = ExportSoundHolds()
        let done = UUID(), waiting = UUID()
        holds?.take(file, for: done)
        holds?.take(file, for: waiting)
        holds?.giveBack(done)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "a job still waits for it")

        holds = nil

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(ExportSoundLease.holderCount(of: file), 0)
    }

    func testTheFileGoesWithTheLastJobThatHoldsIt() throws {
        let file = scratch.appendingPathComponent("held.wav")
        try Data("sound".utf8).write(to: file)
        let first = UUID(), second = UUID()
        ExportSoundLease.take(file, for: first)
        ExportSoundLease.take(file, for: second)
        XCTAssertEqual(ExportSoundLease.holderCount(of: file), 2)

        XCTAssertFalse(ExportSoundLease.giveBack(file, for: first), "another job still needs it")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        XCTAssertTrue(ExportSoundLease.giveBack(file, for: second))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(ExportSoundLease.holderCount(of: file), 0)
    }

    func testAJobThatNeverTookAFileRemovesNothing() throws {
        let file = scratch.appendingPathComponent("not-held.wav")
        try Data("sound".utf8).write(to: file)

        XCTAssertFalse(ExportSoundLease.giveBack(file, for: UUID()))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "nobody took it: not this one's to remove")

        // Nor does giving back twice remove what a later job extracted.
        let job = UUID()
        ExportSoundLease.take(file, for: job)
        XCTAssertTrue(ExportSoundLease.giveBack(file, for: job))
        try Data("extracted again".utf8).write(to: file)
        XCTAssertFalse(ExportSoundLease.giveBack(file, for: job))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testTheSameFileUnderTwoSpellingsOfItsPathIsOneFile() throws {
        let file = scratch.appendingPathComponent("spelled.wav")
        try Data("sound".utf8).write(to: file)
        let other = scratch.appendingPathComponent("sub/../spelled.wav")
        let job = UUID()
        ExportSoundLease.take(file, for: job)
        XCTAssertEqual(ExportSoundLease.holderCount(of: other), 1)
        XCTAssertTrue(ExportSoundLease.giveBack(other, for: job))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: The queue holds and gives back

    /// A model with a master preset chosen and its queue paused, and what it
    /// would export of `composition`. Skips where there is no direct decode:
    /// only a direct decode extracts a sound of the export's own.
    private func pausedModel(for composition: DCPComposition,
                             sound: DCPExportSound) async throws -> (VideoExportModel, VideoExportInput) {
        #if !arch(arm64)
        throw XCTSkip("no direct decode on this Mac")
        #else
        try XCTSkipIf(!GrokDecoder().isAvailable, "no Grok decoder: no direct decode")
        let model = VideoExportModel()
        let master = try preset("prores-422hq")
        model.selectPreset(master)
        model.pauseQueue()
        let input = VideoExportInput(dcpComposition: composition)
        // How wide the sound is, read as the window reads it.
        await model.refreshSound(for: composition)
        model.dcpSound = sound
        XCTAssertTrue(model.offersSurround(for: input, preset: master), "a 5.1 decoded directly, for a master")
        return (model, input)
        #endif
    }

    private func output() -> URL {
        scratch.appendingPathComponent("never-written-\(UUID().uuidString).mov")
    }

    /// Two jobs of the same composition wait in the queue: the sound made
    /// for the first is still there for the second, and goes when the last
    /// of them is removed. The player's files are not the export's to remove.
    func testWaitingJobsKeepTheSoundAndTheLastOneRemovedTakesIt() async throws {
        let composition = try composition("two jobs", sound: [1, 2, 3, 4, 5, 6].map { $0 * 0x010203 })
        let (model, input) = try await pausedModel(for: composition, sound: .surround51)
        let players = try DCPMediaExtractor().extractDiscreteAudio(composition: composition, channelLimit: 6)
        let monitoring = try DCPMediaExtractor().extractAudio(composition: composition)

        model.addJob(input: input, outputURL: output())
        model.addJob(input: input, outputURL: output())
        XCTAssertEqual(model.jobs.count, 2)
        let held = try XCTUnwrap(model.exportSounds.sound(of: model.jobs[0].id))
        XCTAssertEqual(held, VideoExportModel.exportSoundURL(for: composition, sound: .surround51))
        XCTAssertEqual(model.exportSounds.sound(of: model.jobs[1].id), held)
        XCTAssertEqual(ExportSoundLease.holderCount(of: held), 2)

        // What a first job's run would have extracted.
        let extracted = try await VideoExportModel.ensureSurroundAudio(for: composition, contentKeys: [:])
        XCTAssertEqual(extracted, held)

        model.removeJob(model.jobs[0].id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: held.path), "the other job still waits for it")

        model.cancel(model.jobs[0].id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: held.path), "no job needs it any more")
        XCTAssertEqual(ExportSoundLease.holderCount(of: held), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: players.path), "the player's six channels stay")
        XCTAssertTrue(FileManager.default.fileExists(atPath: monitoring.path), "the player's mix stays")
    }

    /// A 5.1 job and a stereo job of the same composition read two files:
    /// one ending does not take the other's.
    func testA51JobAndAStereoJobHoldTwoFiles() async throws {
        let composition = try composition("two mixes", sound: [1, 2, 3, 4, 5, 6].map { $0 * 0x010203 })
        let (model, input) = try await pausedModel(for: composition, sound: .surround51)
        model.addJob(input: input, outputURL: output())
        model.dcpSound = .stereoMix
        model.addJob(input: input, outputURL: output())

        let surround = try XCTUnwrap(model.exportSounds.sound(of: model.jobs[0].id))
        let stereo = try XCTUnwrap(model.exportSounds.sound(of: model.jobs[1].id))
        XCTAssertEqual(surround, VideoExportModel.exportSoundURL(for: composition, sound: .surround51))
        XCTAssertEqual(stereo, VideoExportModel.exportSoundURL(for: composition, sound: .stereoMix))
        XCTAssertNotEqual(surround, stereo)
        _ = try await VideoExportModel.ensureSurroundAudio(for: composition, contentKeys: [:])
        _ = try await VideoExportModel.ensureStereoMixAudio(for: composition, contentKeys: [:])

        model.removeJob(model.jobs[0].id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: surround.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stereo.path))
        model.removeJob(model.jobs[0].id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stereo.path))
    }

    /// A video file, or a DCP exported from the viewing proxy, has no sound
    /// file of the export's own: nothing is held, nothing will be removed.
    func testAJobThatExtractsNoSoundOfItsOwnHoldsNothing() throws {
        // A composition none of whose pictures is on disk: no direct decode.
        var comp = DCPComposition(standard: .smpte, title: "from the proxy", editRateNum: 24, editRateDen: 1)
        comp.reels = [DCPReel(picture: DCPAssetRef(kind: .picture, editRateNum: 24,
                                                   intrinsicDuration: 240, duration: 240))]
        compositions.append(comp)
        let model = VideoExportModel()
        model.selectPreset(try preset("reference-prores-proxy"))
        model.pauseQueue()

        model.addJob(input: VideoExportInput(dcpComposition: comp), outputURL: output())

        XCTAssertEqual(model.jobs.count, 1)
        XCTAssertNil(model.exportSounds.sound(of: model.jobs[0].id))
    }

    /// The export window is closed over a queue that never ran: its jobs
    /// will not, and the sound kept for them goes with the queue.
    func testAQueueThatGoesAwayGivesBackWhatItsWaitingJobsHeld() async throws {
        let composition = try composition("a window closed", sound: [1, 2, 3, 4, 5, 6].map { $0 * 0x010203 })
        var queue: VideoExportModel?
        let input: VideoExportInput
        (queue, input) = try await pausedModel(for: composition, sound: .surround51)
        queue?.addJob(input: input, outputURL: output())
        queue?.addJob(input: input, outputURL: output())
        let held = try await VideoExportModel.ensureSurroundAudio(for: composition, contentKeys: [:])
        XCTAssertEqual(ExportSoundLease.holderCount(of: held), 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: held.path))

        queue = nil

        // Nobody else gives these two back: at zero, the queue is gone.
        XCTAssertEqual(ExportSoundLease.holderCount(of: held), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: held.path))
    }

    // MARK: The end of a run

    /// The run of a master whose picture cannot be decoded: the sound is
    /// extracted, the picture is refused, the job fails — and the sound made
    /// for it is gone when it has, with nothing else waiting for it.
    func testAJobThatEndsGivesItsSoundBack() async throws {
        let composition = try composition("a run that ends", sound: [1, 2, 3, 4, 5, 6].map { $0 * 0x010203 })
        let (model, input) = try await pausedModel(for: composition, sound: .surround51)
        let players = try DCPMediaExtractor().extractDiscreteAudio(composition: composition, channelLimit: 6)

        model.addJob(input: input, outputURL: output())
        let held = try XCTUnwrap(model.exportSounds.sound(of: model.jobs[0].id))
        // Already there, as after another job of the same composition: what
        // is gone at the end was removed, not simply never made.
        let extracted = try await VideoExportModel.ensureSurroundAudio(for: composition, contentKeys: [:])
        XCTAssertEqual(extracted, held)
        XCTAssertTrue(FileManager.default.fileExists(atPath: held.path))
        model.startQueue()

        let deadline = Date().addingTimeInterval(60)
        while model.isRunning || model.jobs[0].state.isWaiting {
            XCTAssertLessThan(Date(), deadline, "the job never ended")
            if Date() >= deadline { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard case .failed(let reason) = model.jobs[0].state else {
            return XCTFail("a picture that is not there cannot be exported: \(model.jobs[0].state)")
        }
        XCTAssertTrue(reason.contains("720p viewing proxy"), reason)
        // The run gives the sound back after it has said how it ended.
        while ExportSoundLease.holderCount(of: held) > 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: held.path), "the export's sound outlived the export")
        XCTAssertEqual(ExportSoundLease.holderCount(of: held), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: players.path), "the player's file is not the export's")
    }
}
