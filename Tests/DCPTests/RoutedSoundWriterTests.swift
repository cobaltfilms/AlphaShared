import XCTest
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

// MARK: - Routed WAV → PCM sound MXF
//
// The essence path the audio routing has always described and nothing could
// produce. A project naming real WAV sources exported SILENCE — under a CPL
// whose MainSoundConfiguration described the routing, which is the same
// CPL-disagrees-with-its-essence defect this app rejects in other vendors'
// packages.
//
// Channel ORDER is the whole point of a routing, and no descriptor states it:
// a 6-channel file with L and C swapped is indistinguishable from a correct
// one until someone plays it in a room. So these tests encode each source's
// identity in its samples and read the essence back to check where it landed.

final class RoutedSoundWriterTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("routed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    // MARK: Fixtures

    /// A WAV whose every sample of channel *c* is `level(c)` — so reading one
    /// sample out of the MXF says which source channel reached which slot.
    @discardableResult
    private func makeWAV(_ name: String, channels: Int = 1, bits: Int = 24,
                         sampleRate: Int = 48000, frames: Int = 48000,
                         formatTag: Int = 1,
                         level: (Int) -> Int32 = { Int32(($0 + 1) * 0x1000) }) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let bytesPerSample = bits / 8
        let blockAlign = channels * bytesPerSample
        let dataSize = frames * blockAlign
        var bytes = [UInt8]()

        func append(_ s: String) { bytes.append(contentsOf: Array(s.utf8)) }
        func u32(_ v: Int) { for i in 0..<4 { bytes.append(UInt8((v >> (8 * i)) & 0xFF)) } }
        func u16(_ v: Int) { for i in 0..<2 { bytes.append(UInt8((v >> (8 * i)) & 0xFF)) } }

        append("RIFF"); u32(36 + dataSize); append("WAVE")
        append("fmt "); u32(16)
        u16(formatTag); u16(channels); u32(sampleRate)
        u32(sampleRate * blockAlign); u16(blockAlign); u16(bits)
        append("data"); u32(dataSize)

        for _ in 0..<frames {
            for channel in 0..<channels {
                let value = level(channel)
                for i in 0..<bytesPerSample {
                    bytes.append(UInt8((Int(value) >> (8 * i)) & 0xFF))
                }
            }
        }
        try Data(bytes).write(to: url)
        return url
    }

    private func mono(_ name: String, level: Int32, frames: Int = 48000,
                      bits: Int = 24) throws -> URL {
        try makeWAV(name, channels: 1, bits: bits, frames: frames, level: { _ in level })
    }

    private func out(_ name: String) -> URL { dir.appendingPathComponent(name) }

    // MARK: Six mono stems in, 5.1 out

    /// The plain case: six mono WAVs, each carrying a distinct level, routed
    /// to the six channels of a 5.1 container. Every level must come back out
    /// of the slot it was routed to.
    func testSixMonoStemsLandInTheirOwnChannels() throws {
        let levels: [Int32] = [0x111100, 0x222200, 0x333300, 0x444400, 0x555500, 0x666600]
        let labels = ["L", "R", "C", "LFE", "Ls", "Rs"]
        let channels = try zip(labels, levels).map { label, level in
            SMPTEMXFWriter.RoutedChannel(
                sourcePath: try mono("mix_\(label).wav", level: level).path)
        }

        let mxf = out("routed51.mxf")
        let mca = try SMPTEMXFWriter.writeRoutedSound(
            channels: channels, editRateNum: 24, durationFrames: 24,
            interOpLabels: false, assetUUID: UUID(),
            mcaConfig: "51(L,R,C,LFE,Ls,Rs)", channelConfig: .wildTrack, to: mxf)

        let layout = try XCTUnwrap(SMPTEMXFWriter.probePCM(mxf))
        XCTAssertEqual(layout.channelCount, 6)
        XCTAssertEqual(layout.bitsPerSample, 24)
        XCTAssertEqual(layout.sampleRateHz, 48000)

        let frame = try SMPTEMXFWriter.readPCMFrame(mxf)
        XCTAssertEqual(frame.count, 6)
        XCTAssertEqual(frame[0].count, 2000, "24 fps at 48 kHz is 2000 samples per edit unit")
        for (index, level) in levels.enumerated() {
            XCTAssertEqual(frame[index][0], level, "channel \(index + 1) (\(labels[index]))")
            XCTAssertEqual(frame[index][1999], level, "channel \(index + 1) at the frame's end")
        }

        XCTAssertTrue(mca?.contains("SoundfieldGroupLabelSubDescriptor") == true,
                      "Configuration 4 without labels is what easyDCP rejects")
    }

    /// One interleaved 5.1 WAV feeding all six slots — the file is read once
    /// and its channels scattered, and the mapping must not shift.
    func testAnInterleavedSourceKeepsItsChannelOrder() throws {
        let source = try makeWAV("printmaster.wav", channels: 6,
                                 level: { Int32(($0 + 1) * 0x010000) })
        let channels = (1...6).map {
            SMPTEMXFWriter.RoutedChannel(sourcePath: source.path, channelInFile: $0)
        }
        let mxf = out("interleaved.mxf")
        try SMPTEMXFWriter.writeRoutedSound(channels: channels, editRateNum: 24,
                                            durationFrames: 2, interOpLabels: false,
                                            assetUUID: UUID(), to: mxf)

        let frame = try SMPTEMXFWriter.readPCMFrame(mxf)
        for channel in 0..<6 {
            XCTAssertEqual(frame[channel][0], Int32((channel + 1) * 0x010000),
                           "container channel \(channel + 1)")
        }
    }

    /// Channels may be taken out of order — routing L and R from a stereo
    /// file's 2 and 1 is a legitimate (if unusual) fix for a swapped stem.
    func testChannelsCanBeTakenOutOfOrder() throws {
        let stereo = try makeWAV("swapped.wav", channels: 2,
                                 level: { $0 == 0 ? 0x0A0000 : 0x0B0000 })
        let mxf = out("swap.mxf")
        try SMPTEMXFWriter.writeRoutedSound(
            channels: [SMPTEMXFWriter.RoutedChannel(sourcePath: stereo.path, channelInFile: 2),
                       SMPTEMXFWriter.RoutedChannel(sourcePath: stereo.path, channelInFile: 1)],
            editRateNum: 24, durationFrames: 1, interOpLabels: false,
            assetUUID: UUID(), to: mxf)

        let frame = try SMPTEMXFWriter.readPCMFrame(mxf)
        XCTAssertEqual(frame[0][0], 0x0B0000)
        XCTAssertEqual(frame[1][0], 0x0A0000)
    }

    // MARK: The 16-slot Bv2.1 container

    /// RDD 52 §10.3.1 Table 3: a Bv2.1 sound track file is sixteen channels
    /// whatever the mix uses, and every slot the mix does not use is recorded
    /// with silence — not left out, not left uninitialised.
    func testTheUnusedSlotsOfATableThreeContainerAreSilent() throws {
        let bed = try makeWAV("bed71.wav", channels: 8, level: { Int32(($0 + 1) * 0x000100) })
        // 7.1 DS in Table 3 order: 1-6 then the rear surrounds on 11 and 12.
        var channels = [SMPTEMXFWriter.RoutedChannel](repeating: .silence, count: 16)
        for slot in 0..<6 {
            channels[slot] = SMPTEMXFWriter.RoutedChannel(sourcePath: bed.path,
                                                          channelInFile: slot + 1)
        }
        channels[10] = SMPTEMXFWriter.RoutedChannel(sourcePath: bed.path, channelInFile: 7)
        channels[11] = SMPTEMXFWriter.RoutedChannel(sourcePath: bed.path, channelInFile: 8)

        let mxf = out("bv21.mxf")
        try SMPTEMXFWriter.writeRoutedSound(
            channels: channels, editRateNum: 24, durationFrames: 2,
            interOpLabels: false, assetUUID: UUID(),
            mcaConfig: "71(L,R,C,LFE,Lss,Rss,Lrs,Rrs)", channelConfig: .wildTrack, to: mxf)

        XCTAssertEqual(SMPTEMXFWriter.probePCM(mxf)?.channelCount, 16)
        let frame = try SMPTEMXFWriter.readPCMFrame(mxf)
        for slot in 0..<6 {
            XCTAssertEqual(frame[slot][0], Int32((slot + 1) * 0x000100), "slot \(slot + 1)")
        }
        XCTAssertEqual(frame[10][0], Int32(7 * 0x000100), "Lrs on slot 11")
        XCTAssertEqual(frame[11][0], Int32(8 * 0x000100), "Rrs on slot 12")
        for slot in [6, 7, 8, 9, 12, 13, 14, 15] {
            XCTAssertEqual(frame[slot][0], 0, "slot \(slot + 1) shall be silent")
            XCTAssertEqual(frame[slot][1999], 0, "slot \(slot + 1) shall be silent throughout")
        }
    }

    // MARK: Reels

    /// A composition's reels are consecutive spans of one continuous mix, so
    /// reel 2 starts where reel 1 ended. An off-by-one here is a click at
    /// every reel boundary in the cinema — and nothing else would catch it.
    func testTheSecondReelStartsWhereTheFirstEnded() throws {
        // A ramp: sample n carries n, so the first sample of any reel says
        // exactly where the read began.
        let url = dir.appendingPathComponent("ramp.wav")
        var bytes = [UInt8]()
        func append(_ s: String) { bytes.append(contentsOf: Array(s.utf8)) }
        func u32(_ v: Int) { for i in 0..<4 { bytes.append(UInt8((v >> (8 * i)) & 0xFF)) } }
        func u16(_ v: Int) { for i in 0..<2 { bytes.append(UInt8((v >> (8 * i)) & 0xFF)) } }
        let frames = 10_000
        append("RIFF"); u32(36 + frames * 3); append("WAVE")
        append("fmt "); u32(16); u16(1); u16(1); u32(48000); u32(48000 * 3); u16(3); u16(24)
        append("data"); u32(frames * 3)
        for n in 0..<frames { for i in 0..<3 { bytes.append(UInt8((n >> (8 * i)) & 0xFF)) } }
        try Data(bytes).write(to: url)

        let channel = [SMPTEMXFWriter.RoutedChannel(sourcePath: url.path)]
        let reel1 = out("reel1.mxf"), reel2 = out("reel2.mxf")
        try SMPTEMXFWriter.writeRoutedSound(channels: channel, editRateNum: 24,
                                            durationFrames: 2, sourceOffsetFrames: 0,
                                            interOpLabels: false, assetUUID: UUID(), to: reel1)
        try SMPTEMXFWriter.writeRoutedSound(channels: channel, editRateNum: 24,
                                            durationFrames: 2, sourceOffsetFrames: 2,
                                            interOpLabels: false, assetUUID: UUID(), to: reel2)

        let first = try SMPTEMXFWriter.readPCMFrame(reel1)
        let second = try SMPTEMXFWriter.readPCMFrame(reel2)
        XCTAssertEqual(first[0][0], 0, "reel 1 starts at sample 0")
        XCTAssertEqual(second[0][0], 4000,
                       "reel 2 starts at 2 edit units × 2000 samples — no gap, no overlap")
    }

    // MARK: Bit depth

    /// 16-bit is widened by a shift, which is bit-exact: the sample keeps its
    /// value in the wider container rather than being re-quantised.
    func testSixteenBitSourcesAreShiftedNotConverted() throws {
        let url = try mono("quiet.wav", level: 0x1234, bits: 16)
        let mxf = out("sixteen.mxf")
        try SMPTEMXFWriter.writeRoutedSound(
            channels: [SMPTEMXFWriter.RoutedChannel(sourcePath: url.path)],
            editRateNum: 24, durationFrames: 1, interOpLabels: false,
            assetUUID: UUID(), to: mxf)

        let frame = try SMPTEMXFWriter.readPCMFrame(mxf)
        XCTAssertEqual(frame[0][0], 0x123400, "16-bit 0x1234 is 24-bit 0x123400")
        XCTAssertEqual(SMPTEMXFWriter.probePCM(mxf)?.bitsPerSample, 24)
    }

    /// Negative samples survive the widening — a sign-extension slip here
    /// would turn quiet passages into full-scale noise.
    func testNegativeSamplesSurviveTheWidening() throws {
        let url = try mono("negative.wav", level: Int32(bitPattern: 0xFFFF8000), bits: 16)
        let mxf = out("negative.mxf")
        try SMPTEMXFWriter.writeRoutedSound(
            channels: [SMPTEMXFWriter.RoutedChannel(sourcePath: url.path)],
            editRateNum: 24, durationFrames: 1, interOpLabels: false,
            assetUUID: UUID(), to: mxf)

        let frame = try SMPTEMXFWriter.readPCMFrame(mxf)
        XCTAssertEqual(frame[0][0], -8_388_608, "16-bit -32768 is 24-bit -8388608")
    }

    // MARK: Refusals
    //
    // Every one of these is a file that would otherwise reach a cinema as
    // noise or as a track that stops early, so each fails by name.

    private func expectFailure(_ channels: [SMPTEMXFWriter.RoutedChannel],
                               durationFrames: Int = 1,
                               sourceOffsetFrames: Int = 0,
                               contains needle: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        do {
            try SMPTEMXFWriter.writeRoutedSound(
                channels: channels, editRateNum: 24, durationFrames: durationFrames,
                sourceOffsetFrames: sourceOffsetFrames, interOpLabels: false,
                assetUUID: UUID(), to: out("rejected-\(UUID().uuidString).mxf"))
            XCTFail("expected a failure mentioning “\(needle)”", file: file, line: line)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            XCTAssertTrue(message.contains(needle),
                          "expected “\(needle)” in: \(message)", file: file, line: line)
        }
    }

    func testAWrongSampleRateIsRefused() throws {
        let url = try makeWAV("44k.wav", sampleRate: 44100)
        expectFailure([SMPTEMXFWriter.RoutedChannel(sourcePath: url.path)],
                      contains: "48 kHz")
    }

    func testFloatIsRefused() throws {
        let url = try makeWAV("float.wav", bits: 32, formatTag: 3)
        expectFailure([SMPTEMXFWriter.RoutedChannel(sourcePath: url.path)],
                      contains: "integer PCM")
    }

    func testATooShortSourceIsRefusedRatherThanPadded() throws {
        // One second of audio, asked for two.
        let url = try mono("short.wav", level: 1, frames: 48_000)
        expectFailure([SMPTEMXFWriter.RoutedChannel(sourcePath: url.path)],
                      durationFrames: 48, sourceOffsetFrames: 24,
                      contains: "needs")
    }

    func testAMissingFileIsRefused() {
        expectFailure([SMPTEMXFWriter.RoutedChannel(sourcePath: dir.appendingPathComponent("nope.wav").path)],
                      contains: "cannot be opened")
    }

    func testAChannelOutsideTheSourceIsRefused() throws {
        let url = try mono("mono.wav", level: 1)
        expectFailure([SMPTEMXFWriter.RoutedChannel(sourcePath: url.path, channelInFile: 3)],
                      contains: "channel 3")
    }

    /// An all-silent routing is legal — it is what "add a silent audio track"
    /// produces — and must not be mistaken for an empty one.
    func testAnAllSilentRoutingWrites() throws {
        let mxf = out("allsilent.mxf")
        try SMPTEMXFWriter.writeRoutedSound(
            channels: [SMPTEMXFWriter.RoutedChannel](repeating: .silence, count: 6),
            editRateNum: 24, durationFrames: 2, interOpLabels: false,
            assetUUID: UUID(), to: mxf)
        let frame = try SMPTEMXFWriter.readPCMFrame(mxf)
        XCTAssertEqual(frame.count, 6)
        XCTAssertTrue(frame.allSatisfy { $0.allSatisfy { $0 == 0 } })
    }

    // MARK: A sound MXF as a routing source

    /// A DCP's sound track file is offered as a routing source, and the export
    /// read it as a WAV and stopped ("not a readable RIFF/WAVE file"). Unwrapped
    /// to mono WAVs it comes back sample for sample, in channel order, as files
    /// the writer itself accepts — and routes through it again unchanged.
    func testASoundMXFUnwrapsToMonoWAVsTheWriterAccepts() throws {
        let levels: [Int32] = [0x111100, -0x222200, 0x333300, 0x444400, -0x555500, 0x666600]
        let channels = try levels.enumerated().map { index, level in
            SMPTEMXFWriter.RoutedChannel(sourcePath: try mono("stem\(index).wav", level: level).path)
        }
        let mxf = out("dcp_audio.mxf")
        try SMPTEMXFWriter.writeRoutedSound(channels: channels, editRateNum: 24,
                                            durationFrames: 3, interOpLabels: false,
                                            assetUUID: UUID(), to: mxf)

        var calls = 0
        let wavs = try SMPTEMXFWriter.unwrapPCMChannels(mxf, into: dir, prefix: "unwrapped") { _, _ in
            calls += 1; return true
        }
        XCTAssertEqual(calls, 3, "one progress call per edit unit")
        XCTAssertEqual(wavs.map(\.lastPathComponent), (1...6).map { "unwrapped-ch\($0).wav" })
        for wav in wavs {
            let format = try XCTUnwrap(RoutedSourcePrep.probe(wav), wav.lastPathComponent)
            XCTAssertEqual(format.channelCount, 1)
            XCTAssertTrue(format.isWritableAsIs)
            XCTAssertEqual(format.frameCount, 3 * 2000)
        }

        // Back through the writer: every level in its own slot again.
        let again = out("rewritten.mxf")
        try SMPTEMXFWriter.writeRoutedSound(
            channels: wavs.map { SMPTEMXFWriter.RoutedChannel(sourcePath: $0.path) },
            editRateNum: 24, durationFrames: 3, interOpLabels: false,
            assetUUID: UUID(), to: again)
        for frameIndex in 0..<3 {
            let frame = try SMPTEMXFWriter.readPCMFrame(again, frameIndex: frameIndex)
            for (index, level) in levels.enumerated() {
                XCTAssertEqual(frame[index][0], level, "channel \(index + 1), edit unit \(frameIndex)")
                XCTAssertEqual(frame[index][1999], level, "channel \(index + 1), edit unit \(frameIndex) end")
            }
        }
    }

    /// A cancelled unwrap leaves no half-written WAV behind.
    func testACancelledUnwrapLeavesNothing() throws {
        let mxf = out("cancel.mxf")
        try SMPTEMXFWriter.writeRoutedSound(
            channels: [SMPTEMXFWriter.RoutedChannel(sourcePath: try mono("one.wav", level: 1).path)],
            editRateNum: 24, durationFrames: 2, interOpLabels: false, assetUUID: UUID(), to: mxf)
        XCTAssertThrowsError(try SMPTEMXFWriter.unwrapPCMChannels(mxf, into: dir, prefix: "gone") { _, _ in false })
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("gone-ch1.wav").path))
    }

    /// A WAV is not a sound MXF, and says so.
    func testUnwrappingAWAVIsRefused() throws {
        let wav = try mono("plain.wav", level: 1)
        XCTAssertThrowsError(try SMPTEMXFWriter.unwrapPCMChannels(wav, into: dir, prefix: "x"))
    }
}
