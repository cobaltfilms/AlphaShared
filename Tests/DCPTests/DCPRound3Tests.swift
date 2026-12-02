import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite
import AlphaSubDCPNaming

// MARK: - Extractor works with the BUNDLED minimal ffmpeg (regression:
// "Requested output format 's16le' is not known")

final class BundledFFmpegExtractionTests: XCTestCase {

    private let bundledFFmpeg = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/AlphaSubToolBinaries/Resources/ffmpeg/ffmpeg")
    private let dcpURL = PrivateFixtures.fixture("short-iop-ov")

    func testRIFFDataOffsetWalksChunks() {
        var wav = Data("RIFF".utf8)
        wav.append(Data([0xFF, 0xFF, 0xFF, 0xFF]))
        wav.append(Data("WAVE".utf8))
        wav.append(Data("fmt ".utf8)); wav.append(Data([16, 0, 0, 0]))
        wav.append(Data(repeating: 0, count: 16))
        wav.append(Data("LIST".utf8)); wav.append(Data([4, 0, 0, 0]))
        wav.append(Data(repeating: 0x41, count: 4))
        wav.append(Data("data".utf8)); wav.append(Data([0xFF, 0xFF, 0xFF, 0xFF]))
        wav.append(Data([1, 2, 3, 4]))
        let offset = DCPMediaExtractor.riffDataOffset(in: wav)
        XCTAssertNotNil(offset)
        XCTAssertEqual(wav.subdata(in: offset!..<wav.endIndex), Data([1, 2, 3, 4]))
    }

    func testAudioExtractionWithBundledMinimalFFmpeg() throws {
        try XCTSkipIf(!FileManager.default.isExecutableFile(atPath: bundledFFmpeg.path),
                      "bundled ffmpeg not built")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: dcpURL.path), "real OV absent")
        registerAllFormats()
        let result = try DCPPackageReader.read(packageURL: dcpURL)
        let extractor = DCPMediaExtractor()
        extractor.ffmpegOverride = bundledFFmpeg.path
        let wav = try extractor.extractAudio(composition: result.composition)
        defer { try? FileManager.default.removeItem(
            at: DCPMediaExtractor.cacheDirectory(for: result.composition)) }
        let size = try FileManager.default.attributesOfItem(atPath: wav.path)[.size] as? Int ?? 0
        let expected = 29773.0 / 24.0 * 48_000 * 2 * 2
        XCTAssertEqual(Double(size), expected, accuracy: expected * 0.02,
                       "bundled-binary extraction should produce the full-duration WAV")
    }
}

// MARK: - Multi-CPL packages (one composition per subtitle language)

final class MultiCPLTests: XCTestCase {

    private var outputDir: URL!

    override func setUpWithError() throws {
        registerAllFormats()
        outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-multicpl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let outputDir { try? FileManager.default.removeItem(at: outputDir) }
    }

