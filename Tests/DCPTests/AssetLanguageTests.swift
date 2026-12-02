import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite
import AlphaSubDCPNaming

// MARK: - `<Language>` on a track file asset
//
// 429-7 and the InterOp CPL both extend TrackFileAssetType with an optional
// `Language`, on sound and subtitle only — PictureTrackFileAssetType does not
// have one. It is the LAST element of the sequence, after Hash.
//
// The reader has parsed it since day one and the reel editor displays it, but no
// writer emitted it. So an OV declaring `<Language>it</Language>` came back out
// of a round trip silent, while the sound MXF's own MCA RFC5646SpokenLanguage
// went on saying "it" — the CPL and the track file disagreeing about the
// language of the same essence. The same one-sided-mirror shape as the MCA
// sub-descriptors and ReleaseTerritory, found by auditing for it rather than by
// a validator complaining.

final class AssetLanguageTests: XCTestCase {

    private var outputDir: URL!

    override func setUpWithError() throws {
        registerAllFormats()
        outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-lang-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let outputDir { try? FileManager.default.removeItem(at: outputDir) }
    }

    private func track(_ lang: String) -> Track {
        var t = Track(name: lang.uppercased(), language: LanguageCode(lang))
        t.frameRate = .fps24
        t.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                                endTime: Timecode.fromSeconds(2, frameRate: .fps24),
                                textBlocks: [TextBlock(plainText: "Hello")])]
        return t
    }

    /// A source composition as the reader would hand one over: the sound asset
    /// declares its language, the picture does not have the element at all.
    private func sourceOV(soundLanguage: String?) -> DCPComposition {
        var picture = DCPAssetRef(kind: .picture, editRateNum: 24,
                                  intrinsicDuration: 48, duration: 48)
        picture.frameRateRaw = "24 1"
        picture.aspectRaw = "2048 858"
        var sound = DCPAssetRef(kind: .sound, editRateNum: 24,
                                intrinsicDuration: 48, duration: 48)
        sound.language = soundLanguage
        sound.hashB64 = "Houan/+cVAEaIgSUTv1qWl6jLxo="

        var ov = DCPComposition(standard: .smpte, title: "OV",
                                editRateNum: 24, editRateDen: 1)
        ov.reels = [DCPReel(picture: picture, sound: sound)]
        return ov
    }

    private func cpl(ov: DCPComposition?, subtitleLanguage: String = "en",
                     standard: DCPStandard = .smpte) -> String {
        var r = DCPPackageWriter.Request(
            packageName: "P", standard: standard,
            sourceComposition: ov,
            mediaMode: .reference,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "C",
                reels: [DCPPackageWriter.ReelSubtitles(track: track(subtitleLanguage))])],
            frameRate: .fps24,
            metadata: DCPPackageWriter.CompositionMetadata(
                fullContentTitle: "T", pictureWidth: 2048, pictureHeight: 858))
        r.profile = standard == .smpte ? .smpteBv21 : .interop

        var subtitle = DCPAssetRef(kind: .subtitle, editRateNum: 24,
                                   intrinsicDuration: 48, duration: 48,
                                   language: subtitleLanguage.isEmpty ? nil : subtitleLanguage)
        subtitle.hashB64 = "Houan/+cVAEaIgSUTv1qWl6jLxo="
        return DCPPackageWriter.buildCPL(request: r, cplName: "C", cplUUID: UUID(),
                                         subtitleRefs: [subtitle])
    }

    // MARK: The round trip

    /// The regression: read a language, write it back.
    func testAnImportedSoundLanguageIsReEmitted() {
        let xml = cpl(ov: sourceOV(soundLanguage: "it"))
        XCTAssertTrue(xml.contains("<Language>it</Language>"),
                      "the OV declared its sound language and the round trip dropped it\n\(xml)")
    }

    /// It has to land inside MainSound, not merely somewhere in the document —
    /// `MainSubtitle` carries one too, so a document-wide `contains` proves
    /// nothing about which asset got it.
    func testTheSoundLanguageLandsInsideMainSound() throws {
        let xml = cpl(ov: sourceOV(soundLanguage: "it"), subtitleLanguage: "en")
        let sound = try XCTUnwrap(element("MainSound", in: xml))
        XCTAssertTrue(sound.contains("<Language>it</Language>"), sound)

        let subtitle = try XCTUnwrap(element("MainSubtitle", in: xml))
        XCTAssertTrue(subtitle.contains("<Language>en</Language>"),
                      "the subtitle asset carries its own track's language\n\(subtitle)")
    }

    /// PictureTrackFileAssetType has no Language. Emitting one there is not a
    /// harmless extra — it breaks the xs:sequence and the CPL stops validating.
    func testThePictureAssetNeverGetsALanguage() throws {
        var ov = sourceOV(soundLanguage: "it")
        // Even when the reader picked one up from a malformed source CPL.
        ov.reels[0].picture?.language = "it"
        let picture = try XCTUnwrap(element("MainPicture", in: cpl(ov: ov)))
        XCTAssertFalse(picture.contains("<Language>"),
                       "429-7 has no Language on a picture asset\n\(picture)")
    }

    /// Language is last in the sequence, after Hash.
    func testLanguageComesAfterHash() throws {
        let sound = try XCTUnwrap(element("MainSound", in: cpl(ov: sourceOV(soundLanguage: "it"))))
        let hash = try XCTUnwrap(sound.range(of: "<Hash>"))
        let language = try XCTUnwrap(sound.range(of: "<Language>"))
        XCTAssertLessThan(hash.upperBound, language.lowerBound)
    }

    /// A source that never declared one must not acquire one. Absence means
    /// "not stated", and inventing a language for someone else's mix is worse
    /// than leaving the optional element out.
    func testAnUndeclaredSoundLanguageStaysUndeclared() throws {
        let sound = try XCTUnwrap(element("MainSound", in: cpl(ov: sourceOV(soundLanguage: nil))))
        XCTAssertFalse(sound.contains("<Language>"), sound)
    }

    /// A generated silent track has no dialogue to have a language in. Driven
    /// through `write()` rather than `buildCPL`, because the silent refs are
    /// built there — this is the path that decides whether one gets a language.
    func testAGeneratedSilentTrackHasNoLanguage() throws {
        var r = DCPPackageWriter.Request(
            packageName: "Silent_OV", standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "Silent_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: track("en"))])],
            frameRate: .fps24,
            silentAudioChannels: 6,
            metadata: DCPPackageWriter.CompositionMetadata(fullContentTitle: "T"))
        r.profile = .smpteBv21

        let result = try DCPPackageWriter.write(r, into: outputDir)
        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let name = try XCTUnwrap(files.first { $0.hasSuffix("_CPL.xml") })
        let xml = try String(contentsOf: result.packageURL.appendingPathComponent(name),
                             encoding: .utf8)

        let sound = try XCTUnwrap(element("MainSound", in: xml),
                                 "the generated silent track should be referenced")
        XCTAssertFalse(sound.contains("<Language>"),
                       "silence has no spoken language to declare\n\(sound)")
        // The subtitle it ships alongside does have one, so this is not just an
        // export that forgot Language everywhere.
        let subtitle = try XCTUnwrap(element("MainSubtitle", in: xml))
        XCTAssertTrue(subtitle.contains("<Language>en</Language>"), subtitle)
    }

    /// InterOp's CPL extends its sound and subtitle assets the same way, so the
    /// element is not SMPTE-only.
    func testInterOpCarriesItToo() throws {
        var ov = sourceOV(soundLanguage: "it")
        ov.standard = .interop
        let xml = cpl(ov: ov, standard: .interop)
        let sound = try XCTUnwrap(element("MainSound", in: xml))
        XCTAssertTrue(sound.contains("<Language>it</Language>"), sound)
    }

    /// The silent-track path is one of three MainSound call sites and the two
    /// that are not the source-sound one used to compose the tail by hand. An
    /// encrypted silent track still needs its KeyId — 429-7 requires one, and
    /// easyDCP fails the asset without it.
    func testTheSilentTrackKeepsItsKeyIdAlongsideTheLanguageChange() throws {
        var silent = DCPAssetRef(kind: .sound, editRateNum: 24,
                                 intrinsicDuration: 48, duration: 48)
        silent.keyID = UUID()
        silent.hashB64 = "Houan/+cVAEaIgSUTv1qWl6jLxo="

        var r = DCPPackageWriter.Request(
            packageName: "P", standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "C", reels: [DCPPackageWriter.ReelSubtitles(track: track("en"))])],
            frameRate: .fps24,
            metadata: DCPPackageWriter.CompositionMetadata(fullContentTitle: "T"))
        r.profile = .smpteBv21

        let xml = DCPPackageWriter.buildCPL(request: r, cplName: "C", cplUUID: UUID(),
                                            subtitleRefs: [nil],
                                            silentSoundRefs: [silent])
        let sound = try XCTUnwrap(element("MainSound", in: xml))
        XCTAssertTrue(sound.contains("<KeyId>urn:uuid:\(silent.keyID!.uuidString.lowercased())</KeyId>"),
                      "an encrypted asset must carry its KeyId\n\(sound)")
        XCTAssertTrue(sound.contains("<Hash>"), sound)
    }

    // MARK: xs:language

    func testWellFormedTagsAreAccepted() {
        for tag in ["it", "en", "en-US", "pt-BR", "arq", "zh-Hant", "sr-Latn-RS", "x", "abcdefgh"] {
            XCTAssertTrue(DCPPackageWriter.isXMLLanguageTag(tag), tag)
        }
    }

    /// xs:language is `[a-zA-Z]{1,8}(-[a-zA-Z0-9]{1,8})*`. A tag outside that
    /// makes the whole CPL invalid, so it is dropped rather than written —
    /// trading a stated language for an unparseable document is a bad trade.
    func testMalformedTagsAreRejected() {
        for tag in ["", "-", "en_US", "en-", "-en", "toolongsubtag", "en--US",
                    "en US", "123", "en-US!", "en-toolongsubtag"] {
            XCTAssertFalse(DCPPackageWriter.isXMLLanguageTag(tag), "“\(tag)” is not xs:language")
        }
    }

    func testAMalformedTagIsDroppedNotWritten() throws {
        let sound = try XCTUnwrap(element("MainSound", in: cpl(ov: sourceOV(soundLanguage: "en_US"))))
        XCTAssertFalse(sound.contains("<Language>"),
                       "an invalid tag must not reach the CPL\n\(sound)")
    }

    /// And the CPL still validates with the element in place.
    func testTheCPLStaysSchemaValid() throws {
        let schema = ["/Applications/easyDCP Player+ 4.3.4.app/Contents/Resources/xsd",
                      "/Library/Frameworks/Python.framework/Versions/3.12/lib/python3.12/site-packages/clairmeta/xsd",
                      "/opt/homebrew/lib/python3.12/site-packages/clairmeta/xsd"]
            .map { URL(fileURLWithPath: $0).appendingPathComponent("SMPTE-429-7-2006-CPL.xsd") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
        guard let schema else { throw XCTSkip("no 429-7 schema installed") }
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/xmllint") else {
            throw XCTSkip("xmllint not available")
        }

        let url = outputDir.appendingPathComponent("cpl.xml")
        try cpl(ov: sourceOV(soundLanguage: "it")).write(to: url, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xmllint")
        process.arguments = ["--noout", "--schema", schema.path, url.path]
        let errors = Pipe(); process.standardError = errors; process.standardOutput = Pipe()
        try process.run()
        let output = String(data: errors.fileHandleForReading.readDataToEndOfFile(),
                            encoding: .utf8) ?? ""
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "CPL not schema-valid:\n\(output)")
    }

    // MARK: Reader → writer, end to end

    /// The full loop against a CPL on disk: parse it, hand the composition to
    /// the writer, and the language survives. A writer test alone would pass
    /// even if the reader stopped populating the field.
    func testTheLanguageSurvivesReadThenWrite() throws {
        let source = """
        <?xml version="1.0" encoding="UTF-8"?>
        <CompositionPlaylist xmlns="http://www.smpte-ra.org/schemas/429-7/2006/CPL">
          <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id>
          <IssueDate>2026-08-12T00:00:00+00:00</IssueDate>
          <Issuer>T</Issuer><Creator>T</Creator>
          <ContentTitleText>T</ContentTitleText><ContentKind>feature</ContentKind>
          <ReelList><Reel>
            <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id>
            <AssetList>
              <MainPicture>
                <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id>
                <EditRate>24 1</EditRate><IntrinsicDuration>48</IntrinsicDuration>
                <EntryPoint>0</EntryPoint><Duration>48</Duration>
                <FrameRate>24 1</FrameRate><ScreenAspectRatio>2048 858</ScreenAspectRatio>
              </MainPicture>
              <MainSound>
                <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id>
                <EditRate>24 1</EditRate><IntrinsicDuration>48</IntrinsicDuration>
                <EntryPoint>0</EntryPoint><Duration>48</Duration>
                <Language>it</Language>
              </MainSound>
            </AssetList>
          </Reel></ReelList>
        </CompositionPlaylist>
        """
        let url = outputDir.appendingPathComponent("source_CPL.xml")
        try source.write(to: url, atomically: true, encoding: .utf8)

        let parsed = try DCPPackageReader.parseCPL(XMLDocument(contentsOf: url, options: []))
        XCTAssertEqual(parsed.reels.first?.sound?.language, "it",
                       "the reader must keep the sound language")

        let sound = try XCTUnwrap(element("MainSound", in: cpl(ov: parsed)))
        XCTAssertTrue(sound.contains("<Language>it</Language>"), sound)
    }

    // MARK: Helper

    /// The text of one asset element, so an assertion cannot be satisfied by a
    /// different asset's Language.
    private func element(_ tag: String, in xml: String) -> String? {
        guard let open = xml.range(of: "<\(tag)>"),
              let close = xml.range(of: "</\(tag)>", range: open.upperBound..<xml.endIndex)
        else { return nil }
        return String(xml[open.lowerBound..<close.upperBound])
    }
}

