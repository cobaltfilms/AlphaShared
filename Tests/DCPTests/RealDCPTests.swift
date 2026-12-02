import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite
import AlphaSubDCPNaming

/// End-to-end checks against a REAL DCP (a Resolve-made SMPTE OV, private
/// fixture `short-smpte-ov` in ALPHASHARED_FIXTURES). Skipped cleanly anywhere
/// the package is absent, so CI and other Macs are unaffected.
final class RealDCPTests: XCTestCase {

    private let dcpURL = PrivateFixtures.fixture("short-smpte-ov")

    override func setUpWithError() throws {
        registerAllFormats()
        try XCTSkipIf(!FileManager.default.fileExists(atPath: dcpURL.path),
                      "real DCP not present on this machine")
        try XCTSkipIf(FFTool.ffmpeg == nil, "ffmpeg not installed")
    }

    func testImportRealResolveOV() throws {
        let result = try DCPPackageReader.read(packageURL: dcpURL)
        XCTAssertEqual(result.composition.standard, .smpte)
        XCTAssertEqual(result.composition.reels.count, 1)
        XCTAssertEqual(result.composition.editRate, 24, accuracy: 0.01)
        XCTAssertEqual(result.composition.reels[0].durationEditUnits, 29773)
        // Resolve OV ships no subtitle track — import must succeed anyway.
        XCTAssertTrue(result.tracks.isEmpty)
        XCTAssertNotNil(result.composition.reels[0].picture?.filePath)
        XCTAssertNotNil(result.composition.reels[0].sound?.filePath)
        // The ISDCF title field leads the CPL's title.
        XCTAssertFalse(Self.filmTitle(of: result.composition).isEmpty)
    }

    /// The first field of the composition's ISDCF title: the film's own name.
    static func filmTitle(of composition: DCPComposition) -> String {
        String(composition.title.prefix { $0 != "_" })
    }

    func testImportRealResolveOVMetadata() throws {
        let result = try DCPPackageReader.read(packageURL: dcpURL)
        let meta = result.composition.metadata
        // Resolve emits a 429-7 ContentVersion…
        XCTAssertTrue(meta.contentVersionId?.hasPrefix("urn:uuid:") ?? false)
        XCTAssertEqual(meta.contentVersionId?.count, 45)
        let film = Self.filmTitle(of: result.composition)
        XCTAssertTrue(meta.contentVersionLabelText?.contains(film) ?? false,
                      "the label names the film")
        // …and an explicit-but-empty RatingList (present, zero entries).
        XCTAssertEqual(meta.ratings, [])
        // No ST 429-16 CompositionMetadataAsset — every field stays nil, not
        // defaulted (RDD 52 §8.6.1 omission semantics).
        XCTAssertNil(meta.releaseTerritory)
        XCTAssertNil(meta.chain)
        XCTAssertNil(meta.distributor)
        XCTAssertNil(meta.facility)
        XCTAssertNil(meta.luminanceValue)
        XCTAssertNil(meta.luminanceUnits)
        XCTAssertNil(meta.mainSoundConfiguration)
        XCTAssertNil(meta.mainSoundSampleRateHz)
        XCTAssertNil(meta.mainPictureStoredWidth)
        XCTAssertNil(meta.mainPictureStoredHeight)
        XCTAssertNil(meta.mainPictureActiveWidth)
        XCTAssertNil(meta.mainPictureActiveHeight)
        XCTAssertNil(meta.mainPictureActiveAspectRatio)
        XCTAssertNil(meta.versionNumber)
        XCTAssertNil(meta.mainSubtitleLanguageList)
        XCTAssertFalse(meta.declaresBv21)
    }

    func testExtractRealAudio() throws {
        let result = try DCPPackageReader.read(packageURL: dcpURL)
        let extractor = DCPMediaExtractor()
        let wav = try extractor.extractAudio(composition: result.composition)
        defer { try? FileManager.default.removeItem(
            at: DCPMediaExtractor.cacheDirectory(for: result.composition)) }

        let size = try FileManager.default.attributesOfItem(atPath: wav.path)[.size] as? Int ?? 0
        // 29773 frames / 24 fps ≈ 1240 s × 48000 Hz × 2 ch × 2 B ≈ 238 MB.
        let expected = 29773.0 / 24.0 * 48_000 * 2 * 2
        XCTAssertEqual(Double(size), expected, accuracy: expected * 0.02,
                       "WAV size should match the DCP duration")
        let header = try FileHandle(forReadingFrom: wav).read(upToCount: 12)
        XCTAssertEqual(header?.prefix(4), Data("RIFF".utf8))
    }

