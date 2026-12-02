import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

// MARK: - What a Version File owes the standard beyond its own subtitles
//
// Two rewrapped deliveries failed easyDCP on things no unit test looked at,
// because both are properties of a package that does NOT write its own media —
// the one shape the writer's tests never built end to end:
//
//   • RDD 52 §8.6.4 — "MCA Sub Descriptors missing for CPL". The mirror was
//     captured as a side effect of WRITING a sound MXF, so a VF (which writes
//     none) shipped a CPL claiming its OV's fully-labelled sound track carried
//     no labelling at all.
//
//   • SMPTE 429-2 §8.4 — "GroupId is required for VF or Asset Package". The
//     element was never written, in any package.
//
// Both are invisible in an OV export, which is why every existing test passed.

final class VersionFilePackageTests: XCTestCase {

    private var outputDir: URL!
    private var mediaDir: URL!

    /// The 5.1 bed asdcplib's own config parser understands. Enough to prove a
    /// labelled source is mirrored; the field-by-field completeness of the
    /// mirror is `MCAMirrorCompletenessTests`.
    private let mcaConfig = "51(L,R,C,LFE,Ls,Rs)"

    override func setUpWithError() throws {
        registerAllFormats()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-vf-\(UUID().uuidString)")
        outputDir = root.appendingPathComponent("out")
        mediaDir = root.appendingPathComponent("ov")
        for dir in [outputDir!, mediaDir!] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    override func tearDown() {
        if let outputDir {
            try? FileManager.default.removeItem(at: outputDir.deletingLastPathComponent())
        }
    }

    private func track() -> Track {
        var t = Track(name: "EN", language: LanguageCode("en"))
        t.frameRate = .fps24
        t.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                                endTime: Timecode.fromSeconds(2, frameRate: .fps24),
                                textBlocks: [TextBlock(plainText: "Hello")])]
        return t
    }

    /// An "OV" on disk: a real MCA-labelled sound MXF, and a picture ref only
    /// when asked for.
    ///
    /// `picture: false` is not a shortcut — a picture ref with no file on disk
    /// is skipped by copy and rewrap (with a warning) while the CPL goes on
    /// referencing it, which makes the package genuinely incomplete and so a
    /// legitimate GroupId case. Authoring a JPEG2000 MXF here to prove the
    /// opposite would cost more than the sound-only composition that already
    /// exercises every code path these tests are about.
    private func sourceOV(labelled: Bool, picture: Bool = true) throws -> DCPComposition {
        let soundURL = mediaDir.appendingPathComponent("ov_audio.mxf")
        _ = try SMPTEMXFWriter.writeSilence(
            channels: 6, editRateNum: 24, durationFrames: 48,
            interOpLabels: false, assetUUID: UUID(),
            mcaConfig: labelled ? mcaConfig : nil, to: soundURL)

        var pictureRef: DCPAssetRef? = nil
        if picture {
            var p = DCPAssetRef(kind: .picture, editRateNum: 24,
                                intrinsicDuration: 48, duration: 48)
            p.frameRateRaw = "24 1"
            p.aspectRaw = "2048 858"
            pictureRef = p
        }
        var sound = DCPAssetRef(kind: .sound, editRateNum: 24,
                                intrinsicDuration: 48, duration: 48)
        sound.filePath = soundURL.path

        var ov = DCPComposition(standard: .smpte, title: "OV",
                                editRateNum: 24, editRateDen: 1)
        ov.reels = [DCPReel(picture: pictureRef, sound: sound)]
        return ov
    }

    private func request(_ ov: DCPComposition,
                         mode: DCPPackageWriter.MediaMode) -> DCPPackageWriter.Request {
        var r = DCPPackageWriter.Request(
            packageName: "Film_VF",
            standard: .smpte,
            sourceComposition: ov,
            mediaMode: mode,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "Film_FTR_S_IT-EN_INT_51_2K_XYZ_20260812_CBT_SMPTE_VF",
                reels: [DCPPackageWriter.ReelSubtitles(track: track())])],
            frameRate: .fps24,
            metadata: DCPPackageWriter.CompositionMetadata(
                fullContentTitle: "Film", pictureWidth: 2048, pictureHeight: 858))
        r.profile = .smpteBv21
        return r
    }

    private func write(_ r: DCPPackageWriter.Request) throws -> (cpl: String, pkl: String) {
        let result = try DCPPackageWriter.write(r, into: outputDir)
        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        func text(_ suffix: String) throws -> String {
            let name = try XCTUnwrap(files.first { $0.hasSuffix(suffix) }, "no \(suffix) written")
            return try String(contentsOf: result.packageURL.appendingPathComponent(name),
                              encoding: .utf8)
        }
        return (try text("_CPL.xml"), try text("_PKL.xml"))
    }

    // MARK: RDD 52 §8.6.4 in a package that writes no sound

    /// The regression. A VF references its OV's sound track file; the labels are
    /// in that file, so the CPL must carry them — "we did not write this MXF" is
    /// not an exemption.
    func testAVersionFileMirrorsTheOVsSoundLabels() throws {
        let cpl = try write(request(try sourceOV(labelled: true), mode: .reference)).cpl
        XCTAssertTrue(cpl.contains("<mca:MCASubDescriptors"),
                      "a VF referencing a labelled sound track shipped no §8.6.4 mirror")
        XCTAssertTrue(cpl.contains("SoundfieldGroupLabelSubDescriptor"), cpl)
        XCTAssertTrue(cpl.contains("<r1:MCATagSymbol>sg51</r1:MCATagSymbol>"),
                      "the mirror must name the source's own soundfield group")
    }

    /// A `copy` OV ships the sound bit-exact and writes none of its own, so it
    /// has the same gap for the same reason.
    func testACopiedSoundTrackIsAlsoMirrored() throws {
        let cpl = try write(request(try sourceOV(labelled: true), mode: .copy)).cpl
        XCTAssertTrue(cpl.contains("<mca:MCASubDescriptors"),
                      "copy mode writes no sound MXF and so captured no mirror")
    }

    /// The mirror is a mirror in both directions: an unlabelled source must
    /// produce no element, not an empty one claiming a labelling that is not in
    /// the file. This is the half that was already right, and the half a fix
    /// aimed only at "make the element appear" would have broken.
    func testAnUnlabelledSourceMirrorsNothing() throws {
        let cpl = try write(request(try sourceOV(labelled: false), mode: .reference)).cpl
        XCTAssertFalse(cpl.contains("MCASubDescriptors"),
                       "an unlabelled sound track must not be described as labelled")
    }

    /// The reader half, on its own: labels in, labels out; nothing in, nil out.
    func testReadingLabelsBackOutOfAnExistingMXF() throws {
        let labelled = mediaDir.appendingPathComponent("labelled.mxf")
        _ = try SMPTEMXFWriter.writeSilence(channels: 6, editRateNum: 24, durationFrames: 24,
                                        interOpLabels: false, assetUUID: UUID(),
                                        mcaConfig: mcaConfig, to: labelled)
        let mirror = try XCTUnwrap(SMPTEMXFWriter.readMCASubDescriptors(labelled))
        XCTAssertTrue(mirror.contains("SoundfieldGroupLabelSubDescriptor"), mirror)
        XCTAssertEqual(mirror.components(separatedBy: "AudioChannelLabelSubDescriptor>").count - 1,
                       12, "six channels, an open and a close tag each")

        let bare = mediaDir.appendingPathComponent("bare.mxf")
        _ = try SMPTEMXFWriter.writeSilence(channels: 6, editRateNum: 24, durationFrames: 24,
                                        interOpLabels: false, assetUUID: UUID(), to: bare)
        XCTAssertNil(try SMPTEMXFWriter.readMCASubDescriptors(bare))
    }

    /// Read back out of the file, the mirror names the InstanceUIDs that ARE in
    /// the file — §8.6.4's point. A re-derivation would invent fresh ids and
    /// describe a layout the track file does not have.
    func testTheMirrorNamesTheFilesOwnLinkIDs() throws {
        let url = mediaDir.appendingPathComponent("ids.mxf")
        _ = try SMPTEMXFWriter.writeSilence(channels: 6, editRateNum: 24, durationFrames: 24,
                                        interOpLabels: false, assetUUID: UUID(),
                                        mcaConfig: mcaConfig, to: url)
        let first = try XCTUnwrap(SMPTEMXFWriter.readMCASubDescriptors(url))
        let again = try XCTUnwrap(SMPTEMXFWriter.readMCASubDescriptors(url))
        XCTAssertEqual(first, again, "two reads of one file must describe the same layout")
    }

    // MARK: SMPTE 429-2 §8.4 GroupId

    func testAVersionFilePKLCarriesAGroupId() throws {
        let pkl = try write(request(try sourceOV(labelled: true), mode: .reference)).pkl
        XCTAssertTrue(pkl.contains("<GroupId>urn:uuid:"),
                      "429-2 §8.4 requires GroupId in the PKL of a VF")
    }

    /// Placement is not free: the 429-8 PackingListType is an xs:sequence with
    /// GroupId between Creator and AssetList.
    func testTheGroupIdSitsBetweenCreatorAndAssetList() throws {
        let pkl = try write(request(try sourceOV(labelled: true), mode: .reference)).pkl
        let creator = try XCTUnwrap(pkl.range(of: "</Creator>"))
        let group = try XCTUnwrap(pkl.range(of: "<GroupId>"))
        let assets = try XCTUnwrap(pkl.range(of: "<AssetList>"))
        XCTAssertLessThan(creator.upperBound, group.lowerBound)
        XCTAssertLessThan(group.upperBound, assets.lowerBound)
    }

    /// A self-contained package must NOT carry one. `copy` and `rewrap` both
    /// ship every asset their CPLs name, so both are complete packages however
    /// they got that way — and a rewrap is the case that catches a rule written
    /// against the pre-rewrap asset ids, which no longer match the shipped
    /// files.
    func testACompletePackageHasNoGroupId() throws {
        for mode in [DCPPackageWriter.MediaMode.copy, .rewrap] {
            let ov = try sourceOV(labelled: true, picture: false)
            let pkl = try write(request(ov, mode: mode)).pkl
            XCTAssertFalse(pkl.contains("<GroupId>"),
                           "\(mode.rawValue) ships every asset it references — no GroupId")
        }
    }

    /// The rewrap case specifically: rewrapping mints a NEW asset UUID for every
    /// track file, so a rule that compares the pre-rewrap ids against the
    /// shipped ones finds all of them "missing" and stamps a self-contained OV
    /// as a Version File. The PKL must be built from the post-rewrap refs.
    func testARewrappedOVIsNotMistakenForAVersionFile() throws {
        let ov = try sourceOV(labelled: true, picture: false)
        let sourceSoundID = try XCTUnwrap(ov.reels.first?.sound?.uuid)
        let (cpl, pkl) = try write(request(ov, mode: .rewrap))

        XCTAssertFalse(cpl.contains(sourceSoundID.uuidString.lowercased()),
                       "a rewrap re-identifies the essence — the CPL names the new id")
        XCTAssertFalse(pkl.contains("<GroupId>"),
                       "the rewrapped OV ships the very files its CPL names")
    }

    /// A subtitle-only package has no source composition at all: nothing is
    /// referenced from elsewhere, so nothing is missing.
    func testASubtitleOnlyPackageHasNoGroupId() throws {
        var r = DCPPackageWriter.Request(
            packageName: "Subs_OV", standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "Subs_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: track())])],
            frameRate: .fps24)
        r.profile = .smpteBv21
        XCTAssertFalse(try write(r).pkl.contains("<GroupId>"))
    }

    /// The rule is derived from the shipped file list, not from `mediaMode`, so
    /// it cannot drift from what the package actually contains.
    func testTheRuleFollowsTheShippedFilesNotTheMode() throws {
        let ov = try sourceOV(labelled: true)
        let referenced = try XCTUnwrap(ov.reels.first?.sound)
        let shipped = DCPPackageWriter.PackagedFile(
            uuid: referenced.uuid, filename: "a.mxf", data: Data(),
            mimeType: "application/mxf", annotation: "a")

        // Reference mode, but the sound is in the package: not a VF.
        var complete = request(ov, mode: .reference)
        complete.sourceComposition?.reels[0].picture = nil
        XCTAssertFalse(DCPPackageWriter.referencesUnshippedAssets(complete, files: [shipped]))

        // The picture back in and unshipped: a VF again.
        XCTAssertTrue(DCPPackageWriter.referencesUnshippedAssets(
            request(ov, mode: .reference), files: [shipped]))
    }

    /// InterOp has no GroupId in its PKL schema, so a VF there must not grow
    /// one — trading a missing element for an unparseable PKL.
    func testInterOpVersionFilesStayUnchanged() throws {
        var ov = try sourceOV(labelled: true)
        ov.standard = .interop
        var r = request(ov, mode: .reference)
        r.standard = .interop
        r.profile = .interop
        XCTAssertFalse(try write(r).pkl.contains("<GroupId>"))
    }

    /// And the PKL still validates against 429-8 with the element in it.
    func testTheVersionFilePKLIsSchemaValid() throws {
        let schema = ["/Applications/easyDCP Player+ 4.3.4.app/Contents/Resources/xsd",
                      "/Library/Frameworks/Python.framework/Versions/3.12/lib/python3.12/site-packages/clairmeta/xsd",
                      "/opt/homebrew/lib/python3.12/site-packages/clairmeta/xsd"]
            .map { URL(fileURLWithPath: $0).appendingPathComponent("SMPTE-429-8-2007-PKL.xsd") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
        guard let schema else { throw XCTSkip("no 429-8 schema installed") }
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/xmllint") else {
            throw XCTSkip("xmllint not available")
        }

        let pkl = try write(request(try sourceOV(labelled: true), mode: .reference)).pkl
        let url = outputDir.appendingPathComponent("pkl-check.xml")
        try pkl.write(to: url, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xmllint")
        process.arguments = ["--noout", "--schema", schema.path, url.path]
        let errors = Pipe(); process.standardError = errors; process.standardOutput = Pipe()
        try process.run()
        let output = String(data: errors.fileHandleForReading.readDataToEndOfFile(),
                            encoding: .utf8) ?? ""
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "PKL not schema-valid:\n\(output)")
    }
}

