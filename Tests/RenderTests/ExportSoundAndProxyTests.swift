import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead
import AlphaSubRender
@testable import AlphaSubVideoExport

/// Two things a file exported from a DCP did without saying so (both seen
/// 2026-12-31): it carried the two-channel fold-down of a 5.1, a master
/// included; and when the DCP's own frames could not be had it was made from
/// the 720p viewing proxy, a master included.
///
/// The sound is now a choice where the 5.1 can be had, and the queue row
/// says "5.1". A master is refused instead of being made from the proxy;
/// anything else still is, and its row says so.
@MainActor
final class ExportSoundAndProxyTests: XCTestCase {

    private func preset(_ id: String) throws -> ExportPreset {
        try XCTUnwrap(PresetCatalog.builtIn.first { $0.id == id }, id)
    }

    // MARK: Which compositions are offered their 5.1

    func testACompositionThatStatesA51IsOfferedItsSixChannels() {
        let six = "51/L,R,C,LFE,Ls,Rs"
        let sixteen = "51/L,R,C,LFE,Ls,Rs,-,-,-,-,-,-,-,-,-,-"
        XCTAssertEqual(VideoExportModel.surroundChannels(configuration: six, sourceChannels: 6), 6)
        XCTAssertEqual(VideoExportModel.surroundChannels(configuration: sixteen, sourceChannels: 16), 6,
                       "a 5.1 in the sixteen slots of RDD 52 is still a 5.1")
        XCTAssertEqual(VideoExportModel.surroundChannels(configuration: " 51 /L,R,C,LFE,Ls,Rs", sourceChannels: 8), 6)
    }

    /// A 7.1 keeps its rear surrounds in channels 11 and 12: its first six
    /// are not a 5.1, and handing them over as one would drop two channels
    /// of the mix without a word.
    func testAnythingThatStatesAnotherMixIsNotOfferedSixChannels() {
        for configuration in ["71/L,R,C,LFE,Lss,Rss,-,-,-,-,Lrs,Rrs,-,-,-,-",
                              "71/L,R,C,LFE,Lss,Rss,Lrs,Rrs",
                              "61/L,R,C,LFE,Ls,Rs,Cs", "SDS/L,R,C,LFE,Ls,Rs,Lc,Rc", "20/L,R"] {
            XCTAssertNil(VideoExportModel.surroundChannels(configuration: configuration, sourceChannels: 16),
                         configuration)
        }
    }

    func testWithNoStatementOnlyAFileOfExactlySixChannelsIsA51() {
        XCTAssertEqual(VideoExportModel.surroundChannels(configuration: nil, sourceChannels: 6), 6)
        XCTAssertNil(VideoExportModel.surroundChannels(configuration: nil, sourceChannels: 8),
                     "eight channels are a 7.1 or a 5.1 with HI and VI-N: not guessed at")
        XCTAssertNil(VideoExportModel.surroundChannels(configuration: nil, sourceChannels: 16))
        XCTAssertNil(VideoExportModel.surroundChannels(configuration: "", sourceChannels: 16))
    }

    func testFewerThanSixChannelsOrAnUnreadFileIsNeverOffered() {
        XCTAssertNil(VideoExportModel.surroundChannels(configuration: "51/L,R,C,LFE,Ls,Rs", sourceChannels: 2))
        XCTAssertNil(VideoExportModel.surroundChannels(configuration: "51/L,R,C,LFE,Ls,Rs", sourceChannels: nil))
        XCTAssertNil(VideoExportModel.surroundChannels(configuration: "51/L,R,C,LFE,Ls,Rs", sourceChannels: 0))
    }

    // MARK: Where the choice starts

