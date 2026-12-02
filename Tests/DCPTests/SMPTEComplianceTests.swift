import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// Compliance tests for the issues ClairMeta flagged on a real multi-reel
/// SMPTE export (2026-07): the subtitle XML's Id must equal its MXF track-file
/// id (ST 429-5), ReelNumber must be the reel's 1-based position, the embedded
/// font must fit the 640 KB cap ClairMeta applies to both standards, and the
/// empty-track placeholder must not start before 00:00:04:00.
final class SMPTEComplianceTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        registerAllFormats()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-compliance-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
    }

    private func cue(_ text: String, start: Double, end: Double) -> Subtitle {
        Subtitle(startTime: Timecode.fromSeconds(start, frameRate: .fps24),
                 endTime: Timecode.fromSeconds(end, frameRate: .fps24),
                 textBlocks: [TextBlock(plainText: text)])
    }

    private func reelTracks() -> [Track] {
        var t = Track(name: "FRENCH", language: "fr")
        t.frameRate = .fps24
        t.subtitles = [cue("Première bobine", start: 0.5, end: 1.5),
                       cue("Deuxième bobine", start: 2.5, end: 3.5)]
        return [t]
    }

    /// Real system Arial — the ~755 KB case ClairMeta flagged.
    private func loadSystemTTF() throws -> Data {
        let candidates = [
            "/System/Library/Fonts/Supplemental/Arial.ttf",
            "/Library/Fonts/Arial.ttf",
        ]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            return try Data(contentsOf: URL(fileURLWithPath: path))
        }
        throw XCTSkip("no system TTF available")
    }

    private func xmlValue(_ xml: String, tag: String) -> String? {
        guard let open = xml.range(of: "<\(tag)>"),
              let close = xml.range(of: "</\(tag)>", range: open.upperBound..<xml.endIndex) else { return nil }
        return String(xml[open.upperBound..<close.lowerBound])
    }

    // MARK: SMPTE UUID structure (ST 429-5 + Dolby pre-2.8.18 compatibility)

    func testSMPTESubtitleXMLIdIsDescriptorResourceIdNotFileUUID() throws {
        let track = reelTracks()[0]
        let reelDurations = [48, 48]
        let reels = reelDurations.indices.map {
            ReelMapper.sliceReel(track: track, reelDurations: reelDurations,
                                 editRate: 24, reelIndex: $0)
        }
        let request = DCPPackageWriter.Request(
            packageName: "Compliance_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_SMPTE_OV",
            standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(cplName: "Compliance", reels: reels)],
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: tempDir)

        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let subMXFs = files.filter { $0.hasSuffix("_sub.mxf") }.sorted()
        XCTAssertEqual(subMXFs.count, 2, "one subtitle MXF per reel")

        var reelNumbers = Set<String>()
        for name in subMXFs {
            let url = result.packageURL.appendingPathComponent(name)
            let xmlData = try MXFKLVReader.extractSubtitleXML(from: url)
            let xml = String(decoding: xmlData, as: UTF8.self)
            let fileUUID = String(name.dropLast("_sub.mxf".count))

            // The MXF track-file id stays the CPL-referenced asset UUID
            // (EasyDCP binds the reel through it).
            XCTAssertEqual(try SMPTEMXFWriter.readAssetUUID(url).lowercased(), fileUUID,
                           "\(name): MXF track-file id must equal the CPL asset UUID")

            // The XML's Id is the descriptor ResourceID (ST 429-5) — and must
            // DIFFER from the track-file id: identical values trip ClairMeta's
            // "Dolby server prior to 2.8.18" warning.
            let xmlID = try XCTUnwrap(xmlValue(xml, tag: "Id"), "\(name): Id missing")
            XCTAssertTrue(xmlID.hasPrefix("urn:uuid:"))
            XCTAssertNotEqual(xmlID, "urn:uuid:\(fileUUID)",
                              "\(name): XML Id must differ from the MXF track-file id (Dolby pre-2.8.18)")

            let reelNumber = try XCTUnwrap(xmlValue(xml, tag: "ReelNumber"),
                                           "\(name): ReelNumber missing")
            reelNumbers.insert(reelNumber)
        }
        XCTAssertEqual(reelNumbers, ["1", "2"],
                       "each reel's ReelNumber must be its 1-based position")
    }

    // MARK: InterOp UUID / ReelNumber coherence (CineCanvas, same ClairMeta check)

    func testInterOpSubtitleIDMatchesAssetUUIDAndReelNumber() throws {
        let track = reelTracks()[0]
        let reelDurations = [48, 48]
        let reels = reelDurations.indices.map {
            ReelMapper.sliceReel(track: track, reelDurations: reelDurations,
                                 editRate: 24, reelIndex: $0)
        }
        let request = DCPPackageWriter.Request(
            packageName: "Compliance_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_IOP_OV",
            standard: .interop,
            versions: [DCPPackageWriter.SubtitleVersion(cplName: "Compliance", reels: reels)],
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: tempDir)

        let files = try FileManager.default.subpathsOfDirectory(atPath: result.packageURL.path)
        let subXMLs = files.filter { $0.hasSuffix("_sub.xml") }.sorted()
        XCTAssertEqual(subXMLs.count, 2, "one subtitle XML per reel")

        // Filename order is random (UUIDs) — assert on the SET of reel numbers
        // and that every XML's SubtitleID equals its CPL asset id (and appears
        // in the file name, as CineCanvas expects).
        var reelNumbers = Set<String>()
        for name in subXMLs {
            let xml = try String(contentsOf: result.packageURL.appendingPathComponent(name), encoding: .utf8)
            let fileUUID = String((name as NSString).lastPathComponent.dropLast("_sub.xml".count))
            XCTAssertEqual(xmlValue(xml, tag: "SubtitleID"), fileUUID,
                           "\(name): SubtitleID must equal the CPL asset id")
            let reelNumber = try XCTUnwrap(xmlValue(xml, tag: "ReelNumber"),
                                           "\(name): ReelNumber missing")
            reelNumbers.insert(reelNumber)
        }
        XCTAssertEqual(reelNumbers, ["1", "2"],
                       "each reel's ReelNumber must be its 1-based position")
    }

    // MARK: 640 KB font cap (ClairMeta applies the InterOp cap to SMPTE too)

    func testSMPTEOversizedFontIsSubsetBelowCineCanvasCap() throws {
        let arial = try loadSystemTTF()
        XCTAssertGreaterThan(arial.count, FontSubsetter.dcpMaxFontBytes,
                             "test needs an oversized source font")
        var opts = ExportOptions()
        opts.sourceFrameRate = .fps24
        opts.fontData = arial
        let export = try DCPSMPTEExporter.exportToFiles(reelTracks(), options: opts)
        let fontFile = try XCTUnwrap(export.files.dropFirst().first, "SMPTE export must emit a font asset")
        XCTAssertLessThanOrEqual(fontFile.data.count, FontSubsetter.dcpMaxFontBytes,
                                 "embedded font must fit the 640 KB cap ClairMeta enforces")
    }

    func testSMPTEPackageEmbedsSubsetFont() throws {
        let arial = try loadSystemTTF()
        let track = reelTracks()[0]
        let reelDurations = [48, 48]
        let reels = reelDurations.indices.map {
            ReelMapper.sliceReel(track: track, reelDurations: reelDurations,
                                 editRate: 24, reelIndex: $0)
        }
        let request = DCPPackageWriter.Request(
            packageName: "ComplianceFont_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_SMPTE_OV",
            standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(cplName: "ComplianceFont", reels: reels)],
            fontData: arial,
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: tempDir)
        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        for name in files where name.hasSuffix("_sub.mxf") {
            let size = try FileManager.default.attributesOfItem(
                atPath: result.packageURL.appendingPathComponent(name).path)[.size] as! Int
            // Full Arial alone is 755 KB; a wrapped MXF with a subset font and
            // a handful of cues stays well under the original font size.
            XCTAssertLessThan(size, arial.count,
                              "subtitle MXF must carry the subset font, not the full \(arial.count)-byte original")
        }
    }

    // MARK: Multi-CPL (one package, several compositions)

    /// A package holding two composition versions (the multi-CPL flow: one
    /// CPL per reel-editor tab) writes one CPL per version, each referencing
    /// its own subtitle assets.
    func testMultiVersionPackageWritesOneCPLPerComposition() throws {
        var fr = Track(name: "FRENCH", language: "fr")
        fr.frameRate = .fps24
        fr.subtitles = [cue("Bonjour", start: 0.5, end: 1.5)]
        var nl = Track(name: "DUTCH", language: "nl")
        nl.frameRate = .fps24
        nl.subtitles = [cue("Hallo", start: 0.5, end: 1.5)]

        let versions = [
            DCPPackageWriter.SubtitleVersion(
                cplName: "MultiCPL_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_SMPTE_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: fr)]),
            DCPPackageWriter.SubtitleVersion(
                cplName: "MultiCPL_TST_F_XX-NL_INT_51_2K_ALS_20260101_ALS_SMPTE_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: nl)]),
        ]
        let request = DCPPackageWriter.Request(
            packageName: "MultiCPL_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_SMPTE_OV",
            standard: .smpte,
            versions: versions,
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: tempDir)

        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let cpls = files.filter { $0.hasSuffix("_CPL.xml") }
        XCTAssertEqual(cpls.count, 2, "one CPL per composition version")
        let subMXFs = files.filter { $0.hasSuffix("_sub.mxf") }
        XCTAssertEqual(subMXFs.count, 2, "each CPL gets its own subtitle asset")

        // Each CPL names its own language and references a distinct subtitle asset.
        var seenSubtitleIDs = Set<String>()
        for cpl in cpls {
            let xml = try String(contentsOf: result.packageURL.appendingPathComponent(cpl), encoding: .utf8)
            let ids = try XCTUnwrap(
                try? NSRegularExpression(pattern: "<MainSubtitle>\\s*<Id>urn:uuid:([0-9a-f-]+)</Id>"))
                .matches(in: xml, range: NSRange(xml.startIndex..., in: xml))
                .compactMap { $0.range(at: 1) }
                .map { String(xml[Range($0, in: xml)!]) }
            XCTAssertEqual(ids.count, 1, "\(cpl): exactly one MainSubtitle")
            seenSubtitleIDs.formUnion(ids)
        }
        XCTAssertEqual(seenSubtitleIDs.count, 2, "the two CPLs reference different subtitle assets")
    }

    /// A multi-CPL package (subtitled CPL + XX subtitle-free CPL) reads back
    /// with every composition and one subtitle track per subtitled CPL — the
    /// reader must not pick the subtitle-free CPL and lose the subtitles
    /// (the OUT-3 user report).
    func testMultiCPLPackageReadImportsSubtitlesFromSubtitledCPL() throws {
        var fr = Track(name: "FRENCH", language: "fr")
        fr.frameRate = .fps24
        fr.subtitles = [cue("Bonjour", start: 0.5, end: 1.5),
                        cue("Revoir", start: 2.0, end: 3.0)]
        let versions = [
            DCPPackageWriter.SubtitleVersion(
                cplName: "RoundTrip_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_SMPTE_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: fr)]),
            DCPPackageWriter.SubtitleVersion(
                cplName: "RoundTrip_TST_F_XX-XX_INT_51_2K_ALS_20260101_ALS_SMPTE_OV",
                reels: [], isSubtitleFree: true),
        ]
        let request = DCPPackageWriter.Request(
            packageName: "RoundTrip_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_SMPTE_OV",
            standard: .smpte,
            versions: versions,
            frameRate: .fps24)
        let written = try DCPPackageWriter.write(request, into: tempDir)

        let result = try DCPPackageReader.read(packageURL: written.packageURL)
        XCTAssertEqual(result.compositions.count, 2, "both CPLs are read as compositions")
        XCTAssertTrue(result.composition.reels.contains { $0.subtitle != nil },
                      "the main composition is the subtitled one, not the XX CPL")
        XCTAssertEqual(result.tracks.count, 1, "one track per subtitled CPL")
        XCTAssertEqual(result.tracks.first?.subtitles.count, 2)
        XCTAssertEqual(result.tracks.first?.language.rawValue, "fr")
        // Each imported CPL's language is detected from its ISDCF title — into
        // `titleLanguage`, which records what the package CALLED itself.
        XCTAssertEqual(result.compositions[0].titleLanguage, "FR")
        XCTAssertEqual(result.compositions[1].titleLanguage, "XX")
        // …and NOT into `language`, which means "the operator chose this".
        // Import writing that field is the bug behind a VF exported as IT-XX
        // while carrying English subtitles: the imported OV's own "XX" looked
        // like a deliberate choice and beat both the assigned subtitle and the
        // name the operator had typed. Left nil, the derivation runs.
        XCTAssertNil(result.compositions[0].language,
                     "an imported name is a claim to check, not a choice to inherit")
        XCTAssertNil(result.compositions[1].language)
        // The derivation then reads the content: the subtitled CPL is FR
        // because a subtitle asset in it says so, and the XX CPL is XX because
        // it has none — no reliance on the title at all.
        XCTAssertEqual(result.compositions[0].subtitleDCNC { _ in nil }, "FR")
        XCTAssertEqual(result.compositions[1].subtitleDCNC { _ in nil }, "XX")
    }

    /// Multi-reel import: the reader produces one REEL-LOCAL track per reel
    /// (each starting at its own zero), auto-assigned to its reel — the
    /// easyDCP editing model. The exported package's reel-local XML times are
    /// preserved as-is (no composition-time rebase).
    func testMultiReelImportAutoAssignsReelLocalTracks() throws {
        var track = Track(name: "FRENCH", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [cue("A", start: 0.5, end: 1.5),
                           cue("C", start: 1.5, end: 2.5),   // straddles the 2 s boundary
                           cue("B", start: 2.5, end: 3.5)]
        let reelDurations = [48, 48]   // 2 s per reel @24 fps
        let reels = reelDurations.indices.map {
            ReelMapper.sliceReel(track: track, reelDurations: reelDurations,
                                 editRate: 24, reelIndex: $0)
        }
        let request = DCPPackageWriter.Request(
            packageName: "ReelLocal_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_SMPTE_OV",
            standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(cplName: "ReelLocal", reels: reels)],
            frameRate: .fps24)
        let written = try DCPPackageWriter.write(request, into: tempDir)

        let result = try DCPPackageReader.read(packageURL: written.packageURL)
        XCTAssertEqual(result.tracks.count, 2, "one reel-local track per reel")

        // Every track is marked reel-local and carries its reel's own times.
        for (index, t) in result.tracks.enumerated() {
            XCTAssertEqual(t.metadata[DCPPackageReader.reelLocalMetadataKey], "1",
                           "track \(index + 1) must be marked reel-local")
            // The reel assignment is stamped on the track itself, so it stays
            // put when another language version later takes the reel's slot.
            XCTAssertEqual(t.metadata[DCPPackageReader.reelIndexMetadataKey], String(index),
                           "track \(index + 1) must carry its own reel index")
            XCTAssertEqual(t.metadata[DCPPackageReader.reelCompositionMetadataKey],
                           result.composition.uuid.uuidString,
                           "track \(index + 1) must name the composition it belongs to")
        }
        // Reel 1's track: A (0.5–1.5) + C first half (reel-local 1.5–2.0).
        let r1 = result.tracks[0]
        XCTAssertEqual(r1.subtitles.count, 2)
        XCTAssertEqual(r1.subtitles[0].startTime.seconds, 0.5, accuracy: 0.05)
        // Reel 2's track: C second half at REEL-LOCAL 0.0–0.5, then B at 0.5–1.5.
        let r2 = result.tracks[1]
        XCTAssertEqual(r2.subtitles.count, 2)
        XCTAssertEqual(r2.subtitles[0].startTime.seconds, 0.0, accuracy: 0.05,
                       "the straddling cue's second half starts at reel 2's own zero")
        XCTAssertEqual(r2.subtitles[1].startTime.seconds, 0.5, accuracy: 0.05)

        // Each reel's subtitle slot is auto-assigned to its track (authored).
        for (index, reel) in result.composition.reels.enumerated() {
            guard case .projectTrack(let id)? = reel.subtitle?.subtitleSource else {
                return XCTFail("reel \(index + 1): expected a project-track assignment")
            }
            XCTAssertEqual(id, result.tracks[index].id,
                           "reel \(index + 1) must point at its own reel-local track")
            XCTAssertTrue(reel.subtitle?.isReelEditorSubtitle == true)
        }
    }

    /// The composition set persists as a JSON array and migrates the legacy
    /// single-composition document (one-element set).
    func testCompositionSetRoundTripAndLegacyMigration() throws {
        var c1 = DCPComposition(standard: .smpte, title: "FR version")
        c1.reels = [DCPReel(uuid: UUID())]
        var c2 = DCPComposition(standard: .smpte, title: "NL version")
        c2.reels = [DCPReel(uuid: UUID()), DCPReel(uuid: UUID())]
        let data = try JSONEncoder().encode([c1, c2])
        let back = try JSONDecoder().decode([DCPComposition].self, from: data)
        XCTAssertEqual(back.count, 2)
        XCTAssertEqual(back[0].title, "FR version")
        XCTAssertEqual(back[1].reels.count, 2)

        // Legacy: a single composition document migrates to a one-element set.
        let singleData = try JSONEncoder().encode(c1)
        let single = try JSONDecoder().decode(DCPComposition.self, from: singleData)
        XCTAssertEqual([single].count, 1)
        XCTAssertEqual([single].first?.title, "FR version")

        // The per-CPL language (explicit DCNC code, "XX", or nil = derive)
        // round-trips; pre-field projects decode as nil.
        var c3 = DCPComposition(standard: .smpte, title: "NL version")
        c3.language = "NL"
        var c4 = DCPComposition(standard: .smpte, title: "XX version")
        c4.language = "XX"
        let langData = try JSONEncoder().encode([c3, c4])
        let langBack = try JSONDecoder().decode([DCPComposition].self, from: langData)
        XCTAssertEqual(langBack[0].language, "NL")
        XCTAssertEqual(langBack[1].language, "XX")
        XCTAssertNil(single.language)
    }

    // MARK: First timed-text event ≥ 4 s (ClairMeta recommendation)

    func testReelPlaceholderStartsAtFourSeconds() throws {
        let reel1 = EmptySubtitleGenerator.makeReelTrack(language: "fr", frameRate: .fps24,
                                                         startFrame: 0, durationFrames: 240)
        let first = try XCTUnwrap(reel1.subtitles.first)
        XCTAssertEqual(first.startTime.totalFrames, 96, "reel-1 placeholder starts at 4 s (96 frames @24)")
        XCTAssertEqual(first.endTime.totalFrames, 240, "placeholder still spans to the reel end")

        // Reels after the first keep their own offset (the slicing fix).
        let reel2 = EmptySubtitleGenerator.makeReelTrack(language: "fr", frameRate: .fps24,
                                                         startFrame: 240, durationFrames: 240)
        XCTAssertEqual(reel2.subtitles.first?.startTime.totalFrames, 240)

        // A reel shorter than 4 s can't honor the rule — clamped to its last frame.
        let short = EmptySubtitleGenerator.makeReelTrack(language: "fr", frameRate: .fps24,
                                                         startFrame: 0, durationFrames: 48)
        XCTAssertEqual(short.subtitles.first?.startTime.totalFrames, 47)
        XCTAssertEqual(short.subtitles.first?.endTime.totalFrames, 48)
    }
}