// MARK: - The package that actually failed
//
// A synthetic sound MXF can only carry the four properties asdcplib's config
// parser sets, so it cannot reproduce the delivery that failed: an easyDCP-
// authored 16-channel track naming its audio (MCATitle "Audio Title",
// MCATitleVersion, MCAAudioContentKind, MCAAudioElementKind). This builds a VF
// against the real OV and checks all three easyDCP errors are gone at once.
//
// Skipped when the volume is not mounted. Reference mode copies no essence, so
// it costs a subtitle MXF and some XML, not 70 GB.

final class RealVersionFilePackageTests: XCTestCase {

    private let ovURL = PrivateFixtures.fixture("feature-smpte-ov")

    func testTheRealVersionFileClearsEveryEasyDCPError() throws {
        try XCTSkipIf(!FileManager.default.fileExists(atPath: ovURL.path),
                      "the reference OV is not mounted")
        registerAllFormats()

        let ov = try DCPPackageReader.read(packageURL: ovURL).composition
        let sound = try XCTUnwrap(ov.reels.first?.sound, "the OV must bring a sound track")
        try XCTSkipIf(sound.filePath == nil, "the OV's sound MXF has no path")

        // This OV is 25 fps; the mapping only has to cover the integer rates a
        // real DCP on this volume can be.
        let rate: FrameRate = {
            switch ov.editRateNum {
            case 24: return .fps24
            case 25: return .fps25
            case 30: return .fps30
            case 48: return .fps48
            default: return .fps24
            }
        }()
        var track = Track(name: "EN", language: LanguageCode("en"))
        track.frameRate = rate
        track.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: rate),
                                    endTime: Timecode.fromSeconds(3, frameRate: rate),
                                    textBlocks: [TextBlock(plainText: "Test")])]

        var r = DCPPackageWriter.Request(
            packageName: "RealVF_Check",
            standard: .smpte,
            sourceComposition: ov,
            mediaMode: .reference,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "ExampleFilm_FTR-2-25_S_IT-EN_INT_51_2K_XYZ_20260812_CBT_SMPTE_VF",
                reels: ov.reels.map { _ in DCPPackageWriter.ReelSubtitles(track: track) })],
            frameRate: rate,
            metadata: DCPPackageWriter.CompositionMetadata(
                fullContentTitle: "ExampleFilm",
                releaseTerritory: DCPPackageWriter.CompositionMetadata
                    .releaseTerritory(isdcf: "INT"),
                mainSoundConfig: "51/L,R,C,LFE,Ls,Rs",
                pictureWidth: 2048, pictureHeight: 858))
        r.profile = .smpteBv21

        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("realvf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: out) }

        let result = try DCPPackageWriter.write(r, into: out)
        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        func text(_ suffix: String) throws -> String {
            let name = try XCTUnwrap(files.first { $0.hasSuffix(suffix) })
            return try String(contentsOf: result.packageURL.appendingPathComponent(name),
                              encoding: .utf8)
        }
        let cpl = try text("_CPL.xml"), pkl = try text("_PKL.xml")

        // easyDCP 34019: "MCA Sub Descriptors missing for CPL".
        XCTAssertTrue(cpl.contains("<mca:MCASubDescriptors"), "no §8.6.4 mirror in the VF's CPL")

        // easyDCP 13: the four properties the mirror used to drop, compared by
        // the validator against the values in the OV's own track file.
        for (property, value) in [("MCATitle", "Audio Title"),
                                  ("MCATitleVersion", "Audio Title Version"),
                                  ("MCAAudioContentKind", "Audio Content Kind"),
                                  ("MCAAudioElementKind", "Audio Element Kind")] {
            XCTAssertTrue(cpl.contains("<r1:\(property)>\(value)</r1:\(property)>"),
                          "the mirror drops \(property), which the OV's sound MXF sets to “\(value)”")
        }

        // easyDCP 10014: "GroupId is required for VF or Asset Package".
        XCTAssertTrue(pkl.contains("<GroupId>urn:uuid:"), "the VF's PKL carries no GroupId")

        // And the 429-16 recommendation.
        XCTAssertTrue(cpl.contains("<meta:ReleaseTerritory>001</meta:ReleaseTerritory>"),
                      "an INT release still omits ReleaseTerritory")
    }

    /// The OV half of the same delivery, which failed on the four properties
    /// alone (its CPL did carry an `MCASubDescriptors` element — the rewrap
    /// wrote the sound, so the mirror was captured; it was just incomplete).
    ///
    /// Rewrapping 11 GB of audio to prove it is not a test. Reading the labels
    /// back out of the rewrapped file is: the relay adopts a `Clone()` and
    /// serialises THAT, so if the properties are in the rewrapped MXF and the
    /// serialiser emits them, the CPL the same run wrote carries them.
    func testTheRewrappedOVSoundTrackStillNamesItsAudio() throws {
        let rewrapped = PrivateFixtures.fixture("feature-rewrapped-audio.mxf")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: rewrapped.path),
                      "the rewrapped OV is not mounted")

        let mirror = try XCTUnwrap(SMPTEMXFWriter.readMCASubDescriptors(rewrapped),
                                   "the rewrap must carry the source's labels across")
        for (property, value) in [("MCATitle", "Audio Title"),
                                  ("MCATitleVersion", "Audio Title Version"),
                                  ("MCAAudioContentKind", "Audio Content Kind"),
                                  ("MCAAudioElementKind", "Audio Element Kind")] {
            XCTAssertTrue(mirror.contains("<r1:\(property)>\(value)</r1:\(property)>"),
                          "\(property) survives the rewrap but not the mirror\n\(mirror)")
        }
        // 16 slots carrying a 5.1 mix: one soundfield group, six channels.
        XCTAssertEqual(
            mirror.components(separatedBy: "<r0:SoundfieldGroupLabelSubDescriptor>").count - 1, 1)
        XCTAssertEqual(
            mirror.components(separatedBy: "<r0:AudioChannelLabelSubDescriptor>").count - 1, 6)
    }
}

