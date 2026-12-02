import XCTest
import AlphaSubCore
import AlphaSubFormats
import ASDCPBridge
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// Phase 5a bridge round-trips: our 429-5 writer must produce MXFs our own
/// KLV reader (and ffprobe) accept.
final class SMPTEMXFTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        registerAllFormats()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-smpte-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
    }

    func testTimedTextMXFRoundTripsThroughKLVReader() throws {
        // Real 428-7 XML from the existing SMPTE exporter.
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Épreuve de traversée")]),
        ]
        var opts = ExportOptions()
        opts.sourceFrameRate = .fps24
        let xml = try DCPSMPTEExporter.export([track], options: opts)

        let mxfURL = tempDir.appendingPathComponent("sub.mxf")
        try SMPTEMXFWriter.writeTimedText(
            xml: xml,
            assetUUID: UUID(),
            editRateNum: 24,
            containerDuration: 120,
            namespaceName: "http://www.smpte-ra.org/schemas/428-7/2010/DCST",
            languageTag: "fr",
            fonts: [],
            to: mxfURL)

        // Our own import path unwraps it.
        let recovered = try MXFKLVReader.extractSubtitleXML(from: mxfURL)
        XCTAssertTrue(DCPSMPTEImporter.canImport(recovered))
        let tracks = try DCPSMPTEImporter.import(recovered, options: nil)
        let sub = try XCTUnwrap(tracks.first?.subtitles.first)
        XCTAssertTrue(sub.plainText.contains("Épreuve"))
        XCTAssertEqual(sub.startTime.seconds, 1, accuracy: 0.05)
    }

    func testAsdcplibCanReadBackTimedText() throws {
        // Reproduce EasyDCP's read path: asdcplib's OWN reader must extract the
        // main XML from the MXF we write. If this fails, EasyDCP shows
        // "No subtitle document for track file available".
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Readback")]),
        ]
        var opts = ExportOptions()
        opts.sourceFrameRate = .fps24
        let xml = try DCPSMPTEExporter.export([track], options: opts)
        let root = try XCTUnwrap(try XMLDocument(data: xml, options: []).rootElement())
        let ns = try XCTUnwrap(root.uri)

        let mxfURL = tempDir.appendingPathComponent("readback.mxf")
        try SMPTEMXFWriter.writeTimedText(
            xml: xml, assetUUID: UUID(), editRateNum: 24, containerDuration: 120,
            namespaceName: ns, languageTag: "fr", fonts: [], to: mxfURL)

        var buf = [CChar](repeating: 0, count: 2_000_000)
        var err = [CChar](repeating: 0, count: 512)
        let status = mxfURL.path.withCString { p in
            asdcpb_read_timed_text(p, &buf, 2_000_000, &err, 512)
        }
        XCTAssertEqual(status, 0, "asdcplib readback failed: \(String(cString: err))")
        let recovered = String(cString: buf)
        XCTAssertTrue(recovered.contains("Readback"), "XML not recovered via asdcplib")
    }

    func testMXFTrackFileIdMatchesAssetUUID() throws {
        // The MXF's WriterInfo AssetUUID (its track-file id) MUST equal the
        // asset UUID the CPL/ASSETMAP reference, or EasyDCP can't bind the MXF
        // to the reel ("No subtitle document for track file available").
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                                    endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                                    textBlocks: [TextBlock(plainText: "Bind")])]
        var opts = ExportOptions(); opts.sourceFrameRate = .fps24
        let xml = try DCPSMPTEExporter.export([track], options: opts)
        let ns = try XCTUnwrap(try XMLDocument(data: xml, options: []).rootElement()?.uri)

        let assetID = UUID()
        let subURL = tempDir.appendingPathComponent("bind-sub.mxf")
        try SMPTEMXFWriter.writeTimedText(
            xml: xml, assetUUID: assetID, editRateNum: 24, containerDuration: 120,
            namespaceName: ns, languageTag: "fr", fonts: [], to: subURL)
        XCTAssertEqual(try SMPTEMXFWriter.readAssetUUID(subURL).lowercased(),
                       assetID.uuidString.lowercased(),
                       "subtitle MXF track-file id must equal the CPL asset UUID")

        let sndID = UUID()
        let sndURL = tempDir.appendingPathComponent("bind-snd.mxf")
        try SMPTEMXFWriter.writeSilence(channels: 6, editRateNum: 24, durationFrames: 24,
                                        interOpLabels: false, assetUUID: sndID, to: sndURL)
        XCTAssertEqual(try SMPTEMXFWriter.readAssetUUID(sndURL).lowercased(),
                       sndID.uuidString.lowercased(),
                       "silent-audio MXF track-file id must equal the CPL asset UUID")
    }

    func testDescriptorNamespaceMatchesXMLNamespace() throws {
        // Regression: EasyDCP Player reported "no subtitle document for track
        // file" when the MXF descriptor's NamespaceName (2010) disagreed with
        // the 428-7 XML's declared namespace (2014). The descriptor must carry
        // the XML's actual root namespace.
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Namespace check")]),
        ]
        var opts = ExportOptions()
        opts.sourceFrameRate = .fps24
        let xml = try DCPSMPTEExporter.export([track], options: opts)

        // Derive the namespace from the XML exactly as DCPPackageWriter does.
        let root = try XCTUnwrap(try XMLDocument(data: xml, options: []).rootElement())
        let xmlNamespace = try XCTUnwrap(root.uri)
        XCTAssertTrue(xmlNamespace.contains("2014/DCST"),
                      "exporter should emit the 2014 DCST namespace, got \(xmlNamespace)")

        let mxfURL = tempDir.appendingPathComponent("ns.mxf")
        try SMPTEMXFWriter.writeTimedText(
            xml: xml, assetUUID: UUID(), editRateNum: 24, containerDuration: 120,
            namespaceName: xmlNamespace, languageTag: "fr", fonts: [], to: mxfURL)

        let descriptorNS = try SMPTEMXFWriter.readTimedTextNamespace(mxfURL)
        XCTAssertEqual(descriptorNS, xmlNamespace,
                       "MXF descriptor namespace must match the XML root namespace")
    }

    func testTimedTextMXFCarriesFontResource() throws {
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(2, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Font test")]),
        ]
        let fontUUID = UUID()
        var opts = ExportOptions()
        opts.sourceFrameRate = .fps24
        opts.extra["dcp_font_urn"] = "urn:uuid:\(fontUUID.uuidString.lowercased())"
        let xml = try DCPSMPTEExporter.export([track], options: opts)

        // A small fake font payload (content doesn't matter for wrapping).
        let fontURL = tempDir.appendingPathComponent("font.otf")
        try Data(repeating: 0x42, count: 4096).write(to: fontURL)

        let mxfURL = tempDir.appendingPathComponent("sub-font.mxf")
        try SMPTEMXFWriter.writeTimedText(
            xml: xml, assetUUID: UUID(), editRateNum: 24, containerDuration: 60,
            namespaceName: "http://www.smpte-ra.org/schemas/428-7/2010/DCST",
            languageTag: "fr",
            fonts: [SMPTEMXFWriter.FontResource(uuid: fontUUID, fileURL: fontURL)],
            to: mxfURL)

        let size = try FileManager.default.attributesOfItem(atPath: mxfURL.path)[.size] as? Int ?? 0
        XCTAssertGreaterThan(size, 4096, "font resource should be inside the MXF")
        // XML still recoverable alongside the ancillary resource.
        let recovered = try MXFKLVReader.extractSubtitleXML(from: mxfURL)
        XCTAssertTrue(DCPSMPTEImporter.canImport(recovered))
    }

    /// A rewrap fetches each resource by the AncillaryResourceID the document
    /// names it by. Pairing by file order put the wrong bytes under a UUID
    /// whenever a writer stored the resources in another order than the
    /// document references them in — so this file stores them backwards.
    func testTimedTextResourcesAreReadByIDNotByFileOrder() throws {
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(2, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Font test")]),
        ]
        let fontUUID = UUID(), pngUUID = UUID()
        var opts = ExportOptions()
        opts.sourceFrameRate = .fps24
        opts.extra["dcp_font_urn"] = "urn:uuid:\(fontUUID.uuidString.lowercased())"
        let xml = try DCPSMPTEExporter.export([track], options: opts)

        let fontBytes = Data(repeating: 0x42, count: 4096)
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0x11, count: 512)
        let fontURL = tempDir.appendingPathComponent("font.otf")
        let pngURL = tempDir.appendingPathComponent("image.png")
        try fontBytes.write(to: fontURL)
        try pngBytes.write(to: pngURL)

        let mxfURL = tempDir.appendingPathComponent("sub-order.mxf")
        try SMPTEMXFWriter.writeTimedText(
            xml: xml, assetUUID: UUID(), editRateNum: 24, containerDuration: 60,
            namespaceName: "http://www.smpte-ra.org/schemas/428-7/2014/DCST",
            languageTag: "fr",
            fonts: [SMPTEMXFWriter.FontResource(uuid: pngUUID, fileURL: pngURL, isPNG: true),
                    SMPTEMXFWriter.FontResource(uuid: fontUUID, fileURL: fontURL)],
            to: mxfURL)

        let byID = try SMPTEMXFWriter.readTimedTextResources(mxfURL, ids: [fontUUID, pngUUID],
                                                             scratch: tempDir)
        XCTAssertEqual(byID[fontUUID], fontBytes, "the font's ID must give the font's bytes")
        XCTAssertEqual(byID[pngUUID], pngBytes, "the PNG's ID must give the PNG's bytes")
        // File order is PNG first, so pairing in document order would have
        // swapped them.
        XCTAssertEqual(try MXFKLVReader.extractTimedTextResources(from: mxfURL).ancillaries.first, pngBytes)

        XCTAssertThrowsError(try SMPTEMXFWriter.readTimedTextResources(mxfURL, ids: [UUID()], scratch: tempDir),
                             "an ID the file does not hold must fail, not return a neighbour's bytes")
    }

    func testSilenceMXF() throws {
        let mxfURL = tempDir.appendingPathComponent("silence.mxf")
        try SMPTEMXFWriter.writeSilence(channels: 6, editRateNum: 24,
                                        durationFrames: 48, interOpLabels: false,
                                        assetUUID: UUID(),
                                        to: mxfURL)
        // 48 frames at 24 fps = 2 s of 6-ch 24-bit 48 kHz ≈ 1.7 MB.
        let size = try FileManager.default.attributesOfItem(atPath: mxfURL.path)[.size] as? Int ?? 0
        XCTAssertGreaterThan(size, 1_500_000)

        if let ffprobe = FFTool.ffprobe {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ffprobe)
            p.arguments = ["-v", "error", "-show_entries",
                           "stream=codec_name,channels,sample_rate", "-of", "csv=p=0", mxfURL.path]
            let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
            try p.run()
            let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            p.waitUntilExit()
            XCTAssertTrue(text.contains("pcm_s24"), "expected 24-bit PCM, got \(text)")
            XCTAssertTrue(text.contains("6"), "expected 6 channels, got \(text)")
        }
    }

    /// A rewrap of an already MCA-labelled sound file must carry the source's
    /// labels across — the "auto" config relays them. The failure this gates:
    /// rewrapping a conformant Bv2.1 16-channel track aborted the whole
    /// export with "no standard layout for 16 channels", because no default
    /// layout exists for 16 and the source's own labels were ignored.
    func testRewrapAutoRelaysTheSourceMCALabels() throws {
        let srcURL = tempDir.appendingPathComponent("labelled.mxf")
        try SMPTEMXFWriter.writeSilence(channels: 6, editRateNum: 24,
                                        durationFrames: 48, interOpLabels: false,
                                        assetUUID: UUID(),
                                        mcaConfig: "51(L,R,C,LFE,Ls,Rs)",
                                        to: srcURL)

        let dstURL = tempDir.appendingPathComponent("rewrapped.mxf")
        let mirror = try SMPTEMXFWriter.rewrap(source: srcURL, to: dstURL,
                                               newAssetUUID: UUID(),
                                               interOpLabels: false,
                                               mcaConfig: "auto",
                                               progress: { _, _ in true })

        let mirrorXML = try XCTUnwrap(mirror, "a relayed label set must mirror to the CPL")
        XCTAssertTrue(mirrorXML.contains("SoundfieldGroupLabelSubDescriptor"), mirrorXML)
        XCTAssertTrue(mirrorXML.contains("AudioChannelLabelSubDescriptor"), mirrorXML)
    }

    /// The fallback still fires when the source has no labels and the count
    /// has a standard bed: "auto" on an unlabelled 6-channel file writes the
    /// 5.1 labels, exactly as before the relay existed.
    func testRewrapAutoFallsBackToTheStandardBed() throws {
        let srcURL = tempDir.appendingPathComponent("unlabelled.mxf")
        try SMPTEMXFWriter.writeSilence(channels: 6, editRateNum: 24,
                                        durationFrames: 48, interOpLabels: false,
                                        assetUUID: UUID(),
                                        to: srcURL)

        let dstURL = tempDir.appendingPathComponent("rewrapped-default.mxf")
        let mirror = try SMPTEMXFWriter.rewrap(source: srcURL, to: dstURL,
                                               newAssetUUID: UUID(),
                                               interOpLabels: false,
                                               mcaConfig: "auto",
                                               progress: { _, _ in true })

        let mirrorXML = try XCTUnwrap(mirror)
        XCTAssertTrue(mirrorXML.contains("SoundfieldGroupLabelSubDescriptor"), mirrorXML)
    }
}

