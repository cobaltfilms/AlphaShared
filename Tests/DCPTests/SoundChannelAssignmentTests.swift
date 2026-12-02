import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

// MARK: - Channel assignment and MainSoundConfiguration
//
// Two defects shipped together in one package and produced one easyDCP
// failure and one silent lie:
//
//   1. The rewrap blanked the sound file's ChannelAssignment whenever it was
//      not writing MCA labels. A Resolve source declaring Configuration 4 came
//      out declaring nothing, and easyDCP failed every composition with "Audio
//      Channel Format (Not Labeled) not supported by specification".
//   2. The CPL's MainSoundConfiguration was derived from a hardcoded SIX
//      channels whenever a reel had sound, so an 8-channel 7.1 mix shipped a
//      CPL saying 51/L,R,C,LFE,Ls,Rs — in a package whose own name said 71.
//
// Neither is visible without comparing the CPL against the essence, which is
// what `SoundRules` now does at QC time and what these tests pin.

final class SoundChannelAssignmentTests: XCTestCase {

    /// The test bundle carries no AlphaSubToolBinaries resources, so point the
    /// probe at the tool in the repo — the same setup the picture rewrap test
    /// uses.
    override func setUp() {
        super.setUp()
        guard MXFProbe.asdcpInfoOverride == nil else { return }
        let repoTool = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AlphaSubToolBinaries/Resources/asdcp/asdcp-info")
        if FileManager.default.isExecutableFile(atPath: repoTool.path) {
            MXFProbe.asdcpInfoOverride = repoTool.path
        }
    }

    /// The round-trip tests need the probe; without it they would assert on
    /// nothing and pass for the wrong reason.
    private func probeOrSkip(_ url: URL) throws -> MXFProbe.Result {
        guard let probed = try? MXFProbe.probe(url: url) else {
            throw XCTSkip("asdcp-info unavailable.")
        }
        return probed
    }

    // MARK: MainSoundConfiguration, both directions

    func testEightChannelsIsSevenOneDS() {
        XCTAssertEqual(DCPSoundConfiguration.string(channels: 8),
                       "71/L,R,C,LFE,Lss,Rss,Lrs,Rrs")
    }

    func testSixChannelsIsFiveOne() {
        XCTAssertEqual(DCPSoundConfiguration.string(channels: 6), "51/L,R,C,LFE,Ls,Rs")
    }

    /// The count a configuration describes — the check that catches a CPL
    /// claiming 5.1 over a 7.1 file.
    func testChannelCountIsReadBackFromTheString() {
        XCTAssertEqual(DCPSoundConfiguration.channelCount("51/L,R,C,LFE,Ls,Rs"), 6)
        XCTAssertEqual(DCPSoundConfiguration.channelCount("71/L,R,C,LFE,Lss,Rss,Lrs,Rrs"), 8)
        XCTAssertEqual(DCPSoundConfiguration.channelCount("20/L,R"), 2)
    }

    /// RDD 52's Table 3 padding is container width, not mix width: a 5.1 mix
    /// in the 16-slot container is still a 5.1 mix, and reading it as 16
    /// channels would make every Bv2.1 package fail the new QC rule.
    func testPaddingSlotsAreNotCountedAsChannels() {
        XCTAssertEqual(
            DCPSoundConfiguration.channelCount("51/L,R,C,LFE,Ls,Rs,-,-,-,-,-,-,-,-,-,-"), 6)
    }

    func testUnparseableConfigurationHasNoCount() {
        XCTAssertNil(DCPSoundConfiguration.channelCount("nonsense"))
        XCTAssertNil(DCPSoundConfiguration.channelCount(nil))
    }

    /// The writer's own accessors still answer, since the export path and the
    /// panel both call them.
    func testWriterAccessorsAgreeWithTheSharedType() {
        XCTAssertEqual(DCPPackageWriter.CompositionMetadata.soundConfig(channels: 8),
                       DCPSoundConfiguration.string(channels: 8))
        XCTAssertEqual(
            DCPPackageWriter.CompositionMetadata.channelCount(soundConfig: "71/L,R,C,LFE,Lss,Rss,Lrs,Rrs"),
            8)
    }

    // MARK: ST 429-2 configurations

    func testChannelCountImpliesAConfiguration() {
        XCTAssertEqual(DCPChannelAssignmentConfig.forChannelCount(6), .fiveOne)
        XCTAssertEqual(DCPChannelAssignmentConfig.forChannelCount(7), .sixOne)
        XCTAssertEqual(DCPChannelAssignmentConfig.forChannelCount(8), .sevenOneDS)
    }

