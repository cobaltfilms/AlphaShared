import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// Covers the per-reel subtitle authoring added to the reel editor: single-reel
/// slicing, the DCPAssetRef subtitle-source model, and the writer's absent /
/// MXF-passthrough reel markers. Pure logic only (no UI, no AppKit).
final class PerReelSubtitleTests: XCTestCase {

    private func cue(_ text: String, start: Double, end: Double) -> Subtitle {
        Subtitle(startTime: Timecode.fromSeconds(start, frameRate: .fps24),
                 endTime: Timecode.fromSeconds(end, frameRate: .fps24),
                 textBlocks: [TextBlock(plainText: text)])
    }

    /// A 4-second composition-timeline track: A wholly in reel 0, B wholly in
    /// reel 1, C straddling the 2 s boundary.
    private func straddlingTrack() -> Track {
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            cue("A", start: 0.5, end: 1.5),
            cue("C", start: 1.5, end: 2.5),   // crosses reel boundary at 2.0 s
            cue("B", start: 2.5, end: 3.5),
        ]
        return track
    }

    // MARK: sliceReel

    func testSliceReelZeroTakesLeadingCuesAndSplitsBoundaryCue() {
        let reelDurations = [48, 48]   // 2 s each at 24 fps
        let reel0 = ReelMapper.sliceReel(track: straddlingTrack(),
                                         reelDurations: reelDurations,
                                         editRate: 24, reelIndex: 0)
        // A (whole) + C (first half).
        XCTAssertEqual(reel0.track.subtitles.count, 2)
        XCTAssertEqual(reel0.track.subtitles.first?.plainText, "A")
        // A stays reel-local 0.5–1.5.
        XCTAssertEqual(reel0.track.subtitles[0].startTime.seconds, 0.5, accuracy: 0.05)
        // C is clipped at the reel end (2.0 s → local 2.0) and flagged.
        XCTAssertEqual(reel0.track.subtitles[1].endTime.seconds, 2.0, accuracy: 0.05)
        XCTAssertEqual(reel0.warnings.count, 1)
    }

    func testSliceReelOneRebasesToReelLocalTime() {
        let reelDurations = [48, 48]
        let reel1 = ReelMapper.sliceReel(track: straddlingTrack(),
                                         reelDurations: reelDurations,
                                         editRate: 24, reelIndex: 1)
        // C (second half) + B (whole).
        XCTAssertEqual(reel1.track.subtitles.count, 2)
        // C second half: composition 2.0–2.5 → reel-local 0.0–0.5.
        XCTAssertEqual(reel1.track.subtitles[0].startTime.seconds, 0.0, accuracy: 0.05)
        // B: composition 2.5–3.5 → reel-local 0.5–1.5.
        XCTAssertEqual(reel1.track.subtitles[1].plainText, "B")
        XCTAssertEqual(reel1.track.subtitles[1].startTime.seconds, 0.5, accuracy: 0.05)
        XCTAssertEqual(reel1.track.subtitles[1].endTime.seconds, 1.5, accuracy: 0.05)
    }

    func testSliceReelMatchesSplitIntoReelsForSameIndex() {
        let reelDurations = [48, 48]
        let track = straddlingTrack()
        let all = ReelMapper.splitIntoReels(track: track,
                                            reelDurations: reelDurations, editRate: 24)
        for index in reelDurations.indices {
            let one = ReelMapper.sliceReel(track: track, reelDurations: reelDurations,
                                           editRate: 24, reelIndex: index)
            XCTAssertEqual(one.track.subtitles.map(\.plainText),
                           all[index].track.subtitles.map(\.plainText),
                           "sliceReel(\(index)) must equal splitIntoReels[\(index)]")
        }
    }

    func testSliceReelOutOfRangeReturnsEmpty() {
        let reel = ReelMapper.sliceReel(track: straddlingTrack(),
                                        reelDurations: [48], editRate: 24, reelIndex: 7)
        XCTAssertTrue(reel.track.subtitles.isEmpty)
    }

    // MARK: DCPAssetRef subtitle source

    func testProjectSubtitleFactory() {
        let trackID = UUID()
        let ref = DCPAssetRef.projectSubtitle(trackID: trackID, editRateNum: 24,
                                              duration: 100, language: "nl")
        XCTAssertEqual(ref.kind, .subtitle)
        XCTAssertEqual(ref.sourceTrackID, trackID)
        XCTAssertTrue(ref.isAuthored)
        XCTAssertEqual(ref.duration, 100)
        XCTAssertEqual(ref.subtitleSource, .projectTrack(trackID))
    }

    func testFileAndUnsetSubtitleSources() {
        var fileRef = DCPAssetRef(uuid: UUID(), kind: .subtitle,
                                  editRateNum: 24, intrinsicDuration: 10, duration: 10)
        fileRef.filePath = "/tmp/reel2_sub.mxf"
        XCTAssertEqual(fileRef.subtitleSource, .file("/tmp/reel2_sub.mxf"))

        let bare = DCPAssetRef(uuid: UUID(), kind: .subtitle,
                               editRateNum: 24, intrinsicDuration: 10, duration: 10)
        XCTAssertEqual(bare.subtitleSource, .unset)
        XCTAssertFalse(bare.isAuthored)
    }

    /// Old projects were serialized before sourceTrackID / isAuthored existed —
    /// decoding must not fail and must default to (nil, false).
    func testDecodesLegacyAssetRefWithoutNewFields() throws {
        let legacy = """
        {"uuid":"\(UUID().uuidString)","kind":"subtitle","editRateNum":24,
         "editRateDen":1,"intrinsicDuration":100,"entryPoint":0,"duration":100}
        """
        let ref = try JSONDecoder().decode(DCPAssetRef.self,
                                           from: Data(legacy.utf8))
        XCTAssertNil(ref.sourceTrackID)
        XCTAssertFalse(ref.isAuthored)
        XCTAssertEqual(ref.subtitleSource, .unset)
    }

    func testAuthoredFlagSurvivesRoundTrip() throws {
        let ref = DCPAssetRef.projectSubtitle(trackID: UUID(), editRateNum: 24, duration: 50)
        let data = try JSONEncoder().encode(ref)
        let back = try JSONDecoder().decode(DCPAssetRef.self, from: data)
        XCTAssertTrue(back.isAuthored)
        XCTAssertEqual(back.sourceTrackID, ref.sourceTrackID)
    }

    // MARK: ReelSubtitles markers

    func testAbsentMarker() {
        let r = DCPPackageWriter.ReelSubtitles.absent()
        XCTAssertTrue(r.isAbsent)
        XCTAssertNil(r.passthroughMXF)
    }

    func testPassthroughMarker() {
        let url = URL(fileURLWithPath: "/tmp/reel1_sub.mxf")
        let id = UUID()
        let r = DCPPackageWriter.ReelSubtitles.passthrough(mxf: url, assetUUID: id,
                                                           duration: 240, language: "fr")
        XCTAssertFalse(r.isAbsent)
        XCTAssertEqual(r.passthroughMXF, url)
        XCTAssertEqual(r.passthroughAssetUUID, id)
        XCTAssertEqual(r.passthroughDuration, 240)
    }

    // MARK: Empty reel-length subtitle track

    /// A reel-sized empty track survives slicing for a non-first reel (a cue
    /// parked at time 0 would slice away to nothing for reel 2), and its cue
    /// spans the reel's exact reel-local duration.
    func testReelTrackSurvivesSliceForSecondReel() {
        let reelDurations = [240, 240]   // reel 2 starts at edit unit 240
        let track = EmptySubtitleGenerator.makeReelTrack(
            language: "fr", frameRate: .fps24,
            startFrame: 240, durationFrames: 240)
        let reel1 = ReelMapper.sliceReel(track: track, reelDurations: reelDurations,
                                         editRate: 24, reelIndex: 1)
        XCTAssertEqual(reel1.track.subtitles.count, 1, "empty reel-2 asset must not be zero-cue")
        XCTAssertEqual(reel1.track.subtitles[0].startTime.totalFrames, 0)
        XCTAssertEqual(reel1.track.subtitles[0].endTime.totalFrames, 240,
                       "cue spans the reel's exact duration, reel-local")
    }

    func testTimeZeroPlaceholderWouldSliceAwayForSecondReel() {
        // Documents the bug the reel-sized track fixes: the old empty track
        // (cue at 0–1) has no cues once sliced to reel 2's window.
        let reelDurations = [240, 240]
        let old = EmptySubtitleGenerator.makeTrack(language: "fr", frameRate: .fps24)
        let reel1 = ReelMapper.sliceReel(track: old, reelDurations: reelDurations,
                                         editRate: 24, reelIndex: 1)
        XCTAssertTrue(reel1.track.subtitles.isEmpty)
    }

    // MARK: Writer integration (composition-driven per-reel subtitles)

    /// A track spanning two reels, sliced per reel (the "Import from Project"
    /// path), writes a valid multi-reel InterOp package: one subtitle XML per
    /// reel, each carrying that reel's cues.
    func testCompositionDrivenMultiReelInterOpWrites() throws {
        registerAllFormats()
        let outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-perreel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outputDir) }

        let reelDurations = [48, 48]
        let track = straddlingTrack()
        let reels = reelDurations.indices.map {
            ReelMapper.sliceReel(track: track, reelDurations: reelDurations,
                                 editRate: 24, reelIndex: $0)
        }
        let request = DCPPackageWriter.Request(
            packageName: "PerReel_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_IOP_OV",
            standard: .interop,
            versions: [DCPPackageWriter.SubtitleVersion(cplName: "PerReel", reels: reels)],
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        let files = try FileManager.default.subpathsOfDirectory(atPath: result.packageURL.path)
        let subXMLs = files.filter { $0.hasSuffix("_sub.xml") }
        XCTAssertEqual(subXMLs.count, 2, "one subtitle XML per reel")
    }

    /// An InterOp package can't carry an MXF-wrapped subtitle: a passthrough
    /// reel is skipped with a warning rather than producing a broken asset.
    func testInterOpPassthroughSkippedWithWarning() throws {
        registerAllFormats()
        let outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-perreel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outputDir) }

        // Reel 0 has a real project track; reel 1 references an MXF (invalid for
        // InterOp) — it must be skipped, leaving reel 0's subtitle intact.
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [cue("Reel one", start: 0.5, end: 1.5)]
        let reels: [DCPPackageWriter.ReelSubtitles] = [
            DCPPackageWriter.ReelSubtitles(track: track),
            .passthrough(mxf: URL(fileURLWithPath: "/nonexistent/reel2_sub.mxf"),
                         assetUUID: UUID(), duration: 48, language: "fr"),
        ]
        let request = DCPPackageWriter.Request(
            packageName: "PerReel_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_IOP_OV",
            standard: .interop,
            versions: [DCPPackageWriter.SubtitleVersion(cplName: "PerReel", reels: reels)],
            frameRate: .fps24)
        let result = try DCPPackageWriter.write(request, into: outputDir)

        XCTAssertTrue(result.warnings.contains { $0.localizedCaseInsensitiveContains("SMPTE") },
                      "InterOp passthrough should warn it needs a SMPTE package")
        let files = try FileManager.default.subpathsOfDirectory(atPath: result.packageURL.path)
        XCTAssertEqual(files.filter { $0.hasSuffix("_sub.xml") }.count, 1,
                       "only the non-passthrough reel emits a subtitle")
    }
}