/// Full SMPTE authoring loop against the real Resolve SMPTE OV.
final class RealSMPTEAuthoringTests: XCTestCase {

    private let ovURL = PrivateFixtures.fixture("short-smpte-ov")
    private var outputDir: URL!

    override func setUpWithError() throws {
        registerAllFormats()
        try XCTSkipIf(!FileManager.default.fileExists(atPath: ovURL.path), "real SMPTE OV absent")
        outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-smptevf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let outputDir { try? FileManager.default.removeItem(at: outputDir) }
    }

    func testAuthorSMPTEVFAgainstRealOV() throws {
        let ov = try DCPPackageReader.read(packageURL: ovURL)
        XCTAssertEqual(ov.composition.standard, .smpte)

        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            Subtitle(startTime: Timecode.fromSeconds(8, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(11, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Version SMPTE")]),
        ]
        let reels = ReelMapper.splitIntoReels(track: track,
            reelDurations: ov.composition.reels.map(\.durationEditUnits),
            editRate: ov.composition.editRate)

        let request = DCPPackageWriter.Request(
            packageName: "AQuietSea_SHR_S-239_EN-FR_BE_51_2K_ALS_20260726_ALS_SMPTE_VF",
            contentKind: "short",
            standard: .smpte,
            sourceComposition: ov.composition,
            mediaMode: .reference,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "AQuietSea_SHR_S-239_EN-FR_BE_51_2K_ALS_20260726_ALS_SMPTE_VF",
                reels: reels)],
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        XCTAssertTrue(files.contains("ASSETMAP.xml"), "SMPTE uses ASSETMAP.xml")
        XCTAssertTrue(files.contains("VOLINDEX.xml"))
        XCTAssertTrue(files.contains { $0.hasSuffix("_sub.mxf") },
                      "SMPTE subtitles must be MXF-wrapped")
        // CPL in the SMPTE namespace.
        let cplName = try XCTUnwrap(files.first { $0.hasSuffix("_CPL.xml") })
        let cpl = try String(contentsOf: result.packageURL.appendingPathComponent(cplName), encoding: .utf8)
        XCTAssertTrue(cpl.contains("smpte-ra.org/schemas/429-7"))
        XCTAssertTrue(cpl.contains(ov.composition.reels[0].picture!.uuid.uuidString.lowercased()))

        // The authored SMPTE VF re-imports through our own reader
        // (ASSETMAP.xml → CPL → MXF unwrap → 428-7 import).
        let reimported = try DCPPackageReader.read(packageURL: result.packageURL)
        XCTAssertEqual(reimported.composition.standard, .smpte)
        let sub = try XCTUnwrap(reimported.tracks.first?.subtitles.first)
        XCTAssertTrue(sub.plainText.contains("SMPTE"))
        XCTAssertEqual(sub.startTime.seconds, 8, accuracy: 0.05)
    }

    func testSilentAudioOV() throws {
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Silence 5.1")]),
        ]
        let request = DCPPackageWriter.Request(
            packageName: "SilentTest_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_SMPTE_OV",
            contentKind: "test",
            standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "SilentTest_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_SMPTE_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: track)])],
            frameRate: .fps24,
            silentAudioChannels: 6)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let silence = try XCTUnwrap(files.first { $0.hasSuffix("_audio.mxf") })
        // CPL carries the MainSound entry.
        let cplName = try XCTUnwrap(files.first { $0.hasSuffix("_CPL.xml") })
        let cpl = try String(contentsOf: result.packageURL.appendingPathComponent(cplName), encoding: .utf8)
        XCTAssertTrue(cpl.contains("<MainSound>"))
        // ffprobe agrees it's 6-channel 24-bit PCM.
        if let ffprobe = FFTool.ffprobe {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ffprobe)
            p.arguments = ["-v", "error", "-show_entries", "stream=codec_name,channels",
                           "-of", "csv=p=0", result.packageURL.appendingPathComponent(silence).path]
            let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
            try p.run()
            let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            p.waitUntilExit()
            XCTAssertTrue(text.contains("pcm_s24") && text.contains("6"), "got \(text)")
        }
    }

    /// The same package under Bv2.1: the silent track has to be as wide as the
    /// container every OTHER sound file in the package is widened to.
    ///
    /// It was not. `silentAudioChannels` came from the routing's soundfield
    /// group (6 for a 5.1 mix) while `soundChannelContainer` forced rewrapped
    /// assets to 16, so a package could ship a 6-channel silent reel beside
    /// 16-channel real ones — the exact too-narrow container easyDCP rejects
    /// as "Multi Channel Audio Labeling/Layout not conform to RDD-52",
    /// regardless of how the labels are written.
    func testSilentAudioIsWidenedToTheBv21Container() throws {
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Silence 5.1")]),
        ]
        var request = DCPPackageWriter.Request(
            packageName: "SilentBv21_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_SMPTE_OV",
            contentKind: "test",
            standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "SilentBv21_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_SMPTE_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: track)])],
            frameRate: .fps24,
            silentAudioChannels: 6)
        // What the planner sets for a Bv2.1 project.
        request.soundChannelContainer = 16
        request.mcaConfig = "51(L,R,C,LFE,Ls,Rs)"
        // Picture dimensions are required for the CompositionMetadataAsset to
        // be emitted at all (ST 429-16 needs MainPictureActiveArea), and that
        // is where MainSoundConfiguration lives.
        request.metadata = DCPPackageWriter.CompositionMetadata(
            fullContentTitle: "Silent Bv2.1",
            mainSoundConfig: "51/L,R,C,LFE,Ls,Rs",
            pictureWidth: 2048, pictureHeight: 858)

        let result = try DCPPackageWriter.write(request, into: outputDir)
        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let silence = try XCTUnwrap(files.first { $0.hasSuffix("_audio.mxf") })

        let layout = try XCTUnwrap(SMPTEMXFWriter.probePCM(
            result.packageURL.appendingPathComponent(silence)))
        XCTAssertEqual(layout.channelCount, 16,
                       "RDD 52 §10.3.1 Table 3 is a fixed 16-slot map; a 6-channel "
                         + "silent reel cannot conform however it is labelled")

        // And the CPL describes that same container, not a six-slot one.
        let cplName = try XCTUnwrap(files.first { $0.hasSuffix("_CPL.xml") })
        let cpl = try String(contentsOf: result.packageURL.appendingPathComponent(cplName),
                             encoding: .utf8)
        let configLine = cpl.split(separator: "\n").first { $0.contains("MainSoundConfiguration") } ?? "absent"
        XCTAssertTrue(cpl.contains("51/L,R,C,LFE,Ls,Rs,-,-,-,-,-,-,-,-,-,-"),
                      "MainSoundConfiguration must match the written container, got: \(configLine)")
    }

    /// Plain SMPTE 422 is untouched — no container is imposed, so the silent
    /// track stays exactly as wide as it was asked for.
    func testSilentAudioIsNotWidenedWithoutABv21Container() throws {
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(2, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "422")]),
        ]
        let request = DCPPackageWriter.Request(
            packageName: "Silent422_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_SMPTE_OV",
            contentKind: "test",
            standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "Silent422_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_SMPTE_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: track)])],
            frameRate: .fps24,
            silentAudioChannels: 6)

        let result = try DCPPackageWriter.write(request, into: outputDir)
        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let silence = try XCTUnwrap(files.first { $0.hasSuffix("_audio.mxf") })

        let layout = try XCTUnwrap(SMPTEMXFWriter.probePCM(
            result.packageURL.appendingPathComponent(silence)))
        XCTAssertEqual(layout.channelCount, 6)
    }
}