    /// Stereo and mono have no plain-429-2 configuration of their own, and the
    /// 16-slot Bv2.1 container is a container, not a configuration. Returning
    /// a wrong-but-plausible answer for these would put a false claim in the
    /// file, which is worse than the MCA labelling they actually take.
    func testCountsWithNoConfigurationSaySo() {
        XCTAssertNil(DCPChannelAssignmentConfig.forChannelCount(1))
        XCTAssertNil(DCPChannelAssignmentConfig.forChannelCount(2))
        XCTAssertNil(DCPChannelAssignmentConfig.forChannelCount(16))
    }

    func testConfigurationNumbersMatchTheStandard() {
        XCTAssertEqual(DCPChannelAssignmentConfig.fiveOne.rawValue, 1)
        XCTAssertEqual(DCPChannelAssignmentConfig.sixOne.rawValue, 2)
        XCTAssertEqual(DCPChannelAssignmentConfig.sevenOneSDDS.rawValue, 3)
        XCTAssertEqual(DCPChannelAssignmentConfig.wildTrack.rawValue, 4)
        XCTAssertEqual(DCPChannelAssignmentConfig.sevenOneDS.rawValue, 5)
    }

    // MARK: Reading a descriptor back

    /// asdcp-info's own output, verbatim, for the file that failed.
    private static let unlabelledProbe = """
    SMPTE 429 file essence type is PCM audio, (116219 edit units).
            EditRate: 25/1
     AudioSamplingRate: 48000/1
                Locked: 1
          ChannelCount: 8
      QuantizationBits: 24
            BlockAlign: 24
                AvgBps: 1152000
         LinkedTrackID: 2
     ContainerDuration: 116219
         ChannelFormat: 0
    """

    /// The same file as Resolve wrote it.
    private static let labelledProbe = """
    SMPTE 429 file essence type is PCM audio, (116219 edit units).
            EditRate: 25/1
     AudioSamplingRate: 48000/1
                Locked: 1
          ChannelCount: 8
      QuantizationBits: 24
            BlockAlign: 24
                AvgBps: 1152000
         LinkedTrackID: 2
     ContainerDuration: 116219
         ChannelFormat: 4
    """

    /// ChannelFormat 0 is "Not Labeled" — an absent assignment, not
    /// configuration zero. Reporting it as a value would hide the failure.
    func testNotLabelledReadsAsNoAssignment() {
        XCTAssertNil(MXFProbe.channelAssignment(Self.unlabelledProbe))
        XCTAssertEqual(MXFProbe.channelCount(Self.unlabelledProbe), 8)
    }

    func testAConfigurationIsReadAsItsNumber() {
        XCTAssertEqual(MXFProbe.channelAssignment(Self.labelledProbe), 4)
        XCTAssertEqual(MXFProbe.channelCount(Self.labelledProbe), 8)
        XCTAssertEqual(MXFProbe.samplingRate(Self.labelledProbe), 48000)
    }

    // MARK: Essence classification

    /// A Dolby Atmos track file is sound. It was classified as PICTURE —
    /// "Dolby ATMOS" contains neither "pcm" nor "audio" — so importing one
    /// offered it for a reel's picture slot.
    func testAtmosIsSoundNotPicture() {
        XCTAssertEqual(MXFProbe.classifyEssenceType("Dolby ATMOS"), .sound)
        XCTAssertTrue(MXFProbe.isImmersiveAudio("Dolby ATMOS"))
    }

    func testPCMIsStillSoundAndJPEG2000StillPicture() {
        XCTAssertEqual(MXFProbe.classifyEssenceType("PCM audio"), .sound)
        XCTAssertEqual(MXFProbe.classifyEssenceType("JPEG 2000 pictures"), .picture)
        XCTAssertEqual(MXFProbe.classifyEssenceType("Timed Text"), .subtitle)
        XCTAssertFalse(MXFProbe.isImmersiveAudio("PCM audio"))
    }

    // MARK: Round trip through the real writer

