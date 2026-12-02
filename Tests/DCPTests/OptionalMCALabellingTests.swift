import XCTest
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

// MARK: - "auto-optional": MCA labelling for a plain SMPTE package
//
// A 7.1 DCP shipped as ST 429-2 Configuration 5 with no MCA labels. That is
// legal — easyDCP passes it — but ClairMeta warns on every assignment that is
// not Configuration 4 (`check_sound_cpl_channel_assignments`: `if cf != 4`),
// because ISDCF Doc 4 and RDD 52 §10.3.1 want Configuration 4 plus ST 377-4
// labels on new work. AlphaDCP had the labelling code and never asked for it:
// `exportConfig` returned nil for anything that was not Bv2.1, so a project
// with no audio routing fell through to "derive a configuration from the
// channel count".
//
// The fix asks for labelling on plain SMPTE too, through a sentinel that must
// NOT behave like Bv2.1's "auto":
//
//   "auto"           Bv2.1. Labelling is mandatory, so a channel count with no
//                    standard bed has to fail the export.
//   "auto-optional"  Plain SMPTE. Labelling is wanted, so a count WITH a bed is
//                    labelled — but a count without one must leave the file
//                    alone and keep its ST 429-2 configuration, or deliverables
//                    that used to export would stop exporting.
//
// ⚠️ THE PREMISE ABOVE WAS WRONG, and 1.0.0b11 shipped it. Labelling was paired
// with Configuration 4, and easyDCP 4.3.4 failed the resulting ST 429-2 package
// with "Audio Channel Format (Wild Track Format) not supported with MCA
// Framework" (error 13, four compositions). Configuration 4 alongside MCA
// sub-descriptors is RDD 52:2020 §10.3.1, and its own footnote 4 ends: "This
// usage is not specified in the current version of ST 429-2." ClairMeta's
// "assignment should be 4" check cites RDD 52 and applies it to every DCP —
// which is what sent us down this road.
//
// So the rule now has two halves, and the tests below pin both:
//   - a plain ST 429-2 package is NOT labelled unless its routing says so
//     (`exportConfig`), and
//   - when it IS labelled it declares Configuration 6, the ST 429-2 Annex
//     A.2.2 MCA assignment — never Configuration 4, which stays Bv2.1's.
// The sentinels below still behave as described; what changed is who sends
// them and what ChannelAssignment travels alongside.

final class OptionalMCALabellingTests: XCTestCase {

    override func setUp() {
        super.setUp()
        let repoTool = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AlphaSubToolBinaries/Resources/asdcp/asdcp-info")
        if FileManager.default.isExecutableFile(atPath: repoTool.path) {
            MXFProbe.asdcpInfoOverride = repoTool.path
        }
    }

    private func probeOrSkip(_ url: URL) throws -> MXFProbe.Result {
        guard let probed = try? MXFProbe.probe(url: url) else {
            throw XCTSkip("asdcp-info unavailable.")
        }
        return probed
    }

    private func write(channels: Int, mcaConfig: String?,
                       channelConfig: DCPChannelAssignmentConfig? = nil) throws -> (URL, String?) {
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("optmca-\(UUID().uuidString).mxf")
        let xml = try SMPTEMXFWriter.writeSilence(
            channels: channels, editRateNum: 25, durationFrames: 2,
            interOpLabels: false, assetUUID: UUID(),
            mcaConfig: mcaConfig, channelConfig: channelConfig, to: out)
        return (out, xml)
    }

    // MARK: What lands in the MXF