/// Rewrap mode: real 1 GB audio MXF rewrapped frame-by-frame into a fresh
/// container with a new UUID; package-level rewrap uses the new identities.
final class RewrapTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        registerAllFormats()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-rewrap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
    }

    func testRewrapSilenceMXF() throws {
        // Author a small PCM MXF, rewrap it, compare.
        let original = tempDir.appendingPathComponent("orig.mxf")
        try SMPTEMXFWriter.writeSilence(channels: 6, editRateNum: 24,
                                        durationFrames: 24, interOpLabels: false,
                                        assetUUID: UUID(),
                                        to: original)
        let newUUID = UUID()
        let rewrapped = tempDir.appendingPathComponent("rewrapped.mxf")
        var frames = 0
        try SMPTEMXFWriter.rewrap(source: original, to: rewrapped,
                                  newAssetUUID: newUUID, interOpLabels: false) { f, _ in
            frames = f; return true
        }
        XCTAssertEqual(frames, 24, "all frames must be rewritten")
        let a = try FileManager.default.attributesOfItem(atPath: original.path)[.size] as? Int ?? 0
        let b = try FileManager.default.attributesOfItem(atPath: rewrapped.path)[.size] as? Int ?? 0
        XCTAssertEqual(Double(b), Double(a), accuracy: Double(a) * 0.05,
                       "same essence → similar size")
        // Files differ (new UUIDs) but ffprobe agrees on the essence.
        XCTAssertNotEqual(try Data(contentsOf: original), try Data(contentsOf: rewrapped))
        if let ffprobe = FFTool.ffprobe {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ffprobe)
            p.arguments = ["-v", "error", "-show_entries", "stream=codec_name,channels",
                           "-of", "csv=p=0", rewrapped.path]
            let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
            try p.run()
            let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            p.waitUntilExit()
            XCTAssertTrue(text.contains("pcm_s24") && text.contains("6"), "got \(text)")
        }
    }

    func testRewrapRealDCPAudio() throws {
        let ovURL = PrivateFixtures.fixture("short-iop-ov")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: ovURL.path), "real OV absent")
        let ov = try DCPPackageReader.read(packageURL: ovURL)
        let soundPath = try XCTUnwrap(ov.composition.reels[0].sound?.filePath)

        let newUUID = UUID()
        let rewrapped = tempDir.appendingPathComponent("audio-rewrap.mxf")
        var lastTotal = 0
        try SMPTEMXFWriter.rewrap(source: URL(fileURLWithPath: soundPath), to: rewrapped,
                                  newAssetUUID: newUUID, interOpLabels: true) { _, total in
            lastTotal = total; return true
        }
        XCTAssertEqual(lastTotal, 29773, "must rewrap every frame of the real audio")
        let size = try FileManager.default.attributesOfItem(atPath: rewrapped.path)[.size] as? Int ?? 0
        XCTAssertGreaterThan(size, 1_000_000_000, "1 GB of essence must survive")
    }
}