    func testAMasterStartsOnThe51AndEveryOtherPresetOnTheFoldDown() throws {
        for preset in PresetCatalog.builtIn {
            XCTAssertEqual(VideoExportModel.defaultSound(for: preset),
                           preset.platform == .professional ? .surround51 : .stereoMix, preset.id)
        }
        // The window opens on a master that was never "selected": the
        // model's own first choice has to be the master's.
        let model = VideoExportModel()
        XCTAssertEqual(model.selectedPreset?.platform, .professional)
        XCTAssertEqual(model.dcpSound, .surround51)
        model.selectPreset(try preset("reference-h264"))
        XCTAssertEqual(model.dcpSound, .stereoMix)
        model.selectPreset(try preset("prores-422lt"))
        XCTAssertEqual(model.dcpSound, .surround51)
    }

    /// "Duplicate as My Preset" selects the copy: the copy of a master is a
    /// master, and the choice must not flip to the fold-down under it.
    func testACopyOfAMasterStartsOnThe51Too() throws {
        var copy = try preset("prores-422hq")
        copy.platform = .custom
        copy.isBuiltIn = false
        XCTAssertEqual(VideoExportModel.defaultSound(for: copy), .surround51)
        var reference = try preset("reference-h264")
        reference.platform = .custom
        reference.isBuiltIn = false
        XCTAssertEqual(VideoExportModel.defaultSound(for: reference), .stereoMix)
    }

    // MARK: When the 5.1 is on offer

    private func offers(_ presetID: String, directDecode: Bool = true, routed: Bool = false,
                        configuration: String? = "51/L,R,C,LFE,Ls,Rs", channels: Int? = 6) throws -> Bool {
        VideoExportModel.offersSurround(directDecode: directDecode, routed: routed,
                                        preset: try preset(presetID),
                                        configuration: configuration, sourceChannels: channels)
    }

    func testAMasterOfA51DecodedDirectlyIsOfferedIt() throws {
        for id in ["prores-4444xq", "prores-422hq", "prores-422lt", "dnxhr-sq", "qt-qc-c608"] {
            XCTAssertTrue(try offers(id), id)
        }
    }

    /// Each of these alone takes the offer away; everything else is as in
    /// the test above, where it is made.
    func testEachConditionAloneTakesTheOfferAway() throws {
        XCTAssertFalse(try offers("prores-422hq", directDecode: false),
                       "the viewing proxy holds two channels and nothing else")
        XCTAssertFalse(try offers("prores-422hq", routed: true),
                       "sound still to be routed is in its files' order, not the DCP's")
        XCTAssertFalse(try offers("prores-422hq", channels: nil), "the sound's width is not known")
        XCTAssertFalse(try offers("prores-422hq", configuration: "71/L,R,C,LFE,Lss,Rss,Lrs,Rrs", channels: 8))
        for id in ["reference-h264", "youtube-1080p", "mp4-movtext"] {
            XCTAssertFalse(try offers(id), "\(id): AAC stays two channels")
        }
        XCTAssertFalse(try offers("mkv-archival"), "the MKV copies its sound through")
    }

    // MARK: A job never carries a 5.1 that is not on offer

    /// One reel whose picture is not on disk: no direct decode, so nothing
    /// is offered, whatever the choice says — and the job is the fold-down.
    func testWithoutADirectDecodeTheJobIsTheFoldDown() throws {
        var comp = DCPComposition(standard: .smpte, title: "Film", editRateNum: 24, editRateDen: 1)
        comp.reels = [DCPReel(picture: DCPAssetRef(kind: .picture, editRateNum: 24,
                                                   intrinsicDuration: 240, duration: 240))]
        comp.metadata.mainSoundConfiguration = "51/L,R,C,LFE,Ls,Rs"
        let model = VideoExportModel()
        let reference = try preset("reference-prores-proxy")
        model.selectPreset(reference)
        model.dcpSound = .surround51
        let input = VideoExportInput(dcpComposition: comp)
        XCTAssertFalse(model.offersSurround(for: input, preset: reference))

        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("never-written-\(UUID().uuidString).mov")
        let job = try XCTUnwrap(model.prepareJob(input: input, outputURL: output)).job
        XCTAssertEqual(job.dcpSound, .stereoMix)
        XCTAssertTrue(job.rendersFromProxy, "no direct decode: the picture comes from the proxy, and the row says so")
        let row = VideoExportModel.jobDetail(for: job).components(separatedBy: " · ")
        XCTAssertFalse(row.contains("5.1"))
        XCTAssertEqual(row.last, "from the 720p viewing proxy")
    }