// MARK: - ST 429-16 ReleaseTerritory
//
// easyDCP's recommendation: "ReleaseTerritory shall be a human-readable text of
// the intended territory for release but is not set." Raised on every
// international delivery, because the ISDCF territory field for one is "INT"
// and INT was mapped to "omit the element".

final class ReleaseTerritoryTests: XCTestCase {

    /// RFC 5646 spells "the world" as the UN M.49 region code 001, which is
    /// what a validated easyDCP package carries for an INT release.
    func testInternationalBecomesTheWorldRegionCode() {
        XCTAssertEqual(
            DCPPackageWriter.CompositionMetadata.releaseTerritory(isdcf: "INT"), "001")
        XCTAssertEqual(
            DCPPackageWriter.CompositionMetadata.releaseTerritory(isdcf: "int"), "001",
            "the ISDCF field is case-insensitive in practice")
    }

    /// A country code is already a territory — pass it through untouched rather
    /// than normalising a value the operator chose.
    func testACountryCodePassesThrough() {
        XCTAssertEqual(DCPPackageWriter.CompositionMetadata.releaseTerritory(isdcf: "BE"), "BE")
        XCTAssertEqual(DCPPackageWriter.CompositionMetadata.releaseTerritory(isdcf: "FR"), "FR")
        XCTAssertEqual(DCPPackageWriter.CompositionMetadata.releaseTerritory(isdcf: "001"), "001")
    }