/// Progressive HLS proxy against the real DCP: onPlayable must fire while
/// encoding is still running, and the finished playlist must close.
final class ProgressiveProxyTests: XCTestCase {
    func testProgressiveProxyBecomesPlayableEarly() throws {
        let ovURL = PrivateFixtures.fixture("short-iop-ov")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: ovURL.path), "real OV absent")
        try XCTSkipIf(FFTool.ffmpeg == nil, "ffmpeg absent")
        registerAllFormats()
        let result = try DCPPackageReader.read(packageURL: ovURL)
        defer { try? FileManager.default.removeItem(
            at: DCPMediaExtractor.cacheDirectory(for: result.composition)) }

        let extractor = DCPMediaExtractor()
        var playableAt: Double = -1
        var lastProgress = 0.0
        let playlist = try extractor.generateProgressiveProxy(composition: result.composition,
                                                              limitSeconds: 20) { url in
            // Fired mid-encode: progress must be well below completion.
            playableAt = lastProgress
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        } progress: { lastProgress = $0 }

        XCTAssertGreaterThanOrEqual(playableAt, 0, "onPlayable must fire")
        XCTAssertLessThan(playableAt, 0.9, "playback must start before encoding finishes")
        let text = try String(contentsOf: playlist, encoding: .utf8)
        XCTAssertTrue(text.contains("#EXT-X-ENDLIST"), "finished playlist must be closed")
        XCTAssertTrue(text.contains(".m4s"), "fMP4 segments expected")
        XCTAssertNotNil(DCPMediaExtractor.cachedProgressiveProxyURL(for: result.composition))
    }
}