    func testGenerateShortRealProxy() throws {
        let result = try DCPPackageReader.read(packageURL: dcpURL)
        let extractor = DCPMediaExtractor()
        var lastProgress = 0.0
        let proxy = try extractor.generateProxy(composition: result.composition,
                                                limitSeconds: 5) { lastProgress = $0 }
        defer { try? FileManager.default.removeItem(
            at: DCPMediaExtractor.cacheDirectory(for: result.composition)) }

        XCTAssertEqual(lastProgress, 1)
        let size = try FileManager.default.attributesOfItem(atPath: proxy.path)[.size] as? Int ?? 0
        XCTAssertGreaterThan(size, 100_000, "5 s proxy should be a real video file")
    }
}

/// Full authoring loop against the real InterOp OV: import → author a
/// French VF with per-reel subtitles → verify structure + re-import.
final class RealInterOpVFTests: XCTestCase {

    private let ovURL = PrivateFixtures.fixture("short-iop-ov")
    private var outputDir: URL!

    override func setUpWithError() throws {
        registerAllFormats()
        try XCTSkipIf(!FileManager.default.fileExists(atPath: ovURL.path),
                      "real InterOp OV not present on this machine")
        outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-realvf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let outputDir { try? FileManager.default.removeItem(at: outputDir) }
    }