    private func track(_ lang: String, text: String) -> Track {
        var t = Track(name: lang.uppercased(), language: LanguageCode(lang))
        t.frameRate = .fps24
        t.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                                endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                                textBlocks: [TextBlock(plainText: text)])]
        return t
    }

    func testTwoLanguagesProduceTwoCPLsSharingOnePackage() throws {
        let versions = [
            DCPPackageWriter.SubtitleVersion(
                cplName: "Film_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_IOP_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: track("fr", text: "Bonjour"))]),
            DCPPackageWriter.SubtitleVersion(
                cplName: "Film_TST_F_XX-NL_INT_51_2K_ALS_20260101_ALS_IOP_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: track("nl", text: "Hallo"))]),
        ]
        let request = DCPPackageWriter.Request(
            packageName: "Film_TST_F_XX-ML_INT_51_2K_ALS_20260101_ALS_IOP_OV",
            versions: versions, frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        XCTAssertEqual(files.filter { $0.hasSuffix("_CPL.xml") }.count, 2, "one CPL per language")
        // InterOp keeps each subtitle in its own <uuid>/ folder, beside its font.
        let allFiles = try FileManager.default.subpathsOfDirectory(atPath: result.packageURL.path)
        XCTAssertEqual(allFiles.filter { $0.contains("_sub.") }.count, 2)
        XCTAssertEqual(files.filter { $0.hasSuffix("_PKL.xml") }.count, 1, "shared PKL")
        XCTAssertTrue(files.contains("ASSETMAP"))

        // Each CPL carries exactly its own language name.
        var cplNames: Set<String> = []
        for f in files where f.hasSuffix("_CPL.xml") {
            let text = try String(contentsOf: result.packageURL.appendingPathComponent(f), encoding: .utf8)
            if text.contains("XX-FR") { cplNames.insert("FR") }
            if text.contains("XX-NL") { cplNames.insert("NL") }
            // A CPL must reference exactly one subtitle asset.
            XCTAssertEqual(text.components(separatedBy: "<MainSubtitle>").count - 1, 1)
        }
        XCTAssertEqual(cplNames, ["FR", "NL"])
    }

    /// Subtitle asset annotation is human-readable ("Dutch_Subtitles").
    func testSubtitleAssetAnnotationIsHumanReadable() throws {
        XCTAssertEqual(DCPPackageWriter.subtitleAssetAnnotation(for: LanguageCode("nl")),
                       "Dutch_Subtitles")
        XCTAssertEqual(DCPPackageWriter.subtitleAssetAnnotation(for: LanguageCode("fr")),
                       "French_Subtitles")
        XCTAssertEqual(DCPPackageWriter.subtitleAssetAnnotation(for: LanguageCode("nl-NL")),
                       "Dutch_Subtitles")

        // The PKL/CPL carry the readable annotation, not the UUID filename.
        let request = DCPPackageWriter.Request(
            packageName: "AnnotationTest",
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "AnnotationTest",
                reels: [DCPPackageWriter.ReelSubtitles(track: track("nl", text: "Hallo"))])],
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)
        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let pkl = try XCTUnwrap(files.first { $0.hasSuffix("_PKL.xml") })
        let pklText = try String(contentsOf: result.packageURL.appendingPathComponent(pkl), encoding: .utf8)
        XCTAssertTrue(pklText.contains("Dutch_Subtitles"), "PKL should carry the readable annotation")
    }

    /// A subtitle-free "XX" CPL rides alongside the subtitled ones: it has the
    /// source picture/sound but no MainSubtitle.
    func testSubtitleFreeCPL() throws {
        var ov = DCPComposition(standard: .interop, title: "OV",
                                editRateNum: 24, editRateDen: 1)
        let pic = DCPAssetRef(kind: .picture, editRateNum: 24, intrinsicDuration: 240, duration: 240)
        let snd = DCPAssetRef(kind: .sound, editRateNum: 24, intrinsicDuration: 240, duration: 240)
        ov.reels = [DCPReel(picture: pic, sound: snd)]

        let versions = [
            DCPPackageWriter.SubtitleVersion(
                cplName: "Film_XX-NL_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: track("nl", text: "Hallo"))]),
            DCPPackageWriter.SubtitleVersion(
                cplName: "Film_XX_NoSubs_OV", reels: [], isSubtitleFree: true),
        ]
        let request = DCPPackageWriter.Request(
            packageName: "Film_XX_OV",
            standard: .interop,
            sourceComposition: ov,
            mediaMode: .reference,
            versions: versions, frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)
        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        XCTAssertEqual(files.filter { $0.hasSuffix("_CPL.xml") }.count, 2)

        var subFree = 0, subbed = 0
        for f in files where f.hasSuffix("_CPL.xml") {
            let text = try String(contentsOf: result.packageURL.appendingPathComponent(f), encoding: .utf8)
            let subs = text.components(separatedBy: "<MainSubtitle>").count - 1
            // Both CPLs reference the source picture + sound.
            XCTAssertTrue(text.contains("<MainPicture>"))
            XCTAssertTrue(text.contains("<MainSound>"))
            if subs == 0 { subFree += 1 } else { subbed += 1 }
        }
        XCTAssertEqual(subFree, 1, "one CPL has no subtitle asset")
        XCTAssertEqual(subbed, 1, "one CPL is subtitled")
    }
}

// MARK: - Timecode validation

final class DCPTimecodeValidatorTests: XCTestCase {

    private func composition(editRate: Double = 24, durationUnits: Int = 2400) -> DCPComposition {
        var c = DCPComposition(standard: .interop, title: "T",
                               editRateNum: Int(editRate), editRateDen: 1)
        c.reels = [DCPReel(picture: DCPAssetRef(kind: .picture, editRateNum: Int(editRate),
                                                intrinsicDuration: durationUnits,
                                                duration: durationUnits))]
        return c
    }

    private func track(rate: FrameRate, cueStart: Double, cueEnd: Double) -> Track {
        var t = Track(name: "T", language: "fr")
        t.frameRate = rate
        t.subtitles = [Subtitle(startTime: Timecode.fromSeconds(cueStart, frameRate: rate),
                                endTime: Timecode.fromSeconds(cueEnd, frameRate: rate),
                                textBlocks: [TextBlock(plainText: "X")])]
        return t
    }

    func testFrameRateMismatchIsError() {
        let findings = DCPTimecodeValidator.validate(
            track: track(rate: .fps25, cueStart: 1, cueEnd: 3),
            composition: composition(editRate: 24))
        XCTAssertTrue(findings.contains { $0.severity == .error && $0.message.contains("25") })
    }

    func testCueBeyondEndIsWarning() {
        // Composition is 100 s; cue at 150 s.
        let findings = DCPTimecodeValidator.validate(
            track: track(rate: .fps24, cueStart: 150, cueEnd: 152),
            composition: composition(durationUnits: 2400))
        XCTAssertTrue(findings.contains { $0.severity == .warning })
        XCTAssertFalse(findings.contains { $0.severity == .error })
    }

    func testHourBasedTrackIsFlagged() {
        let findings = DCPTimecodeValidator.validate(
            track: track(rate: .fps24, cueStart: 3601, cueEnd: 3603),
            composition: composition(durationUnits: 2400))
        XCTAssertTrue(findings.contains { $0.message.contains("1-hour") || $0.message.contains("00:00:00:00") })
    }

    func testMatchingTrackIsClean() {
        let findings = DCPTimecodeValidator.validate(
            track: track(rate: .fps24, cueStart: 10, cueEnd: 13),
            composition: composition())
        XCTAssertTrue(findings.isEmpty, "\(findings.map(\.message))")
    }

    // MARK: Which clock the cues are measured against

    // A reel-local track is checked against its OWN reel, a composition-time
    // one against the whole composition — and which it is comes from
    // `ReelTimebase`, so this and the timeline cannot disagree about where a
    // cue sits.

    /// Two 100-second reels, and the track feeding reel 2.
    private func twoReelComposition(assigning trackID: UUID? = nil) -> DCPComposition {
        var c = DCPComposition(standard: .smpte, title: "T", editRateNum: 24, editRateDen: 1)
        let picture = DCPAssetRef(kind: .picture, editRateNum: 24,
                                  intrinsicDuration: 2400, duration: 2400)
        c.reels = [DCPReel(picture: picture), DCPReel(picture: picture)]
        if let trackID {
            c.reels[1].subtitle = .projectSubtitle(trackID: trackID, editRateNum: 24,
                                                   duration: 2400)
        }
        return c
    }

    /// The case AlphaDCP hands over: no stamp on the track at all, only a reel
    /// naming it. Measured against the whole 200-second composition a cue at
    /// 150 s inside a 100-second reel looks fine, and the overrun that
    /// ClairMeta later rejects is never said out loud.
    func testAnUnstampedTrackNamedByAReelIsMeasuredAgainstThatReel() {
        var t = track(rate: .fps24, cueStart: 150, cueEnd: 152)
        let comp = twoReelComposition(assigning: t.id)
        t.name = "handed over"

        let findings = DCPTimecodeValidator.validate(track: t, composition: comp)
        XCTAssertTrue(findings.contains { $0.severity == .warning && $0.message.contains("00:01:40:00") },
                      "the reel's end, not the composition's: \(findings.map(\.message))")
    }

    /// The mirror. A reel INDEX without the reel-local flag is AlphaSUB's own
    /// record of which reel a COMPOSITION-TIME track feeds; measuring it
    /// against one reel would flag every cue in the second half of the film.
    func testAReelIndexWithoutTheFlagStaysOnTheCompositionClock() {
        var t = track(rate: .fps24, cueStart: 150, cueEnd: 152)
        let comp = twoReelComposition(assigning: t.id)
        t.metadata[DCPPackageReader.reelIndexMetadataKey] = "1"
        t.metadata[DCPPackageReader.reelCompositionMetadataKey] = comp.uuid.uuidString

        let findings = DCPTimecodeValidator.validate(track: t, composition: comp)
        XCTAssertTrue(findings.isEmpty, "\(findings.map(\.message))")
    }
}

// MARK: - DCNC name parsing (inheriting the source DCP's settings)

final class ISDCFNameParserTests: XCTestCase {

    func testParsesRealResolveSMPTEName() {
        let p = ISDCFNameParser.parse("AQuietSea_SHR_S-239_EN-XX_BE_51_2K_NUL_20260726_CBT_SMPTE_OV")
        XCTAssertEqual(p.title, "AQuietSea")
        XCTAssertEqual(p.contentType, "SHR")
        XCTAssertEqual(p.aspect, "S-239")
        XCTAssertEqual(p.audioLanguage, "EN")
        XCTAssertEqual(p.subtitleLanguage, "XX")
        XCTAssertEqual(p.territory, "BE")
        XCTAssertEqual(p.audioConfig, "51")
        XCTAssertEqual(p.resolution, "2K")
        XCTAssertEqual(p.studio, "NUL")
        XCTAssertEqual(p.facility, "CBT")
        XCTAssertEqual(p.standard, .smpte)
        XCTAssertEqual(p.packageType, "OV")
    }

    func testParsesRealResolveInterOpNameWithoutTerritory() {
        let p = ISDCFNameParser.parse("AQuietSea_SHR_S-239_EN-XX_51_2K_NUL_20260726_CBT_IOP_OV")
        XCTAssertEqual(p.title, "AQuietSea")
        XCTAssertEqual(p.aspect, "S-239")
        XCTAssertEqual(p.audioLanguage, "EN")
        XCTAssertEqual(p.audioConfig, "51")
        XCTAssertEqual(p.standard, .interop)
        XCTAssertEqual(p.packageType, "OV")
        XCTAssertNil(p.territory, "this name carries no territory field")
    }

    func testRoundTripThroughBuilder() {
        let original = "AQuietSea_SHR_S-239_EN-XX_BE_51_2K_NUL_20260726_CBT_SMPTE_OV"
        let p = ISDCFNameParser.parse(original)
        var b = ISDCFNameBuilder(title: p.title ?? "")
        b.contentType = p.contentType ?? "TST"
        let parts = (p.aspect ?? "F").split(separator: "-", maxSplits: 1)
        b.aspect = String(parts[0]); b.aspectRatio = parts.count > 1 ? String(parts[1]) : ""
        b.audioLanguage = p.audioLanguage ?? "XX"
        b.subtitleLanguage = "FR"     // the one field a subtitle house changes
        b.territory = p.territory ?? "INT"
        b.audioConfig = p.audioConfig ?? "51"
        b.resolution = p.resolution ?? "2K"
        b.studio = p.studio ?? "ALS"
        b.facility = p.facility ?? "ALS"
        b.standard = .interop
        b.packageType = "VF"
        let name = b.build()
        XCTAssertTrue(name.hasPrefix("AQuietSea_SHR_S-239_EN-FR_BE_51_2K_NUL_"))
        XCTAssertTrue(name.hasSuffix("_CBT_IOP_VF"))
    }

    func testGarbageFallsBackToTitle() {
        let p = ISDCFNameParser.parse("Some Random Folder")
        XCTAssertEqual(p.title, "Some Random Folder")
        XCTAssertNil(p.standard)
    }
}