    /// The delivery that started this: eight channels, no routing. It used to
    /// come out as Configuration 5 with no labels — legal, but the one thing
    /// ClairMeta warns about.
    func testEightChannelsAreLabelledAndBecomeConfigurationFour() throws {
        let (out, xml) = try write(channels: 8, mcaConfig: "auto-optional")
        defer { try? FileManager.default.removeItem(at: out) }

        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.wildTrack.rawValue,
                       "Configuration 4 is what ISDCF Doc 4 asks for")
        XCTAssertNotNil(xml)
        XCTAssertTrue(xml?.contains("SoundfieldGroupLabelSubDescriptor") == true,
                      "Configuration 4 without labels is the claim easyDCP rejects")
    }

    /// InterOp carries no ST 429-2 ChannelAssignment by default ("Default is
    /// no label (valid for Interop only)" — asdcp-wrap). The layout's
    /// Configuration 1 made ClairMeta warn on every InterOp package.
    func testAnInterOpFileCarriesNoChannelAssignmentByDefault() throws {
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("iop-\(UUID().uuidString).mxf")
        defer { try? FileManager.default.removeItem(at: out) }
        _ = try SMPTEMXFWriter.writeSilence(channels: 6, editRateNum: 24, durationFrames: 2,
                                            interOpLabels: true, assetUUID: UUID(),
                                            mcaConfig: nil, channelConfig: nil, to: out)
        let probe = try probeOrSkip(out)
        let assignment = MXFProbe.channelAssignment(probe.rawOutput)
        XCTAssertTrue(assignment == nil || assignment == 0,
                      "InterOp should carry no channel assignment, got \(String(describing: assignment))")
    }

    func testAnInterOpFileKeepsAnExplicitWildTrack() throws {
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("iop-\(UUID().uuidString).mxf")
        defer { try? FileManager.default.removeItem(at: out) }
        _ = try SMPTEMXFWriter.writeSilence(channels: 6, editRateNum: 24, durationFrames: 2,
                                            interOpLabels: true, assetUUID: UUID(),
                                            mcaConfig: nil, channelConfig: .wildTrack, to: out)
        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.wildTrack.rawValue)
    }

    func testSixChannelsAreLabelledToo() throws {
        let (out, xml) = try write(channels: 6, mcaConfig: "auto-optional")
        defer { try? FileManager.default.removeItem(at: out) }

        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.wildTrack.rawValue)
        XCTAssertTrue(xml?.contains("SoundfieldGroupLabelSubDescriptor") == true)
    }

    /// The regression the sentinel exists to prevent. Seven channels have no
    /// standard bed in this asdcplib, so "auto" would abort the whole export.
    /// "auto-optional" must write the file anyway, carrying the configuration
    /// its channel count implies — 6.1.
    func testAnUnlabellableCountStillExports() throws {
        let (out, xml) = try write(channels: 7, mcaConfig: "auto-optional")
        defer { try? FileManager.default.removeItem(at: out) }

        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.sixOne.rawValue,
                       "no bed to label with, so keep the ST 429-2 configuration")
        XCTAssertTrue(xml == nil || xml?.isEmpty == true,
                      "nothing was labelled, so there is no Reg-XML to mirror")
    }

    /// Asking for nothing still gets the old behaviour — the count-derived
    /// configuration, never a blank assignment.
    func testNoRequestIsUnchanged() throws {
        let (out, _) = try write(channels: 8, mcaConfig: nil)
        defer { try? FileManager.default.removeItem(at: out) }

        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.sevenOneDS.rawValue)
    }

    // MARK: The rewrap path
    //
    // `writeSilence` is not how a delivery is made — a real package rewraps the
    // source's sound essence, and that is a different entry point with its own
    // ChannelFormat decision. The 7.1 package that started this went through
    // here, so the sentinel has to be resolved here too.

    private func rewrap(_ source: URL, mcaConfig: String?,
                        channelConfig: DCPChannelAssignmentConfig? = nil) throws -> (URL, String?) {
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("optmca-rw-\(UUID().uuidString).mxf")
        let xml = try SMPTEMXFWriter.rewrap(source: source, to: out,
                                            newAssetUUID: UUID(),
                                            interOpLabels: false,
                                            mcaConfig: mcaConfig,
                                            channelConfig: channelConfig) { _, _ in true }
        return (out, xml)
    }

    /// The delivery's exact shape: an unlabelled 7.1 source, rewrapped into the
    /// package. It came out as Configuration 5; it must now come out as
    /// Configuration 4 with labels behind the claim.
    func testRewrappingAnUnlabelledSevenOneLabelsIt() throws {
        let (source, _) = try write(channels: 8, mcaConfig: nil)
        defer { try? FileManager.default.removeItem(at: source) }
        let sourceProbe = try probeOrSkip(source)
        XCTAssertEqual(MXFProbe.channelAssignment(sourceProbe.rawOutput),
                       DCPChannelAssignmentConfig.sevenOneDS.rawValue,
                       "the fixture is meant to look like the shipped package")

        let (out, xml) = try rewrap(source, mcaConfig: "auto-optional")
        defer { try? FileManager.default.removeItem(at: out) }

        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.wildTrack.rawValue)
        XCTAssertTrue(xml?.contains("SoundfieldGroupLabelSubDescriptor") == true,
                      "the CPL mirrors these, so they have to exist")
    }

    /// A width with no bed still rewraps — the case that would otherwise turn a
    /// working export into a hard failure.
    func testRewrappingAnUnlabellableWidthStillSucceeds() throws {
        let (source, _) = try write(channels: 7, mcaConfig: nil)
        defer { try? FileManager.default.removeItem(at: source) }

        let (out, xml) = try rewrap(source, mcaConfig: "auto-optional")
        defer { try? FileManager.default.removeItem(at: out) }

        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.sixOne.rawValue,
                       "the source's own assignment survives, never blanked")
        XCTAssertTrue(xml == nil || xml?.isEmpty == true)
    }

    // MARK: Configuration 6 — labelling a plain ST 429-2 package
    //
    // The b11 regression, at the level it was introduced. easyDCP 4.3.4:
    // "Audio Channel Format (Wild Track Format) not supported with MCA
    // Framework." RDD 52:2020 §10.3.2 footnote 4 explains why — Configuration
    // 4 + MCA is RDD 52's own pairing, "not specified in the current version
    // of ST 429-2".

    /// A labelled ST 429-2 sound track file declares Configuration 6, the MCA
    /// assignment of ST 429-2 Annex A.2.2, and carries the labels behind it.
    func testALabelledPlainSMPTEFileDeclaresConfigurationSix() throws {
        let (out, xml) = try write(channels: 8, mcaConfig: "71(L,R,C,LFE,Lss,Rss,Lrs,Rrs)",
                                   channelConfig: .mca)
        defer { try? FileManager.default.removeItem(at: out) }

        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.mca.rawValue,
                       "Configuration 4 here is what easyDCP fails")
        XCTAssertTrue(xml?.contains("SoundfieldGroupLabelSubDescriptor") == true,
                      "an MCA assignment with no labels is the mirror-image defect")
    }

    /// Bv2.1 is untouched: RDD 52 §10.3.1 requires Configuration 4, and the
    /// writer still defaults to it when the caller states nothing.
    func testBv21LabellingStillDeclaresConfigurationFour() throws {
        let (out, xml) = try write(channels: 8, mcaConfig: "71(L,R,C,LFE,Lss,Rss,Lrs,Rrs)",
                                   channelConfig: .wildTrack)
        defer { try? FileManager.default.removeItem(at: out) }

        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.wildTrack.rawValue)
        XCTAssertTrue(xml?.contains("SoundfieldGroupLabelSubDescriptor") == true)
    }

    /// The rewrap path is the one the shipped package went through.
    func testRewrappingIntoAPlainSMPTEPackageDeclaresConfigurationSix() throws {
        let (source, _) = try write(channels: 8, mcaConfig: nil)
        defer { try? FileManager.default.removeItem(at: source) }

        let (out, xml) = try rewrap(source, mcaConfig: "71(L,R,C,LFE,Lss,Rss,Lrs,Rrs)",
                                    channelConfig: .mca)
        defer { try? FileManager.default.removeItem(at: out) }

        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.mca.rawValue)
        XCTAssertTrue(xml?.contains("SoundfieldGroupLabelSubDescriptor") == true)
    }

    /// The other half of the pair: a file that declares the MCA assignment but
    /// carries no labels is as broken as Configuration 4 without them, so a
    /// rewrap that is not labelling must not keep it.
    func testAnMCAAssignmentIsNotKeptWhenTheRewrapDropsTheLabels() throws {
        let (source, _) = try write(channels: 8, mcaConfig: "71(L,R,C,LFE,Lss,Rss,Lrs,Rrs)",
                                    channelConfig: .mca)
        defer { try? FileManager.default.removeItem(at: source) }

        let (out, xml) = try rewrap(source, mcaConfig: nil)
        defer { try? FileManager.default.removeItem(at: out) }

        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.sevenOneDS.rawValue,
                       "no labels behind it, so it falls back to the layout's own configuration")
        XCTAssertTrue(xml == nil || xml?.isEmpty == true)
    }

    /// An already-labelled source is relayed whatever its width — the labels
    /// describe the mix and are right by construction, so "no standard bed for
    /// this count" must not throw them away.
    func testAnAlreadyLabelledSourceIsRelayed() throws {
        let (source, sourceXML) = try write(channels: 8, mcaConfig: "auto-optional")
        defer { try? FileManager.default.removeItem(at: source) }
        XCTAssertTrue(sourceXML?.contains("SoundfieldGroupLabelSubDescriptor") == true)

        let (out, xml) = try rewrap(source, mcaConfig: "auto-optional")
        defer { try? FileManager.default.removeItem(at: out) }

        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.wildTrack.rawValue)
        XCTAssertTrue(xml?.contains("SoundfieldGroupLabelSubDescriptor") == true)
    }

    // MARK: Wild Track Format as the operator's choice
    //
    // Resolve defaults to it and easyDCP writes it, and ClairMeta errors on
    // anything else. These probe the ESSENCE with asdcp-info rather than the
    // planner's intent: the planner asking for Configuration 4 and the byte in
    // the sound track file saying 4 are two different claims, and 1.0.0b11
    // proved the second one is what a validator reads.

    /// Chosen, an unlabelled 5.1 comes out as Configuration 4 rather than
    /// Configuration 1 — WITHOUT MCA sub-descriptors. That pairing is the one
    /// easyDCP 4.3.4 rejected, so a Wild Track file must not acquire labels
    /// simply by being Wild Track.
    func testWildTrackWritesConfiguration4WithoutLabels() throws {
        let (source, _) = try write(channels: 6, mcaConfig: nil)
        defer { try? FileManager.default.removeItem(at: source) }

        let (out, xml) = try rewrap(source, mcaConfig: nil, channelConfig: .wildTrack)
        defer { try? FileManager.default.removeItem(at: out) }

        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.wildTrack.rawValue,
                       "the essence itself must declare Configuration 4")
        XCTAssertNil(xml, "Wild Track alone must not pull in the MCA framework")
    }

    /// And the unchosen path is untouched: the same 5.1 still writes
    /// Configuration 1, so nothing about the default delivery moved.
    func testAutomaticStillWritesTheLayoutsOwnConfiguration() throws {
        let (source, _) = try write(channels: 6, mcaConfig: nil)
        defer { try? FileManager.default.removeItem(at: source) }

        let (out, _) = try rewrap(source, mcaConfig: nil, channelConfig: .fiveOne)
        defer { try? FileManager.default.removeItem(at: out) }

        let probe = try probeOrSkip(out)
        XCTAssertEqual(MXFProbe.channelAssignment(probe.rawOutput),
                       DCPChannelAssignmentConfig.fiveOne.rawValue)
    }
}