    /// Genuinely unknown stays absent. RDD 52 §8.6.1 signals "we do not know"
    /// by omitting the element, never by an empty one.
    func testUnknownStaysAbsent() {
        XCTAssertNil(DCPPackageWriter.CompositionMetadata.releaseTerritory(isdcf: nil))
        XCTAssertNil(DCPPackageWriter.CompositionMetadata.releaseTerritory(isdcf: ""))
        XCTAssertNil(DCPPackageWriter.CompositionMetadata.releaseTerritory(isdcf: "   "))
    }

    /// And it reaches the CPL, in the 429-16 metadata asset.
    func testItReachesTheCompositionMetadataAsset() throws {
        var picture = DCPAssetRef(kind: .picture, editRateNum: 24,
                                  intrinsicDuration: 48, duration: 48)
        picture.frameRateRaw = "24 1"
        picture.aspectRaw = "2048 858"
        var r = DCPPackageWriter.Request(
            packageName: "P", standard: .smpte,
            sourceComposition: DCPComposition(standard: .smpte, title: "T",
                                              reels: [DCPReel(picture: picture)]),
            versions: [DCPPackageWriter.SubtitleVersion(cplName: "C", reels: [])],
            frameRate: .fps24,
            metadata: DCPPackageWriter.CompositionMetadata(
                fullContentTitle: "T",
                releaseTerritory: DCPPackageWriter.CompositionMetadata
                    .releaseTerritory(isdcf: "INT"),
                pictureWidth: 2048, pictureHeight: 858))
        r.mediaMode = .reference
        r.profile = .smpteBv21

        let cpl = DCPPackageWriter.buildCPL(request: r, cplName: "C", cplUUID: UUID(),
                                            subtitleRefs: [nil])
        XCTAssertTrue(cpl.contains("<meta:ReleaseTerritory>001</meta:ReleaseTerritory>"), cpl)
    }
}