/// Package-level rewrap regression: the panel bug shipped Copy regardless of
/// the picker. Rewrap must produce NEW files with NEW UUID names, and the
/// CPL must reference the new identities — not the source's.
final class PackageRewrapTests: XCTestCase {
    func testRewrapModeProducesNewAssetIdentities() throws {
        let ovURL = PrivateFixtures.fixture("short-iop-ov")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: ovURL.path), "real OV absent")
        registerAllFormats()
        var ov = try DCPPackageReader.read(packageURL: ovURL)
        // Sound-only composition: rewrapping 1 GB audio is seconds; the
        // 16 GB picture path is covered by the bridge-level JP2K code path.
        ov.composition.reels[0].picture = nil
        let sourceSoundUUID = try XCTUnwrap(ov.composition.reels[0].sound?.uuid)
        let sourceSoundName = URL(fileURLWithPath:
            try XCTUnwrap(ov.composition.reels[0].sound?.filePath)).lastPathComponent

        let outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-pkgrewrap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outputDir) }

        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                                    endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                                    textBlocks: [TextBlock(plainText: "Rewrap")])]
        let reels = ReelMapper.splitIntoReels(track: track,
            reelDurations: ov.composition.reels.map(\.durationEditUnits),
            editRate: ov.composition.editRate)
        let request = DCPPackageWriter.Request(
            packageName: "RewrapTest_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_IOP_OV",
            contentKind: "test",
            standard: .interop,
            sourceComposition: ov.composition,
            mediaMode: .rewrap,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "RewrapTest_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_IOP_OV",
                reels: reels)],
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        // New naming, not the source's filename.
        let audioFile = try XCTUnwrap(files.first { $0.hasSuffix("_audio.mxf") })
        XCTAssertNotEqual(audioFile, sourceSoundName, "rewrap must not keep the source filename")
        // The CPL references a NEW UUID, not the source's.
        let cplName = try XCTUnwrap(files.first { $0.hasSuffix("_CPL.xml") })
        let cpl = try String(contentsOf: result.packageURL.appendingPathComponent(cplName), encoding: .utf8)
        XCTAssertFalse(cpl.contains("<Id>urn:uuid:\(sourceSoundUUID.uuidString.lowercased())</Id>"),
                       "rewrap must mint a new asset identity")
        XCTAssertTrue(cpl.contains(String(audioFile.prefix(36))),
                      "CPL must reference the rewrapped asset UUID")
        // Bytes differ from the source (new container metadata), size close.
        let newSize = try FileManager.default.attributesOfItem(
            atPath: result.packageURL.appendingPathComponent(audioFile).path)[.size] as? Int ?? 0
        XCTAssertGreaterThan(newSize, 1_000_000_000)
    }
}

/// EasyDCP Creator schema findings (2026-07-26): SMPTE 429-9 AssetMap puts
/// Creator BEFORE VolumeCount, and ContentVersion Id must be a real URN.
final class EasyDCPComplianceTests: XCTestCase {
    func testSMPTEAssetMapOrderAndContentVersion() throws {
        registerAllFormats()
        let outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-easydcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outputDir) }

        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                                    endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                                    textBlocks: [TextBlock(plainText: "Conformité")])]
        let request = DCPPackageWriter.Request(
            packageName: "Compliance_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_SMPTE_OV",
            contentKind: "test", standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "Compliance_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_SMPTE_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: track)])],
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        let am = try String(contentsOf: result.packageURL.appendingPathComponent("ASSETMAP.xml"),
                            encoding: .utf8)
        let creatorPos = try XCTUnwrap(am.range(of: "<Creator>")).lowerBound
        let volumePos = try XCTUnwrap(am.range(of: "<VolumeCount>")).lowerBound
        XCTAssertLessThan(creatorPos, volumePos, "429-9: Creator precedes VolumeCount")

        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let cplName = try XCTUnwrap(files.first { $0.hasSuffix("_CPL.xml") })
        let cpl = try String(contentsOf: result.packageURL.appendingPathComponent(cplName),
                             encoding: .utf8)
        XCTAssertFalse(cpl.contains("urn:uri:"), "ContentVersion Id must be a standard URN")
        // ContentVersion block carries a urn:uuid Id.
        let cv = try XCTUnwrap(cpl.range(of: "<ContentVersion>"))
        let cvEnd = try XCTUnwrap(cpl.range(of: "</ContentVersion>"))
        XCTAssertTrue(cpl[cv.upperBound..<cvEnd.lowerBound].contains("urn:uuid:"))

        // InterOp keeps the historical order (Creator after Issuer).
        let iopRequest = DCPPackageWriter.Request(
            packageName: "Compliance_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_IOP_OV",
            contentKind: "test", standard: .interop,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "Compliance_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_IOP_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: track)])],
            frameRate: .fps24)
        let iop = try DCPPackageWriter.write(iopRequest, into: outputDir)
        let iopAM = try String(contentsOf: iop.packageURL.appendingPathComponent("ASSETMAP"),
                               encoding: .utf8)
        let iopVolume = try XCTUnwrap(iopAM.range(of: "<VolumeCount>")).lowerBound
        let iopCreator = try XCTUnwrap(iopAM.range(of: "<Creator>")).lowerBound
        XCTAssertLessThan(iopVolume, iopCreator, "InterOp keeps VolumeCount before Creator")
    }
}