    /// Write eight channels of silence with no MCA config at all — the plain
    /// SMPTE 429 case — and read the file back. Before the fix this produced
    /// ChannelFormat 0, which easyDCP rejects.
    func testAnUnlabelledEightChannelWriteStillDeclaresAConfiguration() throws {
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("sound-\(UUID().uuidString).mxf")
        defer { try? FileManager.default.removeItem(at: out) }

        _ = try SMPTEMXFWriter.writeSilence(
            channels: 8, editRateNum: 25, durationFrames: 2,
            interOpLabels: false, assetUUID: UUID(),
            mcaConfig: nil, channelConfig: nil, to: out)

        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelCount(probe.rawOutput), 8)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.sevenOneDS.rawValue,
                       "eight channels with no other instruction is 7.1 DS, not 'Not Labeled'")
    }

    /// An explicit configuration wins over the count-derived one: eight
    /// channels can be SDDS, and only the operator knows.
    func testAnExplicitConfigurationIsHonoured() throws {
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("sound-\(UUID().uuidString).mxf")
        defer { try? FileManager.default.removeItem(at: out) }

        _ = try SMPTEMXFWriter.writeSilence(
            channels: 8, editRateNum: 25, durationFrames: 2,
            interOpLabels: false, assetUUID: UUID(),
            mcaConfig: nil, channelConfig: .sevenOneSDDS, to: out)

        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.sevenOneSDDS.rawValue)
    }

    /// The failing package's exact shape, reproduced.
    ///
    /// Resolve writes its 7.1 sound file as Configuration 4 (Wild Track) and
    /// attaches no MCA labels — Configuration 4 *means* "described by MCA
    /// labels", so that claim is already unsupported in the source. Rewrapping
    /// it must neither keep the unsupported claim nor blank the assignment
    /// (which is what shipped): eight channels with no labels is 7.1 DS.
    func testAWildTrackClaimWithNoLabelsBecomesTheRealLayout() throws {
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("src-\(UUID().uuidString).mxf")
        let rewrapped = FileManager.default.temporaryDirectory
            .appendingPathComponent("dst-\(UUID().uuidString).mxf")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: rewrapped)
        }

        _ = try SMPTEMXFWriter.writeSilence(
            channels: 8, editRateNum: 25, durationFrames: 2,
            interOpLabels: false, assetUUID: UUID(),
            mcaConfig: nil, channelConfig: .wildTrack, to: source)
        let sourceProbe = try probeOrSkip(source)
        XCTAssertEqual(MXFProbe.channelAssignment(sourceProbe.rawOutput),
                       DCPChannelAssignmentConfig.wildTrack.rawValue,
                       "the fixture is meant to look like Resolve's output")

        _ = try SMPTEMXFWriter.rewrap(source: source, to: rewrapped,
                                      newAssetUUID: UUID(),
                                      interOpLabels: false,
                                      mcaConfig: nil,
                                      channelConfig: nil) { _, _ in true }

        let probe = try probeOrSkip(rewrapped)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.sevenOneDS.rawValue)
        XCTAssertEqual(MXFProbe.channelCount(probe.rawOutput), 8)
    }

    /// The regression itself: rewrapping a file that declares a configuration
    /// must not erase it.
    func testRewrapKeepsTheSourcesChannelAssignment() throws {
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("src-\(UUID().uuidString).mxf")
        let rewrapped = FileManager.default.temporaryDirectory
            .appendingPathComponent("dst-\(UUID().uuidString).mxf")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: rewrapped)
        }

        _ = try SMPTEMXFWriter.writeSilence(
            channels: 6, editRateNum: 25, durationFrames: 2,
            interOpLabels: false, assetUUID: UUID(),
            mcaConfig: nil, channelConfig: .fiveOne, to: source)

        _ = try SMPTEMXFWriter.rewrap(source: source, to: rewrapped,
                                      newAssetUUID: UUID(),
                                      interOpLabels: false,
                                      mcaConfig: nil,
                                      channelConfig: nil) { _, _ in true }

        let probe = try probeOrSkip(rewrapped)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.fiveOne.rawValue,
                       "the rewrap used to blank this, which is what easyDCP rejected")
    }
}

// MARK: - MainSoundConfiguration channel symbols
//
// DaVinci Resolve's built-in SMPTE DCP export writes a 5.1 layout as
// "51/L,R,C,LFE,LsLss,RsRss" — each surround slot carrying its own symbol run
// together with the 7.1 symbol for the same speaker position. The string below
// is copied verbatim from a delivered feature package, whose
// CPL names Fraunhofer easyDCP Creator+ as its creator because that is what
// Resolve's encoder reports itself as.
//
// ClairMeta types this element as a bare `xs:string` and checks nothing in it,
// so such a package passes every QC pass on the market. These tests pin both
// halves: that we catch it, and — the harder half — that we leave every
// conformant string alone.
final class SoundConfigurationSymbolTests: XCTestCase {

    private let resolve51 = "51/L,R,C,LFE,LsLss,RsRss"