// MARK: - The real OV's language, through a real export

final class RealAssetLanguageTests: XCTestCase {

    func testTheRealOVsSoundLanguageReachesTheVFsCPL() throws {
        let ovURL = PrivateFixtures.fixture("feature-smpte-ov")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: ovURL.path),
                      "the reference OV is not mounted")
        registerAllFormats()

        let ov = try DCPPackageReader.read(packageURL: ovURL).composition
        XCTAssertEqual(ov.reels.first?.sound?.language, "it",
                       "the OV's CPL declares its sound language")

        var track = Track(name: "EN", language: LanguageCode("en"))
        track.frameRate = .fps25
        track.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps25),
                                    endTime: Timecode.fromSeconds(3, frameRate: .fps25),
                                    textBlocks: [TextBlock(plainText: "Test")])]

        var r = DCPPackageWriter.Request(
            packageName: "RealVF_Language",
            standard: .smpte,
            sourceComposition: ov,
            mediaMode: .reference,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "ExampleFilm_FTR-2-25_S_IT-EN_INT_51_2K_XYZ_20260812_CBT_SMPTE_VF",
                reels: ov.reels.map { _ in DCPPackageWriter.ReelSubtitles(track: track) })],
            frameRate: .fps25,
            metadata: DCPPackageWriter.CompositionMetadata(
                fullContentTitle: "ExampleFilm",
                mainSoundConfig: "51/L,R,C,LFE,Ls,Rs",
                pictureWidth: 2048, pictureHeight: 858))
        r.profile = .smpteBv21

        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("reallang-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: out) }

        let result = try DCPPackageWriter.write(r, into: out)
        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let name = try XCTUnwrap(files.first { $0.hasSuffix("_CPL.xml") })
        let xml = try String(contentsOf: result.packageURL.appendingPathComponent(name),
                             encoding: .utf8)

        // What the passing easyDCP-authored VF carries: "it" on the sound it
        // references, "en" on the subtitles it adds.
        XCTAssertTrue(xml.contains("<Language>it</Language>"),
                      "the VF must repeat the OV's sound language")
        XCTAssertTrue(xml.contains("<Language>en</Language>"),
                      "the VF's own subtitle asset must state its language")
    }
}