/// SMPTE 429-16 CompositionMetadataAsset (EasyDCP "Composition doesn't
/// contain metadata" warning, code 14).
final class CompositionMetadataTests: XCTestCase {
    func testSMPTECPLCarriesMetadataAsset() throws {
        registerAllFormats()
        let outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-meta-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outputDir) }

        // A VF-style source with a picture (so stored/active area appear).
        var ov = DCPComposition(standard: .smpte, title: "AQuietSea",
                                editRateNum: 24, editRateDen: 1)
        var pic = DCPAssetRef(kind: .picture, editRateNum: 24, intrinsicDuration: 29773, duration: 29773)
        pic.aspectRaw = "2048 858"
        var snd = DCPAssetRef(kind: .sound, editRateNum: 24, intrinsicDuration: 29773, duration: 29773)
        ov.reels = [DCPReel(picture: pic, sound: snd)]

        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                                    endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                                    textBlocks: [TextBlock(plainText: "Métadonnées")])]
        let reels = ReelMapper.splitIntoReels(track: track,
            reelDurations: ov.reels.map(\.durationEditUnits), editRate: 24)

        let meta = DCPPackageWriter.CompositionMetadata(
            fullContentTitle: "AQuietSea", releaseTerritory: "BE",
            facility: "Cobalt Films",
            mainSoundConfig: DCPPackageWriter.CompositionMetadata.soundConfig(channels: 6),
            pictureWidth: 2048, pictureHeight: 858)
        let request = DCPPackageWriter.Request(
            packageName: "Meta_SHR_S-239_FR-FR_BE_51_2K_ALS_20260726_CBT_SMPTE_VF",
            contentKind: "short", standard: .smpte, sourceComposition: ov, mediaMode: .reference,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "Meta_SHR_S-239_FR-FR_BE_51_2K_ALS_20260726_CBT_SMPTE_VF", reels: reels)],
            frameRate: .fps24, metadata: meta)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let cplName = try XCTUnwrap(files.first { $0.hasSuffix("_CPL.xml") })
        let cpl = try String(contentsOf: result.packageURL.appendingPathComponent(cplName), encoding: .utf8)
        XCTAssertTrue(cpl.contains("CompositionMetadataAsset"))
        XCTAssertTrue(cpl.contains("429-16/2014/CPL-Metadata"))
        XCTAssertTrue(cpl.contains("<meta:FullContentTitleText>AQuietSea</meta:FullContentTitleText>"))
        XCTAssertTrue(cpl.contains("<meta:ReleaseTerritory>BE</meta:ReleaseTerritory>"))
        XCTAssertTrue(cpl.contains("<meta:Facility>Cobalt Films</meta:Facility>"))
        XCTAssertTrue(cpl.contains("<meta:VersionNumber status=\"final\">1</meta:VersionNumber>"),
                      "EasyDCP code 16: VersionNumber needs a status attribute")
        XCTAssertTrue(cpl.contains("<meta:Distributor>"),
                      "EasyDCP code 16: Distributor must be set (falls back to facility)")
        XCTAssertTrue(cpl.contains("51/L,R,C,LFE,Ls,Rs"))
        XCTAssertTrue(cpl.contains("<meta:Width>2048</meta:Width>"))
        XCTAssertTrue(cpl.contains("<meta:MainSubtitleLanguageList>fr</meta:MainSubtitleLanguageList>"))
        // Well-formed XML (parses).
        XCTAssertNoThrow(try XMLDocument(data: Data(cpl.utf8), options: []))
        // Our reader still handles the CPL (metadata asset ignored gracefully).
        let reimport = try DCPPackageReader.parseCPL(try XMLDocument(data: Data(cpl.utf8), options: []))
        XCTAssertEqual(reimport.reels.count, 1)

        // InterOp must NOT carry the metadata asset.
        let iopRequest = DCPPackageWriter.Request(
            packageName: "Meta_IOP", contentKind: "short", standard: .interop,
            sourceComposition: ov, mediaMode: .reference,
            versions: [DCPPackageWriter.SubtitleVersion(cplName: "Meta_IOP", reels: reels)],
            frameRate: .fps24, metadata: meta)
        let iop = try DCPPackageWriter.write(iopRequest, into: outputDir)
        let iopFiles = try FileManager.default.contentsOfDirectory(atPath: iop.packageURL.path)
        let iopCPL = try String(contentsOf: iop.packageURL.appendingPathComponent(
            iopFiles.first { $0.hasSuffix("_CPL.xml") }!), encoding: .utf8)
        XCTAssertFalse(iopCPL.contains("CompositionMetadataAsset"))
    }
}

/// The CompositionMetadataAsset's own Id across an in-place update: read from
/// the CPL, handed back to the writer, written unchanged. It was minted anew
/// on every update, so a package corrected twice described three assets.
final class CompositionMetadataAssetIdTests: XCTestCase {
    private func request(assetID: String?) -> (DCPPackageWriter.Request, DCPComposition) {
        var composition = DCPComposition(standard: .smpte, title: "Film",
                                         editRateNum: 24, editRateDen: 1)
        var picture = DCPAssetRef(kind: .picture, editRateNum: 24,
                                  intrinsicDuration: 240, duration: 240)
        picture.aspectRaw = "1998 1080"
        composition.reels = [DCPReel(picture: picture,
                                     sound: DCPAssetRef(kind: .sound, editRateNum: 24,
                                                        intrinsicDuration: 240, duration: 240))]
        var request = DCPPackageWriter.Request(
            packageName: "Film", contentKind: "feature", standard: .smpte,
            sourceComposition: composition, mediaMode: .reference, versions: [],
            frameRate: .fps24,
            metadata: DCPPackageWriter.CompositionMetadata(
                fullContentTitle: "Film", pictureWidth: 1998, pictureHeight: 1080))
        request.compositionMetadataAssetID = assetID
        return (request, composition)
    }

    private func cpl(_ request: DCPPackageWriter.Request, _ composition: DCPComposition) -> String {
        DCPPackageWriter.buildCPL(request: request, cplName: "Film", cplUUID: composition.uuid,
                                  subtitleRefs: [nil], firstReelDuration: 240,
                                  reelUUIDs: composition.reels.map(\.uuid))
    }

    private func assetID(in xml: String) throws -> String? {
        try DCPPackageReader.parseCPL(XMLDocument(data: Data(xml.utf8), options: []))
            .metadata.compositionMetadataAssetId
    }

