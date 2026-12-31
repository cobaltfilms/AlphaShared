import XCTest
import AlphaSubCore
import AlphaSubDCPRead
import AlphaSubRender
@testable import AlphaSubVideoExport

/// When a reel carries a subtitle placed in the reel editor, Export Video
/// hides its Mode picker and says those assignments are exported. They are
/// burned in — also by a preset whose own default is "none" or a sidecar.
///
/// The job used to be built from the preset BEFORE the mode was forced to
/// burn-in, so the mode only reached the copy the queue row is written from:
/// the row read "ProRes 422 LT · MOV · burn-in" over a file with no subtitle
/// in it. Every master went that way, and every preset that defaults to a
/// sidecar (no sidecar was written either).
///
/// A preset that embeds a subtitle track is left as it was: it embedded its
/// track then and does now. Only its row changes, which said "burn-in" too.
@MainActor
final class ReelSubtitleExportModeTests: XCTestCase {

    /// One 10-second reel at 24 fps, its picture not on disk: the job is
    /// prepared, never run.
    private func composition(assigning trackID: UUID?) -> DCPComposition {
        var comp = DCPComposition(standard: .smpte, title: "Film",
                                  editRateNum: 24, editRateDen: 1)
        let picture = DCPAssetRef(kind: .picture, editRateNum: 24,
                                  intrinsicDuration: 240, duration: 240)
        comp.reels = [DCPReel(picture: picture)]
        if let trackID {
            comp.reels[0].subtitle = .projectSubtitle(trackID: trackID, editRateNum: 24,
                                                      duration: 240)
        }
        return comp
    }