    func testResolveFiveOneIsRepairedToTheCanonicalLayout() throws {
        let repair = try XCTUnwrap(DCPSoundConfiguration.repair(resolve51))
        XCTAssertEqual(repair.corrected, "51/L,R,C,LFE,Ls,Rs")
        XCTAssertTrue(repair.isComplete)
        XCTAssertEqual(repair.statedSymbols, ["LsLss", "RsRss"])
        XCTAssertEqual(repair.defects.map(\.slot), [5, 6],
                       "the surround slots, 1-based — an operator reads slot numbers")
        XCTAssertEqual(repair.defects.compactMap(\.corrected), ["Ls", "Rs"])
        XCTAssertEqual(repair.original, resolve51, "the claim is kept for the report")
    }

    /// The repaired string must survive the round trip the writer puts it
    /// through, or a Bv2.1 export re-pads a value nobody re-checked.
    func testRepairedStringStillCountsAndPadsAsSixChannels() throws {
        let repair = try XCTUnwrap(DCPSoundConfiguration.repair(resolve51))
        XCTAssertEqual(DCPSoundConfiguration.channelCount(repair.corrected), 6)
        XCTAssertEqual(DCPSoundConfiguration.padded(repair.corrected, toChannels: 16),
                       "51/L,R,C,LFE,Ls,Rs,-,-,-,-,-,-,-,-,-,-")
    }

    /// The half that matters most: silence on everything legitimate. A rule
    /// that rewrites correct packages is worse than the defect it chases.
    func testConformantConfigurationsAreLeftAlone() {
        let good = [
            "10/C",
            "20/L,R",
            "51/L,R,C,LFE,Ls,Rs",
            "61/L,R,C,LFE,Ls,Rs,Cs",
            "71/L,R,C,LFE,Lss,Rss,Lrs,Rrs",   // Lss/Rss are real, not manglings
            "SDS/L,R,C,LFE,Ls,Rs,Lc,Rc",
            "51/L,R,C,LFE,Ls,Rs,HI,VIN",       // RDD 52 optional channels
            "51/L,R,C,LFE,Ls,Rs,-,-,-,-,-,-,-,-,-,-",  // Bv2.1 16-slot padding
        ]
        for config in good {
            XCTAssertNil(DCPSoundConfiguration.repair(config),
                         "\(config) is conformant and must not be touched")
        }
    }

    func testEveryDerivedConfigurationStringIsSelfConsistent() {
        for channels in [1, 2, 6, 7, 8] {
            let config = DCPSoundConfiguration.string(channels: channels)
            XCTAssertNotNil(config, "\(channels) channels has a conventional layout")
            XCTAssertNil(DCPSoundConfiguration.repair(config),
                         "what we write must pass what we check")
            XCTAssertEqual(DCPSoundConfiguration.channelCount(config), channels)
        }
    }

    func testNilAndUngrammaticalStringsAreNotThisRulesBusiness() {
        XCTAssertNil(DCPSoundConfiguration.repair(nil))
        XCTAssertNil(DCPSoundConfiguration.repair(""))
        // No "/" is a grammar violation, a different defect entirely.
        XCTAssertNil(DCPSoundConfiguration.repair("L,R,C,LFE,Ls,Rs"))
    }

    /// A symbol we cannot resolve is reported but never guessed at. Half a
    /// repair would ship an invention in place of the package's own claim.
    func testUnresolvableSymbolIsReportedButNotInvented() throws {
        let repair = try XCTUnwrap(DCPSoundConfiguration.repair("51/L,R,C,LFE,Ls,Wombat"))
        XCTAssertFalse(repair.isComplete)
        XCTAssertEqual(repair.defects.count, 1)
        XCTAssertEqual(repair.defects[0].stated, "Wombat")
        XCTAssertNil(repair.defects[0].corrected,
                     "\"Rs\" is not a prefix of \"Wombat\", so nothing is derivable")
        XCTAssertEqual(repair.corrected, "51/L,R,C,LFE,Ls,Wombat",
                       "an incomplete repair leaves the string as imported")
    }

    /// Slots past the soundfield group have no canonical symbol to compare
    /// against, so a bad one there is reported without a correction.
    func testMalformedOptionalChannelIsReportedWithoutACorrection() throws {
        let repair = try XCTUnwrap(DCPSoundConfiguration.repair("51/L,R,C,LFE,Ls,Rs,HIHi"))
        XCTAssertFalse(repair.isComplete)
        XCTAssertEqual(repair.defects.map(\.slot), [7])
        XCTAssertNil(repair.defects[0].corrected)
    }
}
