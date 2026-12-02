import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite
import AlphaSubDCPNaming

/// Author an InterOp package with the writer, then re-import it with the
/// reader: composition, hashes and cue content must survive the trip.
final class DCPRoundTripTests: XCTestCase {

    private var outputDir: URL!

    override func setUpWithError() throws {
        registerAllFormats()
        outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-dcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let outputDir { try? FileManager.default.removeItem(at: outputDir) }
    }

    private func cue(_ text: String, start: Double, end: Double) -> Subtitle {
        Subtitle(startTime: Timecode.fromSeconds(start, frameRate: .fps24),
                 endTime: Timecode.fromSeconds(end, frameRate: .fps24),
                 textBlocks: [TextBlock(plainText: text)])
    }

    func testInterOpOVRoundTrip() throws {
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            cue("Première réplique", start: 1, end: 3),
            cue("Deuxième réplique", start: 5, end: 8),
        ]

        let request = DCPPackageWriter.Request(
            packageName: "TestFilm_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_IOP_OV",
            reels: [DCPPackageWriter.ReelSubtitles(track: track)],
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        // Package structure.
        let names = try FileManager.default.subpathsOfDirectory(atPath: result.packageURL.path)
        XCTAssertTrue(names.contains("ASSETMAP"))
        XCTAssertTrue(names.contains("VOLINDEX"))
        XCTAssertEqual(names.filter { $0.hasSuffix("_CPL.xml") }.count, 1)
        XCTAssertEqual(names.filter { $0.hasSuffix("_PKL.xml") }.count, 1)
        XCTAssertEqual(names.filter { $0.contains("_sub.") }.count, 1)

        // Re-import.
        let imported = try DCPPackageReader.read(packageURL: result.packageURL)
        XCTAssertEqual(imported.composition.standard, .interop)
        XCTAssertEqual(imported.composition.reels.count, 1)
        let sub = try XCTUnwrap(imported.tracks.first?.subtitles)
        XCTAssertEqual(sub.count, 2)
        XCTAssertTrue(sub[0].plainText.contains("Première"))
        XCTAssertEqual(sub[0].startTime.seconds, 1, accuracy: 0.05)
    }