    func testAuthorFrenchVFAgainstRealOV() throws {
        // 1. Import the OV.
        let ov = try DCPPackageReader.read(packageURL: ovURL)
        XCTAssertEqual(ov.composition.standard, .interop)
        XCTAssertEqual(ov.composition.reels.count, 1)

        // 2. French subtitles on the composition timeline.
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            Subtitle(startTime: Timecode.fromSeconds(10, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(13, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Une mer tranquille")]),
            Subtitle(startTime: Timecode.fromSeconds(60, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(63.5, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Deuxième réplique")]),
        ]

        // 3. Author the VF.
        let reels = ReelMapper.splitIntoReels(
            track: track,
            reelDurations: ov.composition.reels.map(\.durationEditUnits),
            editRate: ov.composition.editRate)
        var name = ISDCFNameBuilder(title: "AQuietSea")
        name.contentType = "SHR"; name.aspect = "S"
        name.audioLanguage = "EN"; name.subtitleLanguage = "FR"
        name.territory = "BE"; name.standard = .interop; name.packageType = "VF"
        let request = DCPPackageWriter.Request(
            packageName: name.build(), contentKind: "short",
            sourceComposition: ov.composition, reels: reels, frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        // 4. Verify: CPL references the OV picture/sound without shipping them.
        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let cplName = try XCTUnwrap(files.first { $0.hasSuffix("_CPL.xml") })
        let cpl = try String(contentsOf: result.packageURL.appendingPathComponent(cplName), encoding: .utf8)
        let picUUID = try XCTUnwrap(ov.composition.reels[0].picture?.uuid.uuidString.lowercased())
        XCTAssertTrue(cpl.contains(picUUID), "VF CPL must reference the OV picture")
        XCTAssertTrue(cpl.contains("<ScreenAspectRatio>"), "picture entry keeps aspect")
        let shipped = try DCPPackageReader.parseAssetMap(root: result.packageURL)
        XCTAssertNil(shipped[ov.composition.reels[0].picture!.uuid],
                     "OV picture must not ship in the VF")

        // 5. The VF's own subtitle asset re-imports with correct timing.
        let reimported = try DCPPackageReader.read(packageURL: result.packageURL)
        let subs = try XCTUnwrap(reimported.tracks.first?.subtitles)
        XCTAssertEqual(subs.count, 2)
        XCTAssertEqual(subs[0].startTime.seconds, 10, accuracy: 0.05)
        XCTAssertTrue(subs[0].plainText.contains("tranquille"))
    }
}

/// Copy-mode OV against the real InterOp package: the new DCP must contain
/// the source picture/sound MXFs (APFS-cloned) with hashes reused from the
/// source PKL, plus the subtitle assets.
final class RealCopyModeOVTests: XCTestCase {

    private let ovURL = PrivateFixtures.fixture("short-iop-ov")
    private var outputDir: URL!

    override func setUpWithError() throws {
        registerAllFormats()
        try XCTSkipIf(!FileManager.default.fileExists(atPath: ovURL.path), "OV absent")
        // A temporary folder on the source's volume, so copyItem is an instant
        // APFS clone.
        outputDir = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask,
            appropriateFor: ovURL.resolvingSymlinksInPath(), create: true)
    }

    override func tearDown() {
        if let outputDir { try? FileManager.default.removeItem(at: outputDir) }
    }

    func testCopyModeOVIncludesMedia() throws {
        let ov = try DCPPackageReader.read(packageURL: ovURL)
        // Source PKL hashes must be captured at import.
        let sourcePicHash = try XCTUnwrap(ov.composition.reels[0].picture?.hashB64)

        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            Subtitle(startTime: Timecode.fromSeconds(5, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(8, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "OV copie")]),
        ]
        let reels = ReelMapper.splitIntoReels(track: track,
            reelDurations: ov.composition.reels.map(\.durationEditUnits),
            editRate: ov.composition.editRate)
        var name = ISDCFNameBuilder(title: "AQuietSea")
        name.contentType = "SHR"; name.aspect = "S"; name.aspectRatio = "239"
        name.audioLanguage = "EN"; name.subtitleLanguage = "FR"
        name.territory = "BE"; name.standard = .interop; name.packageType = "OV"
        let request = DCPPackageWriter.Request(
            packageName: name.build(), contentKind: "short",
            sourceComposition: ov.composition, mediaMode: .copy,
            reels: reels, frameRate: .fps24)
        let start = Date()
        let result = try DCPPackageWriter.write(request, into: outputDir)
        let elapsed = Date().timeIntervalSince(start)

        // 17 GB "copied": must be an APFS clone, i.e. seconds not minutes.
        XCTAssertLessThan(elapsed, 30, "copy-mode write took \(elapsed)s — clone not effective?")

        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        XCTAssertTrue(files.contains { $0.hasPrefix("VIDEO_") }, "picture MXF must ship")
        XCTAssertTrue(files.contains { $0.hasPrefix("AUDIO_") }, "sound MXF must ship")

        // PKL lists the media with the SOURCE's hashes (no re-hash).
        let pklName = try XCTUnwrap(files.first { $0.hasSuffix("_PKL.xml") })
        let pkl = try String(contentsOf: result.packageURL.appendingPathComponent(pklName), encoding: .utf8)
        XCTAssertTrue(pkl.contains(sourcePicHash), "PKL must reuse the source picture hash")
        // CPL carries Hash for the copied media.
        let cplName = try XCTUnwrap(files.first { $0.hasSuffix("_CPL.xml") })
        let cpl = try String(contentsOf: result.packageURL.appendingPathComponent(cplName), encoding: .utf8)
        XCTAssertTrue(cpl.contains(sourcePicHash), "CPL picture entry must carry Hash")
        // The name uses the S-239 aspect form.
        XCTAssertTrue(result.packageURL.lastPathComponent.contains("_S-239_"))

        // And the copied OV re-imports as a complete package.
        let reimported = try DCPPackageReader.read(packageURL: result.packageURL)
        XCTAssertNotNil(reimported.composition.reels[0].picture?.filePath)
        XCTAssertEqual(reimported.tracks.first?.subtitles.count, 1)
    }
}

/// InterOp OV metadata: the 429-7 ContentVersion parses, the (much smaller)
/// InterOp set leaves every ST 429-16 field nil.
final class RealInterOpMetadataTests: XCTestCase {

    private let ovURL = PrivateFixtures.fixture("short-iop-ov")

    override func setUpWithError() throws {
        registerAllFormats()
        try XCTSkipIf(!FileManager.default.fileExists(atPath: ovURL.path),
                      "real InterOp OV not present on this machine")
    }

    func testImportRealInterOpOVMetadata() throws {
        let result = try DCPPackageReader.read(packageURL: ovURL)
        XCTAssertEqual(result.composition.standard, .interop)
        let meta = result.composition.metadata
        XCTAssertTrue(meta.contentVersionId?.hasPrefix("urn:uuid:") ?? false)
        XCTAssertEqual(meta.contentVersionId?.count, 45)
        let film = RealDCPTests.filmTitle(of: result.composition)
        XCTAssertTrue(meta.contentVersionLabelText?.contains(film) ?? false,
                      "the label names the film")
        XCTAssertEqual(meta.ratings, [])
        XCTAssertNil(meta.mainSoundConfiguration)
        XCTAssertNil(meta.mainPictureStoredWidth)
        XCTAssertFalse(meta.declaresBv21)
    }
}

/// ST 429-16 CompositionMetadataAsset / ContentVersion / RatingList / Bv2.1
/// parsing. No real package in this repo ships a CompositionMetadataAsset, so
/// these run against inline CPL fixtures via the reader's `parseCPL`.
final class CPLCompositionMetadataParsingTests: XCTestCase {

    /// SMPTE CPL with a full meta:-prefixed CompositionMetadataAsset, a
    /// ContentVersion, two ratings and the RDD 52 §8.6.3 Bv2.1 triple.
    private let fullSMPTECPL = """
    <?xml version="1.0" encoding="UTF-8"?>
    <CompositionPlaylist xmlns="http://www.smpte-ra.org/schemas/429-7/2006/CPL">
      <Id>urn:uuid:11111111-2222-3333-4444-555555555555</Id>
      <IssueDate>2026-08-01T00:00:00</IssueDate>
      <Issuer>Unit Test</Issuer>
      <ContentTitleText>MetaTest_TST_S-239_EN-XX_BE_51_2K_UT_20260801_UT_SMPTE_OV</ContentTitleText>
      <ContentKind>test</ContentKind>
      <ContentVersion>
        <Id>urn:uuid:aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee</Id>
        <LabelText>Version 3</LabelText>
      </ContentVersion>
      <RatingList>
        <Rating>
          <Agency>http://www.example.org/ratings</Agency>
          <Label>PG</Label>
        </Rating>
        <Rating>
          <Agency>http://www.example.org/other</Agency>
          <Label>12</Label>
        </Rating>
      </RatingList>
      <ExtensionMetadataList>
        <ExtensionMetadata scope="http://isdcf.com/ns/cplmd/app">
          <Name>Application</Name>
          <PropertyList>
            <Property>
              <Name>DCP Constraints Profile</Name>
              <Value>SMPTE-RDD-52:2020-Bv2.1</Value>
            </Property>
          </PropertyList>
        </ExtensionMetadata>
      </ExtensionMetadataList>
      <ReelList>
        <Reel>
          <Id>urn:uuid:99999999-8888-7777-6666-555555555555</Id>
          <AssetList>
            <MainPicture>
              <Id>urn:uuid:12345678-1234-1234-1234-123456789abc</Id>
              <EditRate>24 1</EditRate>
              <IntrinsicDuration>100</IntrinsicDuration>
              <EntryPoint>0</EntryPoint>
              <Duration>100</Duration>
              <FrameRate>24 1</FrameRate>
              <ScreenAspectRatio>1998 1080</ScreenAspectRatio>
            </MainPicture>
            <meta:CompositionMetadataAsset xmlns:meta="http://www.smpte-ra.org/schemas/429-16/2014/CPL-Metadata">
              <Id>urn:uuid:deadbeef-0000-0000-0000-000000000000</Id>
              <EditRate>24 1</EditRate>
              <IntrinsicDuration>100</IntrinsicDuration>
              <meta:FullContentTitleText>Meta Test</meta:FullContentTitleText>
              <meta:ReleaseTerritory>BE</meta:ReleaseTerritory>
              <meta:VersionNumber status="final">3</meta:VersionNumber>
              <meta:Chain>UnitTestChain</meta:Chain>
              <meta:Distributor>Cobalt Films</meta:Distributor>
              <meta:Facility>AlphaSub Lab</meta:Facility>
              <meta:Luminance units="foot-lambert">14</meta:Luminance>
              <meta:MainSoundConfiguration>51/L,R,C,LFE,Ls,Rs</meta:MainSoundConfiguration>
              <meta:MainSoundSampleRate>48000 1</meta:MainSoundSampleRate>
              <meta:MainPictureStoredArea>
                <meta:Width>2048</meta:Width>
                <meta:Height>858</meta:Height>
              </meta:MainPictureStoredArea>
              <meta:MainPictureActiveArea>
                <meta:Width>1998</meta:Width>
                <meta:Height>1080</meta:Height>
              </meta:MainPictureActiveArea>
              <meta:MainSubtitleLanguageList>fr nl</meta:MainSubtitleLanguageList>
            </meta:CompositionMetadataAsset>
          </AssetList>
        </Reel>
      </ReelList>
    </CompositionPlaylist>
    """

    private func parse(_ xml: String) throws -> DCPComposition {
        let doc = try XMLDocument(xmlString: xml, options: [])
        return try DCPPackageReader.parseCPL(doc)
    }

    func testFullCompositionMetadataAssetParses() throws {
        let meta = try parse(fullSMPTECPL).metadata
        XCTAssertEqual(meta.contentVersionId, "urn:uuid:aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")
        XCTAssertEqual(meta.contentVersionLabelText, "Version 3")
        XCTAssertEqual(meta.releaseTerritory, "BE")
        XCTAssertEqual(meta.chain, "UnitTestChain")
        XCTAssertEqual(meta.distributor, "Cobalt Films")
        XCTAssertEqual(meta.facility, "AlphaSub Lab")
        XCTAssertEqual(meta.luminanceValue, 14)
        XCTAssertEqual(meta.luminanceUnits, "foot-lambert")
        XCTAssertEqual(meta.mainSoundConfiguration, "51/L,R,C,LFE,Ls,Rs")
        XCTAssertEqual(meta.mainSoundSampleRateHz, 48000)
        XCTAssertEqual(meta.mainPictureStoredWidth, 2048)
        XCTAssertEqual(meta.mainPictureStoredHeight, 858)
        XCTAssertEqual(meta.mainPictureActiveWidth, 1998)
        XCTAssertEqual(meta.mainPictureActiveHeight, 1080)
        XCTAssertEqual(meta.versionNumber, 3)
        XCTAssertEqual(meta.ratings, [
            .init(agency: "http://www.example.org/ratings", rating: "PG"),
            .init(agency: "http://www.example.org/other", rating: "12"),
        ])
        XCTAssertEqual(meta.mainSubtitleLanguageList, ["fr", "nl"])
        XCTAssertTrue(meta.declaresBv21)
    }

    /// The asset's own Id is read verbatim, so an in-place update can write
    /// the same one back. It is the asset's DIRECT child: an Id further down
    /// (an MCA sub-descriptor, an extension) is not it, and an asset with no
    /// Id of its own reports none rather than borrowing one.
    func testTheCompositionMetadataAssetIdIsRead() throws {
        XCTAssertEqual(try parse(fullSMPTECPL).metadata.compositionMetadataAssetId,
                       "urn:uuid:deadbeef-0000-0000-0000-000000000000")

        let nestedOnly = fullSMPTECPL.replacingOccurrences(
            of: "<Id>urn:uuid:deadbeef-0000-0000-0000-000000000000</Id>",
            with: "<meta:Extra><Id>urn:uuid:0badf00d-0000-0000-0000-000000000000</Id></meta:Extra>")
        XCTAssertNotEqual(nestedOnly, fullSMPTECPL)
        XCTAssertNil(try parse(nestedOnly).metadata.compositionMetadataAssetId)
    }

    /// The Bv2.1 triple must match exactly — a different property value (or
    /// scope, or name) must not flag the composition as Bv2.1.
    func testBv21TripleRequiresExactMatch() throws {
        XCTAssertFalse(try parse(fullSMPTECPL.replacingOccurrences(
            of: "SMPTE-RDD-52:2020-Bv2.1", with: "SMPTE-RDD-52:2020-Bv2.0")).metadata.declaresBv21)
        XCTAssertFalse(try parse(fullSMPTECPL.replacingOccurrences(
            of: "http://isdcf.com/ns/cplmd/app", with: "http://isdcf.com/ns/cplmd/other")).metadata.declaresBv21)
        XCTAssertFalse(try parse(fullSMPTECPL.replacingOccurrences(
            of: "<Name>Application</Name>", with: "<Name>Other</Name>")).metadata.declaresBv21)
    }

    /// A bare CPL (InterOp-style: ContentVersion only, no RatingList, no
    /// 429-16 asset) leaves every field nil — omission is not defaulting.
    func testMissingMetadataStaysNil() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <CompositionPlaylist xmlns="http://www.digicine.com/PROTO-ASDCP-CPL-20040511#">
          <Id>urn:uuid:11111111-2222-3333-4444-555555555555</Id>
          <IssueDate>2026-08-01T00:00:00</IssueDate>
          <Issuer>Unit Test</Issuer>
          <ContentTitleText>Bare</ContentTitleText>
          <ContentKind>feature</ContentKind>
          <ReelList>
            <Reel>
              <Id>urn:uuid:99999999-8888-7777-6666-555555555555</Id>
              <AssetList>
                <MainPicture>
                  <Id>urn:uuid:12345678-1234-1234-1234-123456789abc</Id>
                  <EditRate>24 1</EditRate>
                  <IntrinsicDuration>100</IntrinsicDuration>
                  <EntryPoint>0</EntryPoint>
                  <Duration>100</Duration>
                </MainPicture>
              </AssetList>
            </Reel>
          </ReelList>
        </CompositionPlaylist>
        """
        let meta = try parse(xml).metadata
        XCTAssertNil(meta.contentVersionId)
        XCTAssertNil(meta.contentVersionLabelText)
        XCTAssertNil(meta.compositionMetadataAssetId)
        XCTAssertNil(meta.ratings)
        XCTAssertNil(meta.releaseTerritory)
        XCTAssertNil(meta.chain)
        XCTAssertNil(meta.distributor)
        XCTAssertNil(meta.facility)
        XCTAssertNil(meta.luminanceValue)
        XCTAssertNil(meta.luminanceUnits)
        XCTAssertNil(meta.mainSoundConfiguration)
        XCTAssertNil(meta.mainSoundSampleRateHz)
        XCTAssertNil(meta.mainPictureStoredWidth)
        XCTAssertNil(meta.mainPictureStoredHeight)
        XCTAssertNil(meta.mainPictureActiveWidth)
        XCTAssertNil(meta.mainPictureActiveHeight)
        XCTAssertNil(meta.mainPictureActiveAspectRatio)
        XCTAssertNil(meta.versionNumber)
        XCTAssertNil(meta.mainSubtitleLanguageList)
        XCTAssertFalse(meta.declaresBv21)
    }

    /// Projects serialized before `metadata` existed lack the key; decoding
    /// must not throw keyNotFound and must yield the empty metadata.
    func testLegacyProjectWithoutMetadataDecodes() throws {
        let uuid = UUID()
        let json = """
        {"uuid":"\(uuid.uuidString)","standard":"smpte","title":"Legacy",\
        "contentKind":"feature","issuer":"x","editRateNum":24,"editRateDen":1,\
        "reels":[],"language":"FR"}
        """
        let comp = try JSONDecoder().decode(DCPComposition.self, from: Data(json.utf8))
        XCTAssertEqual(comp.uuid, uuid)
        XCTAssertEqual(comp.language, "FR")
        XCTAssertEqual(comp.metadata, DCPCompositionMetadata())
    }

    /// The metadata round-trips through Codable unchanged.
    func testMetadataRoundTripsThroughCodable() throws {
        let comp = try parse(fullSMPTECPL)
        let data = try JSONEncoder().encode(comp)
        let decoded = try JSONDecoder().decode(DCPComposition.self, from: data)
        XCTAssertEqual(decoded.metadata, comp.metadata)
    }
}