    /// Write, read, write again with what was read, read again: one Id
    /// throughout, however many times the CPL is rewritten.
    func testAnUpdateWritesBackTheIdItRead() throws {
        let original = "urn:uuid:5a1e0c7d-1111-4222-8333-444455556666"
        let (first, composition) = request(assetID: original)
        let firstXML = cpl(first, composition)
        XCTAssertTrue(firstXML.contains("<Id>\(original)</Id>"), firstXML)
        let read = try XCTUnwrap(try assetID(in: firstXML))
        XCTAssertEqual(read, original)

        var second = first
        second.compositionMetadataAssetID = read
        let secondXML = cpl(second, composition)
        XCTAssertEqual(try assetID(in: secondXML), original)
        // Exactly one asset, and so exactly one such Id.
        XCTAssertEqual(secondXML.components(separatedBy: original).count, 2)
    }

    /// A new composition has no Id to keep, so one is minted — a valid
    /// urn:uuid, and a different one each time. Blank counts as none.
    func testANewCompositionStillMintsOne() throws {
        let (fresh, composition) = request(assetID: nil)
        let a = try XCTUnwrap(try assetID(in: cpl(fresh, composition)))
        let b = try XCTUnwrap(try assetID(in: cpl(fresh, composition)))
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(a.hasPrefix("urn:uuid:"))
        XCTAssertNotNil(UUID(uuidString: String(a.dropFirst("urn:uuid:".count))))

        let (blank, _) = request(assetID: "  ")
        let c = try XCTUnwrap(try assetID(in: cpl(blank, composition)))
        XCTAssertNotNil(UUID(uuidString: String(c.dropFirst("urn:uuid:".count))))
    }
}