    /// Every IssueDate the writer stamps must be UTC spelled with a numeric
    /// `+00:00` zone. A lab rejected a package for a non-UTC offset and a
    /// cinema server rejected a subtitle XML for the `Z` designator; `+00:00`
    /// is the form that answers both, and this covers all four documents the
    /// writer produces at once. See `DCPIssueDate`.
    func testEveryPackageIssueDateIsUTCWithANumericZone() throws {
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [cue("Date check", start: 1, end: 3)]

        let request = DCPPackageWriter.Request(
            packageName: "DateCheck_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_IOP_OV",
            reels: [DCPPackageWriter.ReelSubtitles(track: track)],
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        let names = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        var checked = 0
        for name in names where name == "ASSETMAP" || name.hasSuffix(".xml") {
            let text = try String(contentsOf: result.packageURL.appendingPathComponent(name),
                                  encoding: .utf8)
            for match in text.ranges(of: try Regex("<IssueDate>([^<]*)</IssueDate>")) {
                let value = String(text[match])
                    .replacingOccurrences(of: "<IssueDate>", with: "")
                    .replacingOccurrences(of: "</IssueDate>", with: "")
                XCTAssertTrue(value.hasSuffix("+00:00"),
                              "\(name) must carry a numeric UTC zone, got \"\(value)\"")
                XCTAssertFalse(value.contains("."),
                               "\(name) must not carry fractional seconds, got \"\(value)\"")
                XCTAssertEqual(value.count, 25, "\(name): \"\(value)\"")
                checked += 1
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 3, "ASSETMAP, PKL and CPL must each be covered")
    }

    func testPKLHashesMatchFiles() throws {
        var track = Track(name: "EN", language: "en")
        track.frameRate = .fps24
        track.subtitles = [cue("Hash check", start: 0.5, end: 2)]
        let request = DCPPackageWriter.Request(
            packageName: "HashCheck_TST_F_XX-EN_INT_51_2K_ALS_20260101_ALS_IOP_OV",
            reels: [DCPPackageWriter.ReelSubtitles(track: track)],
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        // Recompute each PKL hash from the file on disk.
        let pklName = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
            .first { $0.hasSuffix("_PKL.xml") }!
        let pkl = try XMLDocument(contentsOf: result.packageURL.appendingPathComponent(pklName))
        var checked = 0
        for asset in DCPPackageReader.descendants(of: pkl.rootElement(), local: "Asset") {
            guard let hash = DCPPackageReader.firstText(asset, local: "Hash") else { continue }
            // Locate the file via the ASSETMAP.
            let id = DCPPackageReader.firstText(asset, local: "Id")!
            let paths = try DCPPackageReader.parseAssetMap(root: result.packageURL)
            let uuid = DCPPackageReader.parseURNUUID(id)!
            let rel = try XCTUnwrap(paths[uuid], "asset \(id) missing from ASSETMAP")
            let data = try Data(contentsOf: result.packageURL.appendingPathComponent(rel))
            let recomputed = Data(CryptoSHA1(data)).base64EncodedString()
            XCTAssertEqual(hash, recomputed, "hash mismatch for \(rel)")
            checked += 1
        }
        XCTAssertGreaterThanOrEqual(checked, 2, "expected hashes for subtitle XML + CPL")
    }

    func testVFReferencesOVAssets() throws {
        // Fake an imported OV: 2 reels of 240 edit units picture+sound.
        var ov = DCPComposition(standard: .interop, title: "OV")
        for _ in 0..<2 {
            let pic = DCPAssetRef(kind: .picture, editRateNum: 24, intrinsicDuration: 240, duration: 240)
            let snd = DCPAssetRef(kind: .sound, editRateNum: 24, intrinsicDuration: 240, duration: 240)
            ov.reels.append(DCPReel(picture: pic, sound: snd))
        }

        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            cue("Reel one", start: 2, end: 4),
            cue("Reel two", start: 12, end: 14),   // second reel (>10 s)
        ]
        let reels = ReelMapper.splitIntoReels(track: track,
                                              reelDurations: [240, 240], editRate: 24)
        XCTAssertEqual(reels.count, 2)
        XCTAssertEqual(reels[0].track.subtitles.count, 1)
        XCTAssertEqual(reels[1].track.subtitles.count, 1)
        // Reel-local rebase: 12 s − 10 s = 2 s.
        XCTAssertEqual(reels[1].track.subtitles[0].startTime.seconds, 2, accuracy: 0.05)

        let request = DCPPackageWriter.Request(
            packageName: "TestVF_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_IOP_VF",
            sourceComposition: ov, reels: reels, frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        let cplName = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
            .first { $0.hasSuffix("_CPL.xml") }!
        let cplText = try String(contentsOf: result.packageURL.appendingPathComponent(cplName), encoding: .utf8)
        // OV picture/sound UUIDs referenced in the CPL…
        XCTAssertTrue(cplText.contains(ov.reels[0].picture!.uuid.uuidString.lowercased()))
        XCTAssertTrue(cplText.contains(ov.reels[1].sound!.uuid.uuidString.lowercased()))
        // …but NOT shipped in the ASSETMAP.
        let shipped = try DCPPackageReader.parseAssetMap(root: result.packageURL)
        XCTAssertNil(shipped[ov.reels[0].picture!.uuid])
    }

    /// RDD 52 §8.4: every referenced track file carries a Hash — easyDCP VFs
    /// do. A VF cannot re-hash the OV's files, so the CPL re-emits the hashes
    /// the import preserved on the refs. A ref without a known hash stays
    /// hash-less (legal) rather than inventing one.
    func testVFEmitsTheHashesPreservedOnImport() throws {
        var ov = DCPComposition(standard: .smpte, title: "OV")
        var pic1 = DCPAssetRef(kind: .picture, editRateNum: 24, intrinsicDuration: 240, duration: 240)
        pic1.hashB64 = "pic1HashB64="
        var snd1 = DCPAssetRef(kind: .sound, editRateNum: 24, intrinsicDuration: 240, duration: 240)
        snd1.hashB64 = "snd1HashB64="
        var pic2 = DCPAssetRef(kind: .picture, editRateNum: 24, intrinsicDuration: 240, duration: 240)
        pic2.hashB64 = "pic2HashB64="
        let hashlessSnd = DCPAssetRef(kind: .sound, editRateNum: 24, intrinsicDuration: 240, duration: 240)
        ov.reels.append(DCPReel(picture: pic1, sound: snd1))
        ov.reels.append(DCPReel(picture: pic2, sound: hashlessSnd))

        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [cue("Reel one", start: 2, end: 4),
                           cue("Reel two", start: 12, end: 14)]
        let reels = ReelMapper.splitIntoReels(track: track,
                                              reelDurations: [240, 240], editRate: 24)

        let request = DCPPackageWriter.Request(
            packageName: "TestVF_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_SMPTE_VF",
            standard: .smpte,
            sourceComposition: ov,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "TestVF_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_SMPTE_VF",
                reels: reels)],
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        let cplName = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
            .first { $0.hasSuffix("_CPL.xml") }!
        let cplText = try String(contentsOf: result.packageURL.appendingPathComponent(cplName), encoding: .utf8)
        XCTAssertTrue(cplText.contains("<Hash>pic1HashB64=</Hash>"), "referenced picture keeps its hash")
        XCTAssertTrue(cplText.contains("<Hash>snd1HashB64=</Hash>"), "referenced sound keeps its hash")
        XCTAssertTrue(cplText.contains("<Hash>pic2HashB64=</Hash>"), "referenced picture keeps its hash")
        // 3 preserved media hashes + 1 hash per wrapped subtitle reel; the
        // hashless sound ref contributes nothing rather than an invented one.
        XCTAssertEqual(cplText.components(separatedBy: "<Hash>").count - 1,
                       3 + reels.count)
    }

    func testReelSplitWarnsOnCrossingCue() {
        var track = Track(name: "T", language: "en")
        track.frameRate = .fps24
        track.subtitles = [cue("Crossing the boundary", start: 9, end: 11)]
        let reels = ReelMapper.splitIntoReels(track: track,
                                              reelDurations: [240, 240], editRate: 24)
        XCTAssertEqual(reels[0].track.subtitles.count, 1)
        XCTAssertEqual(reels[1].track.subtitles.count, 1)
        XCTAssertFalse(reels[0].warnings.isEmpty, "crossing cue must be flagged")
    }

    func testISDCFName() {
        var builder = ISDCFNameBuilder(title: "A Quiet Sea!")
        builder.contentType = "FTR"
        builder.aspect = "S"
        builder.audioLanguage = "FR"
        builder.subtitleLanguage = "NL"
        builder.territory = "BE"
        builder.standard = .interop
        builder.packageType = "VF"
        builder.date = Date(timeIntervalSince1970: 1_750_000_000)   // 2025-06-15
        let name = builder.build()
        XCTAssertTrue(name.hasPrefix("AQuietSea_FTR_S_FR-NL_BE_51_2K_ALS_"))
        XCTAssertTrue(name.hasSuffix("_ALS_IOP_VF"))
        XCTAssertFalse(name.contains(" "))
    }

    func testEmptySubtitleTrack() {
        let track = EmptySubtitleGenerator.makeTrack(language: "de", frameRate: .fps24)
        XCTAssertEqual(track.subtitles.count, 1)
        XCTAssertEqual(track.subtitles[0].plainText, " ")
        let empty = EmptySubtitleGenerator.makeTrack(language: "de", frameRate: .fps24, trulyEmpty: true)
        XCTAssertTrue(empty.subtitles.isEmpty)
    }

    // MARK: VF rewrap of a referenced subtitle MXF

    /// A wrapped 429-5 subtitle MXF the way an external authoring tool would
    /// deliver one: its own track-file id, its own resource id, one font.
    private func makeSourceSubtitleMXF() throws -> (url: URL, assetID: UUID,
                                                    resourceID: UUID, fontBytes: Data) {
        var track = Track(name: "EN", language: "en")
        track.frameRate = .fps24
        track.subtitles = [cue("Rewrap me", start: 1, end: 3)]
        let resourceID = UUID()
        let fontID = UUID()
        var opts = ExportOptions()
        opts.sourceFrameRate = .fps24
        opts.extra["dcp_font_urn"] = "urn:uuid:\(fontID.uuidString.lowercased())"
        opts.extra["dcp_resource_id"] = resourceID.uuidString.lowercased()
        let xml = try DCPSMPTEExporter.export([track], options: opts)

        let fontBytes = Data(repeating: 0x42, count: 4096)
        let fontURL = outputDir.appendingPathComponent("font-\(fontID.uuidString).otf")
        try fontBytes.write(to: fontURL)

        let assetID = UUID()
        let mxfURL = outputDir.appendingPathComponent("source-sub.mxf")
        try SMPTEMXFWriter.writeTimedText(
            xml: xml, assetUUID: assetID, resourceUUID: resourceID,
            editRateNum: 24, containerDuration: 240,
            namespaceName: "http://www.smpte-ra.org/schemas/428-7/2014/DCST",
            languageTag: "en",
            fonts: [SMPTEMXFWriter.FontResource(uuid: fontID, fileURL: fontURL)],
            to: mxfURL)
        return (mxfURL, assetID, resourceID, fontBytes)
    }

    /// The KLV walk behind the rewrap: document AND font come back, byte-exact.
    func testTimedTextResourcesRoundTrip() throws {
        let (mxf, _, _, fontBytes) = try makeSourceSubtitleMXF()

        let res = try MXFKLVReader.extractTimedTextResources(from: mxf)

        XCTAssertEqual(res.ancillaries.count, 1)
        XCTAssertEqual(res.ancillaries.first, fontBytes, "the font must survive the walk byte-exact")
        XCTAssertTrue(DCPSMPTEImporter.canImport(res.xml))
    }

    /// Exporting a VF from a referenced subtitle MXF must REWRAP it: a fresh
    /// asset identity (ingesting the corrected VF beside the original cannot
    /// collide), UTC IssueDate, correct ReelNumber — with the document and
    /// its font byte-preserved.
    func testVFRewrapsAReferencedSubtitleMXF() throws {
        let (mxf, assetID, resourceID, fontBytes) = try makeSourceSubtitleMXF()

        var ov = DCPComposition(standard: .smpte, title: "OV")
        ov.reels.append(DCPReel(picture: DCPAssetRef(kind: .picture, editRateNum: 24,
                                                     intrinsicDuration: 240, duration: 240)))
        let request = DCPPackageWriter.Request(
            packageName: "TestVF_TST_F_XX-EN_INT_51_2K_ALS_20260101_ALS_SMPTE_VF",
            standard: .smpte,
            sourceComposition: ov,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "TestVF_TST_F_XX-EN_INT_51_2K_ALS_20260101_ALS_SMPTE_VF",
                reels: [.passthrough(mxf: mxf, assetUUID: assetID,
                                     duration: 240, language: "en")])],
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        XCTAssertFalse(result.warnings.contains { $0.contains("verbatim") },
                       "a well-formed source must rewrap, not fall back: \(result.warnings)")

        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let subFile = try XCTUnwrap(files.first { $0.hasSuffix("_sub.mxf") })
        XCTAssertFalse(subFile.contains(assetID.uuidString.lowercased()),
                       "a verbatim copy would keep the source asset id in the filename")

        let res = try MXFKLVReader.extractTimedTextResources(
            from: result.packageURL.appendingPathComponent(subFile))
        XCTAssertEqual(res.ancillaries.count, 1)
        XCTAssertEqual(res.ancillaries.first, fontBytes, "the font must survive the rewrap")
        let xml = String(data: res.xml, encoding: .utf8) ?? ""
        XCTAssertTrue(xml.contains("+00:00</IssueDate>"),
                      "IssueDate is refreshed to UTC, spelled with a numeric zone")
        XCTAssertTrue(xml.contains("<ReelNumber>1</ReelNumber>"))
        XCTAssertFalse(xml.contains(resourceID.uuidString.lowercased()),
                       "the document Id is re-pointed at the new resource id")
        XCTAssertTrue(xml.contains("Rewrap me"), "the document itself travels untouched")

        let cplName = try XCTUnwrap(files.first { $0.hasSuffix("_CPL.xml") })
        let cpl = try String(contentsOf: result.packageURL.appendingPathComponent(cplName))
        XCTAssertFalse(cpl.contains(assetID.uuidString.lowercased()),
                       "the CPL references the rewrapped asset, not the source's id")
    }

    /// The verbatim fallback: a file that cannot be unwrapped ships as-is
    /// under its declared identity, and the warning says so.
    func testAnUnrewrappableSubtitleShipsVerbatimWithAWarning() throws {
        let bogus = outputDir.appendingPathComponent("not-really.mxf")
        try Data("not an mxf".utf8).write(to: bogus)
        let assetID = UUID()

        var ov = DCPComposition(standard: .smpte, title: "OV")
        ov.reels.append(DCPReel(picture: DCPAssetRef(kind: .picture, editRateNum: 24,
                                                     intrinsicDuration: 240, duration: 240)))
        let request = DCPPackageWriter.Request(
            packageName: "TestVF2_TST_F_XX-EN_INT_51_2K_ALS_20260101_ALS_SMPTE_VF",
            standard: .smpte,
            sourceComposition: ov,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "TestVF2_TST_F_XX-EN_INT_51_2K_ALS_20260101_ALS_SMPTE_VF",
                reels: [.passthrough(mxf: bogus, assetUUID: assetID,
                                     duration: 240, language: "en")])],
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        XCTAssertTrue(result.warnings.contains { $0.contains("verbatim") },
                      "the fallback must be loud: \(result.warnings)")
        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        XCTAssertTrue(files.contains("\(assetID.uuidString.lowercased())_sub.mxf"),
                      "the verbatim copy ships under the source's own asset id")
    }
}

// CryptoKit SHA-1 helper without importing CryptoKit in the test directly.
import CryptoKit
private func CryptoSHA1(_ data: Data) -> Data {
    Data(Insecure.SHA1.hash(data: data))
}