    // MARK: The sound a 5.1 export is made from

    /// A DCP's sound is 24-bit. The player listens to a 16-bit file of the
    /// same six channels, and the first 5.1 export was made from that one:
    /// a 24-bit track whose samples had lost their low eight bits. The export
    /// asks for a file of its own, even when the player's is already there.
    func testA51ExportIsMadeFromThe24BitsOfTheDCP() async throws {
        try XCTSkipIf(FFTool.ffmpeg == nil || FFTool.ffprobe == nil, "no ffmpeg to read the sound with")
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("export-sound-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        // One second of six channels, 0x010203 in every sample of the
        // first, twice that in the second, and so on.
        let frames = 48_000, channels = 6
        var pcm = Data(capacity: frames * channels * 3)
        for _ in 0..<frames {
            for channel in 0..<channels {
                let v = UInt32((channel + 1) * 0x010203)
                pcm.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF)])
            }
        }
        let wav = scratch.appendingPathComponent("reel.wav")
        try (DCPMediaExtractor.wavHeader(dataBytes: pcm.count, channels: channels,
                                         sampleRate: 48_000, bitsPerSample: 24) + pcm).write(to: wav)
        var comp = DCPComposition(standard: .smpte, title: "depth of an export", editRateNum: 24, editRateDen: 1)
        comp.reels = [DCPReel(picture: DCPAssetRef(kind: .picture, editRateNum: 24,
                                                   intrinsicDuration: 24, duration: 24),
                              sound: DCPAssetRef(kind: .sound, editRateNum: 24, intrinsicDuration: 24,
                                                 duration: 24, filePath: wav.path))]
        let composition = comp
        defer { try? FileManager.default.removeItem(at: DCPMediaExtractor.cacheDirectory(for: composition)) }

        // What the player has already made.
        let players = try DCPMediaExtractor().extractDiscreteAudio(composition: composition, channelLimit: 6)

        let url = try await VideoExportModel.ensureSurroundAudio(for: composition, contentKeys: [:])
        XCTAssertNotEqual(url, players, "the export was handed the player's 16-bit file")
        let data = try Data(contentsOf: url)
        XCTAssertEqual(Int(data[34]) | Int(data[35]) << 8, 24, "bits per sample")
        XCTAssertEqual(data.count, 44 + frames * channels * 3)
        let middle = 44 + 24_000 * channels * 3
        let found = (0..<channels).map { channel -> Int in
            let offset = middle + channel * 3
            return Int(data[offset]) | Int(data[offset + 1]) << 8 | Int(data[offset + 2]) << 16
        }
        XCTAssertEqual(found, (0..<channels).map { ($0 + 1) * 0x010203 }, "every bit of every channel")

        // A second export of the same composition reads the same file.
        let again = try await VideoExportModel.ensureSurroundAudio(for: composition, contentKeys: [:])
        XCTAssertEqual(again, url)
    }

    func testAVideoFileIsNeverOfferedA51() throws {
        XCTAssertFalse(VideoExportModel().offersSurround(for: VideoExportInput(),
                                                         preset: try preset("prores-422hq")))
    }

    // MARK: The queue row

    func testTheRowSaysFivePointOneAndSaysTheProxy() throws {
        let output = URL(fileURLWithPath: "/tmp/never-written.mov")
        var job = VideoExportJob(sourceURL: output, outputURL: output, preset: try preset("prores-422lt"))
        let plain = VideoExportModel.jobDetail(for: job)
        XCTAssertFalse(plain.contains("5.1"))
        XCTAssertFalse(plain.contains("proxy"))

        job.dcpSound = .surround51
        XCTAssertTrue(VideoExportModel.jobDetail(for: job).components(separatedBy: " · ").contains("5.1"))

        job.dcpSound = .stereoMix
        job.rendersFromProxy = true
        XCTAssertEqual(VideoExportModel.jobDetail(for: job).components(separatedBy: " · ").last,
                       "from the 720p viewing proxy")
    }

    // MARK: A master is not made from the proxy

    func testEveryProfessionalPresetRefusesTheProxyAndNoOtherBuiltInDoes() {
        for preset in PresetCatalog.builtIn {
            XCTAssertEqual(VideoExportModel.refusesProxy(preset), preset.platform == .professional, preset.id)
        }
    }

    /// A preset of the operator's own is a copy, and a copy keeps what its
    /// original was. Duplicating moves it to My Presets, so the group no
    /// longer says: the codec does, and the marks a reference file carries.
    func testACopyOfAPresetRefusesTheProxyWhenItsOriginalDid() throws {
        func copy(_ id: String) throws -> ExportPreset {
            var copy = try preset(id)
            copy.platform = .custom
            copy.isBuiltIn = false
            return copy
        }
        XCTAssertTrue(VideoExportModel.refusesProxy(try copy("prores-422hq")))
        XCTAssertTrue(VideoExportModel.refusesProxy(try copy("prores-proxy")))
        XCTAssertTrue(VideoExportModel.refusesProxy(try copy("dnxhr-sq")))
        XCTAssertFalse(VideoExportModel.refusesProxy(try copy("reference-prores-proxy")),
                       "the reference MOV carries a watermark: a file for watching")
        XCTAssertFalse(VideoExportModel.refusesProxy(try copy("reference-h264")))
        XCTAssertFalse(VideoExportModel.refusesProxy(try copy("youtube-1080p")))
    }

    func testTheRefusalGivesTheReason() {
        let reason = DCPMediaExtractor.ExtractError.soundNotInThisPackage
        let text = VideoExportModel.MasterNeedsFullSize(because: reason).localizedDescription
        XCTAssertTrue(text.hasPrefix("Not exported"), text)
        XCTAssertTrue(text.contains("720p"), text)
        XCTAssertTrue(text.contains(reason.localizedDescription), text)
    }

    /// Known before the job runs — no picture on disk, no decoder, a Mac
    /// without the direct decode — the reason is one a person can act on.
    func testTheObstacleKnownFromTheStartIsNamed() {
        let text = VideoExportModel.directDecodeObstacle().localizedDescription
        XCTAssertFalse(text.isEmpty)
        XCTAssertFalse(text.contains("error 1"), text)
    }

    // MARK: A picture that is not there

    /// The direct decode strings together the pictures it finds: with one
    /// missing it would write a shorter film and call it done.
    func testADirectDecodeNeedsEveryReelsPicture() throws {
        var comp = DCPComposition(standard: .smpte, title: "Film", editRateNum: 24, editRateDen: 1)
        var here = DCPAssetRef(kind: .picture, editRateNum: 24, intrinsicDuration: 240, duration: 240)
        here.filePath = "/tmp/reel-1.mxf"
        let elsewhere = DCPAssetRef(kind: .picture, editRateNum: 24, intrinsicDuration: 240, duration: 240)

        comp.reels = [DCPReel(picture: here), DCPReel(picture: here)]
        XCTAssertNoThrow(try VideoExportModel.requireEveryPicture(of: comp))

        comp.reels = [DCPReel(picture: here), DCPReel(picture: elsewhere)]
        XCTAssertThrowsError(try VideoExportModel.requireEveryPicture(of: comp)) { error in
            guard case DCPMediaExtractor.ExtractError.noAsset = error else { return XCTFail("\(error)") }
        }
    }
}