/// Phase 5b-ii: essence encryption + the content-key failsafe.
final class DCPEncryptionTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        registerAllFormats()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-enc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Keystore rows go to a keystore inside the temp folder, never the
        // operator's Application Support.
        DCPKeyBundle.keystoreDirectoryOverride = dir.appendingPathComponent("DCPKeys")
    }
    override func tearDown() {
        // Clean any keystore rows this test wrote.
        for b in DCPKeyBundle.allStored() where b.packageName.hasPrefix("Enc_") {
            for url in DCPKeyBundle.storedFiles(forPackage: b.packageName) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        DCPKeyBundle.keystoreDirectoryOverride = nil
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func signer() -> DCPSigner {
        var err = [CChar](repeating: 0, count: 512)
        _ = dir.path.withCString { d in "AlphaSub".withCString { o in
            asdcpb_generate_signer_chain(d, o, &err, 512) } }
        return DCPSigner(
            rootCert: dir.appendingPathComponent("root.pem"),
            interCert: dir.appendingPathComponent("intermediate.pem"),
            leafCert: dir.appendingPathComponent("leaf.pem"),
            leafKey: dir.appendingPathComponent("leaf.key"))
    }

    /// Rewrap + encrypt: the picture/sound essence must be AES-encrypted too,
    /// the CPL carries KeyId + Hash on the media, and the key bundle records
    /// the proper 430-1 key types (MDIK/MDAK/MDSK).
    func testRewrapEncryptsMediaEssence() throws {
        // Small synthetic "source DCP": 1 s of 5.1 silence as the sound asset.
        let srcURL = dir.appendingPathComponent("source_audio.mxf")
        try SMPTEMXFWriter.writeSilence(channels: 6, editRateNum: 24, durationFrames: 24,
                                        interOpLabels: false, assetUUID: UUID(), to: srcURL)
        var snd = DCPAssetRef(kind: .sound, editRateNum: 24,
                              intrinsicDuration: 24, duration: 24)
        snd.filePath = srcURL.path
        snd.packagePath = srcURL.lastPathComponent
        var ov = DCPComposition(standard: .smpte, title: "EncRewrap",
                                editRateNum: 24, editRateDen: 1)
        ov.reels = [DCPReel(sound: snd)]

        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [Subtitle(startTime: Timecode.fromSeconds(0.2, frameRate: .fps24),
                                    endTime: Timecode.fromSeconds(0.8, frameRate: .fps24),
                                    textBlocks: [TextBlock(plainText: "Enc rewrap")])]
        let request = DCPPackageWriter.Request(
            packageName: "Enc_Rewrap_SMPTE_OV",
            contentKind: "test", standard: .smpte,
            sourceComposition: ov,
            mediaMode: .rewrap,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "Enc_Rewrap_SMPTE_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: track)])],
            frameRate: .fps24, signer: signer(), encrypt: true)
        let result = try DCPPackageWriter.write(request, into: dir)

        // Two content keys: the rewrapped audio (MDAK) + the subtitle (MDSK).
        XCTAssertEqual(result.contentKeys.count, 2)

        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        // The rewrapped audio must be ciphertext. Plain silence essence is
        // overwhelmingly zero bytes; AES output is uniformly distributed. MXF
        // headers/footers contain legitimate zero fill, so compare the overall
        // zero-byte fraction rather than looking for runs.
        let audioFile = try XCTUnwrap(files.first { $0.hasSuffix("_audio.mxf") })
        let audioData = try Data(contentsOf: result.packageURL.appendingPathComponent(audioFile))
        let zeroCount = audioData.reduce(into: 0) { if $1 == 0 { $0 += 1 } }
        let zeroFraction = Double(zeroCount) / Double(audioData.count)
        XCTAssertLessThan(zeroFraction, 0.5,
            "rewrapped audio is \(Int(zeroFraction * 100))% zero bytes — silence not encrypted")

        // CPL: MainSound carries KeyId + Hash.
        let cplName = try XCTUnwrap(files.first { $0.hasSuffix("_CPL.xml") })
        let cpl = try String(contentsOf: result.packageURL.appendingPathComponent(cplName), encoding: .utf8)
        let soundBlock = try XCTUnwrap(
            cpl.range(of: "<MainSound>").map { String(cpl[$0.lowerBound...]) })
        XCTAssertTrue(soundBlock.prefix(2000).contains("<KeyId>"),
                      "encrypted MainSound needs KeyId in the CPL")
        XCTAssertTrue(soundBlock.prefix(2000).contains("<Hash>"),
                      "encrypted MainSound needs Hash in the CPL")

        // Key bundle records proper 430-1 key types.
        let bundleURL = result.packageURL.deletingLastPathComponent()
            .appendingPathComponent(DCPKeyBundle.digestFilename(for: request.packageName))
        let bundle = try DCPKeyBundle.loadAny(from: bundleURL)
        let types = Set(bundle.keys.map(\.keyType))
        XCTAssertEqual(types, ["MDAK", "MDSK"], "audio→MDAK, subtitle→MDSK")
        // Cleanup keystore row.
        for url in DCPKeyBundle.storedFiles(forPackage: request.packageName) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Copy mode + encryption is contradictory (media would stay plaintext) —
    /// the writer must refuse it.
    func testEncryptWithoutRewrapIsRefused() throws {
        var snd = DCPAssetRef(kind: .sound, editRateNum: 24,
                              intrinsicDuration: 24, duration: 24)
        snd.filePath = "/nonexistent.mxf"
        var ov = DCPComposition(standard: .smpte, title: "EncCopy",
                                editRateNum: 24, editRateDen: 1)
        ov.reels = [DCPReel(sound: snd)]
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [Subtitle(startTime: Timecode.fromSeconds(0.2, frameRate: .fps24),
                                    endTime: Timecode.fromSeconds(0.8, frameRate: .fps24),
                                    textBlocks: [TextBlock(plainText: "x")])]
        let request = DCPPackageWriter.Request(
            packageName: "Enc_Copy_Refused",
            contentKind: "test", standard: .smpte,
            sourceComposition: ov,
            mediaMode: .copy,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "Enc_Copy_Refused",
                reels: [DCPPackageWriter.ReelSubtitles(track: track)])],
            frameRate: .fps24, signer: signer(), encrypt: true)
        XCTAssertThrowsError(try DCPPackageWriter.write(request, into: dir)) { error in
            guard case DCPPackageWriter.WriteError.encryptionRequiresRewrap = error else {
                return XCTFail("expected encryptionRequiresRewrap, got \(error)")
            }
        }
    }

    func testEncryptedSubtitleMXFIsCiphertextAndKeyRecorded() throws {
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                                    endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                                    textBlocks: [TextBlock(plainText: "Chiffré secret marqueur")])]
        let request = DCPPackageWriter.Request(
            packageName: "Enc_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_SMPTE_OV",
            contentKind: "test", standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "Enc_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_SMPTE_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: track)])],
            frameRate: .fps24, signer: signer(), encrypt: true)
        let result = try DCPPackageWriter.write(request, into: dir)

        // A content key was produced and recorded.
        XCTAssertEqual(result.contentKeys.count, 1)
        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let subMXF = try XCTUnwrap(files.first { $0.hasSuffix("_sub.mxf") })
        let mxfData = try Data(contentsOf: result.packageURL.appendingPathComponent(subMXF))
        // The plaintext marker must NOT appear in an encrypted MXF.
        let marker = Data("Chiffré secret marqueur".utf8)
        XCTAssertNil(mxfData.range(of: marker), "encrypted MXF still contains plaintext")

        // The CPL carries the KeyId for the encrypted subtitle.
        let cplName = try XCTUnwrap(files.first { $0.hasSuffix("_CPL.xml") })
        let cpl = try String(contentsOf: result.packageURL.appendingPathComponent(cplName), encoding: .utf8)
        XCTAssertTrue(cpl.contains("<KeyId>urn:uuid:"), "CPL must carry KeyId for encrypted asset")

        // The key bundle exists next to the package AND in the keystore, and
        // reloads with the same key material (the failsafe).
        let sibling = result.packageURL.deletingLastPathComponent()
            .appendingPathComponent(DCPKeyBundle.digestFilename(for: request.packageName))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sibling.path))
        let bundle = try DCPKeyBundle.loadAny(from: sibling)
        XCTAssertEqual(bundle.keys.count, 1)
        XCTAssertEqual(bundle.keys[0].keyHex, result.contentKeys[0].keyHex)
        // 430-1 key type for subtitle essence is MDSK.
        XCTAssertTrue(bundle.keys[0].keyType == "MDSK")
        XCTAssertTrue(bundle.keys[0].cplID.hasPrefix("urn:uuid:"))
        XCTAssertTrue(bundle.keys[0].assetID.hasPrefix("urn:uuid:"))
        // Stored copy present.
        XCTAssertTrue(DCPKeyBundle.allStored().contains { $0.packageName == request.packageName })
    }

    func testPlaintextExportHasNoKeyBundle() throws {
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                                    endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                                    textBlocks: [TextBlock(plainText: "Clair")])]
        let request = DCPPackageWriter.Request(
            packageName: "Plain_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_SMPTE_OV",
            contentKind: "test", standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "Plain_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_SMPTE_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: track)])],
            frameRate: .fps24, signer: signer(), encrypt: false)
        let result = try DCPPackageWriter.write(request, into: dir)
        XCTAssertTrue(result.contentKeys.isEmpty)
        let sibling = result.packageURL.deletingLastPathComponent()
            .appendingPathComponent(DCPKeyBundle.digestFilename(for: request.packageName))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sibling.path))
        let cplName = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
            .first { $0.hasSuffix("_CPL.xml") }!
        let cpl = try String(contentsOf: result.packageURL.appendingPathComponent(cplName), encoding: .utf8)
        XCTAssertFalse(cpl.contains("<KeyId>"))
    }
}

extension SMPTEMXFTests {
    func testDumpRealSubMXF() throws {
        let sub = PrivateFixtures.fixture("short-smpte-export-subtitle.mxf").path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sub))
        var buf = [CChar](repeating: 0, count: 4_000_000)
        var err = [CChar](repeating: 0, count: 512)
        let st = sub.withCString { asdcpb_read_timed_text($0, &buf, 4_000_000, &err, 512) }
        print("READ status=\(st) err=\(String(cString: err))")
        if st == 0 { print("XML>>>\n\(String(cString: buf).prefix(2500))\n<<<XML") }
        var ns = [CChar](repeating: 0, count: 512)
        _ = sub.withCString { asdcpb_read_timed_text_namespace($0, &ns, 512, &err, 512) }
        print("NAMESPACE: \(String(cString: ns))")
    }
}