    private func track() -> Track {
        var t = Track(id: UUID(), name: "FR", language: "fr")
        t.frameRate = .fps24
        t.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                                endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                                textBlocks: [TextBlock(plainText: "Bonjour")])]
        return t
    }

    /// The job Export… would queue for `preset`, as the panel is when that
    /// preset has just been chosen.
    private func job(_ preset: ExportPreset, reelSubtitle: Bool,
                     panelMode: SubtitleMode? = nil) throws -> VideoExportJob {
        let t = track()
        let model = VideoExportModel()
        model.selectPreset(preset)
        if let panelMode { model.subtitleMode = panelMode }
        let input = VideoExportInput(dcpComposition: composition(assigning: reelSubtitle ? t.id : nil),
                                     tracks: [t])
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("never-written-\(UUID().uuidString).mov")
        return try XCTUnwrap(model.prepareJob(input: input, outputURL: output),
                             "\(preset.id): nothing was prepared").job
    }

    /// What the engine asks before it draws a subtitle into a frame
    /// (`VideoExportEngine.runDCP`).
    private func engineBurnsIn(_ job: VideoExportJob) -> Bool {
        job.preset.subtitleDefault == .burnIn && job.burnInTrack != nil
    }

    func testAMasterPresetBurnsInTheReelsSubtitles() throws {
        let preset = try XCTUnwrap(PresetCatalog.builtIn.first { $0.id == "prores-422lt" })
        XCTAssertEqual(preset.subtitleDefault, SubtitleMode.none, "the case needs a preset that defaults to none")

        let job = try job(preset, reelSubtitle: true)

        XCTAssertEqual(job.preset.subtitleDefault, .burnIn,
                       "the engine renders from the job's preset: it has to say burn-in")
        XCTAssertEqual(job.burnInTrack?.subtitles.count, 1)
        XCTAssertTrue(engineBurnsIn(job))
    }

    private func embedsATrack(_ preset: ExportPreset) -> Bool {
        if case .soft = preset.subtitleDefault { return true }
        return false
    }

    /// Every built-in preset that does not embed a track, not only the
    /// masters: a default of "sidecar" left the job without burn-in just the
    /// same. And nothing besides the burn-in: with the picker hidden, no
    /// sidecar of the preset's own.
    func testEveryPresetThatEmbedsNoTrackBurnsInTheReelsSubtitles() throws {
        let presets = PresetCatalog.builtIn.filter { !embedsATrack($0) }
        XCTAssertTrue(presets.contains { $0.subtitleDefault == SubtitleMode.none })
        XCTAssertTrue(presets.contains { if case .sidecar = $0.subtitleDefault { return true } else { return false } })
        for preset in presets {
            let job = try job(preset, reelSubtitle: true)
            XCTAssertTrue(engineBurnsIn(job), "\(preset.id): no burn-in")
            XCTAssertTrue(job.sidecarTracks.isEmpty, "\(preset.id): a sidecar besides the burn-in")
            XCTAssertTrue(job.softSubTracks.isEmpty, "\(preset.id): an embedded track besides the burn-in")
            XCTAssertNil(job.captionTrack, "\(preset.id): a caption track besides the burn-in")
        }
    }

    /// The presets that embed a track are untouched by a reel assignment:
    /// the same mode and the same tracks as without one. The MKV archive
    /// copies its video — forced to burn-in it would draw nothing and embed
    /// nothing.
    func testAPresetThatEmbedsATrackGoesOnEmbeddingIt() throws {
        let presets = PresetCatalog.builtIn.filter(embedsATrack)
        XCTAssertEqual(Set(presets.map(\.id)), ["qt-qc-c608", "mkv-archival", "mp4-movtext"],
                       "a new embedding preset: decide what it does with a reel assignment")
        for preset in presets {
            let with = try job(preset, reelSubtitle: true)
            let without = try job(preset, reelSubtitle: false)
            XCTAssertEqual(with.preset.subtitleDefault, preset.subtitleDefault, preset.id)
            XCTAssertEqual(with.preset.copyVideo, without.preset.copyVideo, preset.id)
            XCTAssertEqual(with.softSubTracks.map(\.name), without.softSubTracks.map(\.name), preset.id)
            XCTAssertEqual(with.captionTrack?.name, without.captionTrack?.name, preset.id)
            XCTAssertFalse(engineBurnsIn(with), preset.id)
            XCTAssertTrue(VideoExportModel.jobDetail(for: with).contains("embedded"),
                          "\(preset.id): the row is \"\(VideoExportModel.jobDetail(for: with))\"")
        }
        let archive = try job(XCTUnwrap(presets.first { $0.id == "mkv-archival" }), reelSubtitle: true)
        XCTAssertEqual(archive.softSubTracks.count, 1, "the archive carries its subtitle track")
        let captions = try job(XCTUnwrap(presets.first { $0.id == "qt-qc-c608" }), reelSubtitle: true)
        XCTAssertNotNil(captions.captionTrack)
    }

    func testTheModeAJobIsRenderedWith() {
        typealias M = VideoExportModel
        // No reel assignment: the panel's choice, whatever it is.
        for mode in [SubtitleMode.none, .burnIn, .sidecar(.srt), .soft(.srt), .soft(.cea608)] {
            XCTAssertEqual(M.jobSubtitleMode(panelMode: mode, reelSubtitles: false), mode)
        }
        // A reel assignment: burned in, unless the preset embeds a track.
        XCTAssertEqual(M.jobSubtitleMode(panelMode: .none, reelSubtitles: true), .burnIn)
        XCTAssertEqual(M.jobSubtitleMode(panelMode: .sidecar(.srt), reelSubtitles: true), .burnIn)
        XCTAssertEqual(M.jobSubtitleMode(panelMode: .burnIn, reelSubtitles: true), .burnIn)
        XCTAssertEqual(M.jobSubtitleMode(panelMode: .soft(.movText), reelSubtitles: true), .soft(.movText))
        XCTAssertEqual(M.jobSubtitleMode(panelMode: .soft(.cea608), reelSubtitles: true), .soft(.cea608))
        XCTAssertEqual(M.jobSubtitleMode(panelMode: .soft(.srt), reelSubtitles: true), .soft(.srt))
    }

    /// The row is written from the job the engine gets, so the two cannot
    /// part again: it says "burn-in" exactly when the engine will burn in.
    func testTheQueueRowSaysBurnInExactlyWhenTheFileWillHoldIt() throws {
        for preset in PresetCatalog.builtIn {
            for reelSubtitle in [true, false] {
                let job = try job(preset, reelSubtitle: reelSubtitle)
                let row = VideoExportModel.jobDetail(for: job)
                XCTAssertEqual(row.contains("burn-in"), engineBurnsIn(job),
                               "\(preset.id), reel subtitle \(reelSubtitle): the row is \"\(row)\"")
            }
        }
    }

    /// Without a reel assignment nothing changes: the panel's Mode decides.
    func testWithoutAReelSubtitleThePanelsModeStands() throws {
        let preset = try XCTUnwrap(PresetCatalog.builtIn.first { $0.id == "prores-422lt" })

        let asChosen = try job(preset, reelSubtitle: false)
        XCTAssertEqual(asChosen.preset.subtitleDefault, SubtitleMode.none)
        XCTAssertNil(asChosen.burnInTrack)

        let burnIn = try job(preset, reelSubtitle: false, panelMode: .burnIn)
        XCTAssertEqual(burnIn.preset.subtitleDefault, .burnIn)
        XCTAssertEqual(burnIn.burnInTrack?.name, "FR")

        let sidecar = try job(preset, reelSubtitle: false, panelMode: .sidecar(.srt))
        XCTAssertEqual(sidecar.preset.subtitleDefault, .sidecar(.srt))
        XCTAssertNil(sidecar.burnInTrack)
        XCTAssertEqual(sidecar.sidecarTracks.count, 1)
    }
}
