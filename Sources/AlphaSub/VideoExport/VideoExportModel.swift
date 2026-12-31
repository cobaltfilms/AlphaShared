import AVFoundation
import Foundation
import SwiftUI
import AlphaSubCore
import AlphaSubUI
import AlphaSubDCPRead
import AlphaSubDCPWrite
import AlphaSubDCPPlayback
import AlphaSubRender
import AlphaSubDCPExport
import AlphaSubColor

// MARK: - Export window state + job queue

/// State for the Export Video window: preset choice, per-job options, and a
/// serial queue driving `VideoExportEngine`. Whatever is open is snapshotted
/// into each job at enqueue time as a `VideoExportInput`, which is the only
/// thing here that ever knew what an application's document looked like —
/// and the reason both AlphaSUB and AlphaDCP can drive this one model.
@MainActor
public final class VideoExportModel: ObservableObject {

    public init() { Self.live.add(self) }

    // What quitting would lose (see `VideoExportQuitQuestion`). The models
    // alive in this process, one per open Export Video window, for the jobs
    // that wait; and the renders in progress on their own, because a render
    // goes on after its window, and so its model, are gone.
    private static let live = NSHashTable<VideoExportModel>.weakObjects()
    private static var rendering: [UUID: String] = [:]

    /// The file being rendered (the first by name when several queues run)
    /// and how many jobs wait, over every Export Video queue of this app.
    static func queueState() -> (running: String?, waiting: Int) {
        let waiting = live.allObjects.reduce(0) { $0 + $1.jobs.filter { $0.state.isWaiting }.count }
        return (rendering.values.sorted().first, waiting)
    }

    // Selection. Default to the broadcast workhorse, not the first catalog
    // entry (4444 XQ) — the heaviest flavor is a poor first-run default.
    @Published public var selectedPresetID: String = "prores-422hq"
    @Published public var searchText = ""
    public let userStore = AlphaSubRender.UserPresetStore.shared

    public var allPresets: [ExportPreset] { PresetCatalog.builtIn + userStore.presets }

    // Per-job options (reset to the preset's defaults when selection changes)
    @Published public var subtitleMode: SubtitleMode = .burnIn
    @Published public var burnInTrackIndex: Int = 0
    @Published public var sidecarTrackIndices: Set<Int> = []
    @Published public var panOffset: Double = 0
    /// Manual video bitrate in Mbps (H.264/HEVC only). Seeded from the
    /// preset; 0 = use the codec default.
    @Published public var bitrateMbps: Double = 0
    /// Output colour space override. nil follows the preset, which for a
    /// non-DCP source means "leave the source alone". Only the DCP path
    /// actually converts; for everything else this changes nothing, which is
    /// why the picker is only shown for a DCP.
    @Published public var colorSpaceOverride: ColorSpace?
    /// MKV: stream-copy the source video (true) or re-encode it (false).
    @Published public var copyVideo = true
    @Published public var bitcEnabled = false
    @Published public var bitcPosition: BITCOptions.Position = .top
    @Published public var watermarkEnabled = false
    @Published public var watermarkText = ""
    @Published public var watermarkOpacity = 0.25
    @Published public var watermarkVertical: WatermarkOptions.VerticalPlacement = .middle
    @Published public var watermarkHorizontal: WatermarkOptions.HorizontalPlacement = .center
    /// Queue-only mode: jobs wait until the user starts the queue.
    @Published public var queuePaused = false

    /// The sound of a DCP export: its 5.1 as it is, or the stereo fold-down.
    /// A master preset starts on the 5.1 and every other on the fold-down
    /// (`selectPreset`); the first preset shown is a master. Followed only
    /// where `offersSurround` says the 5.1 can be had.
    @Published public var dcpSound: DCPExportSound = .surround51
    /// How many channels the sound files of a composition hold, once read
    /// (`refreshSound`); 0 when there is no sound or it cannot be read.
    @Published private var soundChannels: [String: Int] = [:]

    /// Which composition to export from a multi-CPL package. nil follows the
    /// package's first, which is what every export did before the choice
    /// existed — so a single-CPL job behaves exactly as it always has.
    @Published public var selectedCompositionUUID: UUID?

    /// A frame of the source, for the burn-in preview to draw the marks over.
    /// nil when the source has no playable picture — a DCP's is decoded from
    /// JPEG2000 at export time and never lives in a file — in which case the
    /// preview falls back to a card.
    @Published public private(set) var previewBackdrop: CGImage?
    private var previewBackdropURL: URL?

    /// Pulls one frame, a little way in so it is not a black head. Cheap, done
    /// once per source, and failure is not worth reporting: the preview simply
    /// keeps the card.
    public func loadPreviewBackdrop(from url: URL?) async {
        guard previewBackdropURL != url else { return }
        previewBackdropURL = url
        previewBackdrop = nil
        guard let url else { return }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              track != nil else { return }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        let duration = (try? await asset.load(.duration)) ?? .zero
        let at = duration.seconds > 4 ? CMTime(seconds: 2, preferredTimescale: 600) : .zero
        guard let image = try? await generator.image(at: at).image else { return }
        guard previewBackdropURL == url else { return }   // source changed meanwhile
        previewBackdrop = image
    }

    // Queue
    @Published public private(set) var jobs: [QueuedJob] = []
    /// `isRunning` reads it, and the queue's header draws Start or Pause from
    /// `isRunning`. It said nothing when it changed, so the last thing the
    /// window heard of a queue was its last job done while this was still
    /// set: "Pause" stayed over a queue with nothing left in it (seen in
    /// AlphaDCP 1.6.17, 2026-12-31).
    private var runner: Task<Void, Never>? {
        willSet { objectWillChange.send() }
    }

    public struct QueuedJob: Identifiable {
        public enum State {
            case waiting
            case running(ExportProgress)
            case done(URL)
            case failed(String)
            case cancelled

            public var isWaiting: Bool { if case .waiting = self { return true } else { return false } }
        }
        public let id: UUID
        public var presetName: String
        public var outputURL: URL
        /// One-line technical summary shown in the queue (codec · raster ·
        /// bitrate · subtitle mode), computed at enqueue time.
        public var detail: String
        public var state: State = .waiting
        /// The actual work — video encode or DCP authoring. Reports progress and
        /// returns the produced output URL(s). Keeps the serial runner generic.
        public let run: @Sendable (@escaping @Sendable (ExportProgress) -> Void) async throws -> [URL]
        /// Optional post-success hook on the main actor (e.g. DCP auto-QC).
        public var onFinish: (@MainActor ([URL]) -> Void)?
        /// DCP jobs only: the produced package folder, offered as "Open in a
        /// new project" (a separate AlphaSub instance) once done. nil for
        /// video-encode jobs.
        public var dcpPackageURL: URL? = nil
    }

    public var selectedPreset: ExportPreset? {
        allPresets.first { $0.id == selectedPresetID }
    }

    /// Duplicates the selected preset into My Presets and selects the copy.
    public func duplicateSelected() {
        guard let preset = selectedPreset else { return }
        objectWillChange.send()
        let copy = userStore.duplicate(preset)
        selectPreset(copy)
    }

    public func deleteUserPreset(id: String) {
        objectWillChange.send()
        userStore.delete(id: id)
        if selectedPresetID == id, let first = PresetCatalog.builtIn.first {
            selectPreset(first)
        }
    }

    public func selectPreset(_ preset: ExportPreset) {
        selectedPresetID = preset.id
        subtitleMode = preset.subtitleDefault
        panOffset = 0
        bitcEnabled = preset.bitc
        watermarkEnabled = preset.watermark
        watermarkText = ""
        if preset.watermark {
            // The reference deliverables — Reference MOV and Reference MP4 —
            // are the presets that carry a watermark, and bottom right is where
            // one belongs on them: out of the frame's centre of interest, out
            // of the way of the timecode window at top or bottom centre, and
            // where a viewer's eye already goes for a burn-in. Centre-of-frame
            // is for a screener nobody is meant to enjoy watching.
            watermarkVertical = .bottom
            watermarkHorizontal = .right
        }
        bitrateMbps = preset.video.bitrateMbps ?? 0
        copyVideo = preset.copyVideo
        dcpSound = Self.defaultSound(for: preset)
    }

    // MARK: Sound of a DCP export

    /// A master is asked for to be worked on or kept: it starts on the
    /// DCP's own channels. A reference or a web file is for watching.
    nonisolated static func defaultSound(for preset: ExportPreset) -> DCPExportSound {
        refusesProxy(preset) ? .surround51 : .stereoMix
    }

    /// How many channels a surround export of a composition carries, or nil
    /// when it is offered in stereo only.
    ///
    /// Six, for a 5.1. The CPL's own statement decides when there is one
    /// ("51/L,R,C,LFE,Ls,Rs", in six slots or in the sixteen of RDD 52): a
    /// 7.1 keeps its rear surrounds in channels 11 and 12, and its first six
    /// are not a 5.1. With no statement — Interop — a file of exactly six
    /// channels is a 5.1; a wider one cannot be told from a 7.1 and is not
    /// guessed at.
    nonisolated static func surroundChannels(configuration: String?, sourceChannels: Int?) -> Int? {
        guard let sourceChannels, sourceChannels >= 6 else { return nil }
        if let configuration, let slash = configuration.firstIndex(of: "/") {
            return configuration[..<slash].trimmingCharacters(in: .whitespaces) == "51" ? 6 : nil
        }
        return sourceChannels == 6 ? 6 : nil
    }

    private static func soundKey(_ composition: DCPComposition) -> String {
        composition.uuid.uuidString + "|"
            + composition.reels.map { $0.sound?.filePath ?? "-" }.joined(separator: "|")
    }

    /// Reads how wide the composition's sound files are, once per composition
    /// and set of files, off the main actor: it runs ffprobe. The window asks
    /// when the chosen CPL changes; until the answer is in, `offersSurround`
    /// says no.
    public func refreshSound(for composition: DCPComposition?) async {
        guard let composition else { return }
        let key = Self.soundKey(composition)
        guard soundChannels[key] == nil else { return }
        let channels = await Task.detached(priority: .utility) {
            DCPMediaExtractor.soundChannelCount(of: composition)
        }.value
        // A width that could not be read is not kept: the volume may be
        // back the next time it is asked.
        if let channels { soundChannels[key] = channels }
    }

    /// True when an export of the CPL chosen in `input` with `preset` can
    /// carry the DCP's 5.1: the picture is decoded directly (the viewing
    /// proxy holds two channels and nothing else), the preset's sound is PCM
    /// in a QuickTime or MXF file, the sound files are in the DCP's channel
    /// order (`dcpSoundIsRouted`), and the composition is a 5.1 as far as
    /// can be told (`surroundChannels`).
    public func offersSurround(for input: VideoExportInput, preset: ExportPreset) -> Bool {
        guard let composition = input.composition(withUUID: selectedCompositionUUID) else { return false }
        return Self.offersSurround(
            directDecode: Self.grokAndPictureAvailable(composition: composition),
            routed: input.dcpSoundIsRouted, preset: preset,
            configuration: composition.metadata.mainSoundConfiguration,
            sourceChannels: soundChannels[Self.soundKey(composition)])
    }

    /// The rule itself, on what it is decided from.
    nonisolated static func offersSurround(directDecode: Bool, routed: Bool, preset: ExportPreset,
                                           configuration: String?, sourceChannels: Int?) -> Bool {
        guard directDecode, !routed else { return false }
        guard case .pcm24 = preset.audio, preset.container != .mkv, !preset.copyVideo else { return false }
        return surroundChannels(configuration: configuration, sourceChannels: sourceChannels) != nil
    }

    /// The 24-bit sound files this queue's jobs read, each held from the
    /// moment its job is queued until the job ends, is cancelled or is
    /// removed — and all of them given back when the queue itself goes, with
    /// its window, for the jobs that were still waiting.
    nonisolated let exportSounds = ExportSoundHolds()

    /// The sound a job is made with: the operator's choice where the 5.1 is
    /// on offer, the fold-down everywhere else.
    func jobSound(for input: VideoExportInput, preset: ExportPreset) -> DCPExportSound {
        offersSurround(for: input, preset: preset) ? dcpSound : .stereoMix
    }

    /// True for a preset that is not made from the 720p viewing proxy: a
    /// master — the Professional group, and a preset of the operator's own
    /// that keeps a master's codec. A reference or a web file made from the
    /// proxy is a smaller picture; a master made from it is not a master.
    nonisolated static func refusesProxy(_ preset: ExportPreset) -> Bool {
        switch preset.platform {
        case .professional: return true
        case .custom:
            // A copy keeps what its original was. A reference file carries a
            // watermark or a timecode window; a master carries neither, in a
            // ProRes or DNx codec.
            switch preset.video.codec {
            case .h264, .h265: return false
            default: return !(preset.watermark || preset.bitc)
            }
        default: return false
        }
    }

    /// The selected preset's codec takes a manual bitrate (H.264/HEVC).
    public var supportsBitrateOverride: Bool {
        switch selectedPreset?.video.codec {
        case .h264, .h265: return true
        default: return selectedPreset?.container == .mkv && !copyVideo
        }
    }

    /// True when the direct DCP decode path (Grok JPEG2000) will be used for
    /// exports on this machine — drives the Source caption in the export
    /// window. Apple Silicon + Grok available + a DCP composition is loaded.
    public var usesDirectDCPDecode: Bool {
        #if arch(arm64)
        return GrokDecoder().isAvailable
        #else
        return false
        #endif
    }

    /// Hides the vertical and square social presets. Set by a host that has no
    /// use for them — AlphaDCP masters for cinema screens.
    ///
    /// A filter at the point of display, NOT a second catalogue. The bitrate,
    /// GOP and faststart numbers in `PresetCatalog` are platform-research
    /// artifacts and there must be exactly one copy of them; a fork would
    /// drift the moment one side learned something the other did not. The
    /// vertical types stay in the type system too, simply unused.
    @Published public var excludesVerticalPresets = false

    /// Rasters that only make sense on a phone.
    private static let verticalAspects: Set<AspectVariant> = [.v9x16, .square1x1, .v4x5]

    /// Presets grouped for the sidebar, honouring the search field.
    public var groupedPresets: [(platform: PresetPlatform, presets: [ExportPreset])] {
        var all: [ExportPreset]
        if searchText.isEmpty {
            all = allPresets
        } else {
            all = allPresets.filter {
                $0.name.localizedCaseInsensitiveContains(searchText)
                    || $0.platform.displayName.localizedCaseInsensitiveContains(searchText)
            }
        }
        if excludesVerticalPresets {
            all = all.filter { !Self.verticalAspects.contains($0.aspect) }
        }
        var order: [PresetPlatform] = []
        var buckets: [PresetPlatform: [ExportPreset]] = [:]
        for p in all {
            if buckets[p.platform] == nil { order.append(p.platform) }
            buckets[p.platform, default: []].append(p)
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }

    // MARK: Enqueue

    /// Builds a job from the current document state and queues it.
    /// `startImmediately: false` stacks the job without running (batch mode);
    /// the user starts the queue explicitly. `startImmediately: true` is
    /// Export…: the queue runs from the moment it is pressed, the jobs that
    /// waited first.
    public func enqueue(input: VideoExportInput, outputURL: URL, startImmediately: Bool = true) {
        // Held or let go when the button is pressed, not when the job is
        // ready: the job may be added after a wait (below), and a Pause or
        // an Add to Queue pressed during that wait is the later word.
        if startImmediately { startQueue() } else { queuePaused = true }
        // The job's sound is decided from how wide the DCP's sound is. On a
        // slow volume that may not be read yet when Export… is pressed, and
        // a master queued then went out in stereo without a word.
        guard let composition = input.composition(withUUID: selectedCompositionUUID),
              soundChannels[Self.soundKey(composition)] == nil else {
            return addJob(input: input, outputURL: outputURL)
        }
        Task {
            await refreshSound(for: composition)
            addJob(input: input, outputURL: outputURL)
        }
    }

    /// A job as it is queued, with what its run needs to know about the DCP.
    struct PreparedJob {
        var job: VideoExportJob
        /// The CPL being exported; nil for a video file.
        var composition: DCPComposition?
        var useDirectDCP: Bool
        var proxyToBuild: DCPComposition?
    }

    /// Builds the job from the panel's state; nil when there is nothing to
    /// export. Internal rather than private: what is decided here — above all
    /// the subtitle mode the job is rendered with — is what the file will
    /// hold, and a test has to be able to read it.
    func prepareJob(input: VideoExportInput, outputURL: URL) -> PreparedJob? {
        guard let preset = selectedPreset else { return nil }
        // DCP timelines: videoURL is the extracted audio WAV (the real-time
        // Grok picture never lives in a playable file). Two export paths:
        //
        //   • Direct decode (arm64 + Grok): decode JPEG2000 frame-by-frame
        //     through DCPFrameSource — the same engine real-time playback uses.
        //     Multi-reel and encrypted packages work natively. No proxy.
        //   • Proxy (Intel / no Grok): build a 720p H.264 proxy first, then
        //     encode from it. Single-reel plaintext only; fails clearly otherwise.
        // The operator's chosen CPL, not whichever the reader listed first.
        let dcpComposition = input.composition(withUUID: selectedCompositionUUID)
        let cachedProxy = dcpComposition.flatMap { DCPMediaExtractor.cachedProxyURL(for: $0) }
        let wavURL = input.mediaURL
        let proxyToBuild: DCPComposition? = (dcpComposition != nil && cachedProxy == nil)
            ? dcpComposition : nil

        // Direct-decode eligibility: Apple Silicon + Grok available + a DCP
        // composition with at least one picture asset. The adapter is built
        // inside the run closure (it's async) and falls back to the proxy
        // path if construction fails (e.g. Grok binary disappeared).
        let useDirectDCP = dcpComposition != nil
            && Self.grokAndPictureAvailable(composition: dcpComposition)

        // A DCP job supplies its own source from inside the run closure: direct
        // decode extracts the audio WAV there, and the proxy path builds the
        // file it will read. `VideoExportInput.isExportable` — and so the
        // Export… and Add to Queue buttons — deliberately accept a composition
        // that has neither yet, so demanding one HERE dropped the job on the
        // floor: the save panel had already asked where to put the file, and
        // then nothing was queued and nothing was said. A missing source is
        // only really missing when no DCP path will produce one.
        let dcpSuppliesSource = useDirectDCP || proxyToBuild != nil
        guard let sourceURL = cachedProxy ?? wavURL
                ?? (dcpSuppliesSource ? Self.pendingDCPSource : nil) else { return nil }

        // Composition-driven subtitles: the reel editor's per-reel assignments
        // drive the export, burned in, and the panel's Mode and Track pickers
        // are hidden. Decided HERE, before the job is built: the job carries
        // its preset and the engine renders from the job's. It used to be set
        // on the local copy after the job had been made, so only the queue row
        // heard of it — "burn-in" over a file with no subtitle in it, for
        // every preset whose own default is none or a sidecar.
        let reelSubtitles = Self.hasReelAssignedSubtitles(dcpComposition)
        let mode = Self.jobSubtitleMode(panelMode: subtitleMode, reelSubtitles: reelSubtitles)

        var effective = preset
        effective.subtitleDefault = mode
        if preset.container == .mkv {
            effective.copyVideo = copyVideo
            if !copyVideo {
                // Re-encode MKV: H.264 at the chosen bitrate.
                effective.video = .h264(bitrateMbps > 0 ? bitrateMbps : 10)
            }
        }
        switch effective.video.codec {
        case .h264, .h265:
            if bitrateMbps > 0 { effective.video.bitrateMbps = bitrateMbps }
        default:
            break
        }
        if let colorSpaceOverride { effective.colorSpace = colorSpaceOverride }

        var job = VideoExportJob(sourceURL: sourceURL, outputURL: outputURL, preset: effective)
        let tracks = input.tracks

        // Reel-assigned subtitles: merge every reel's authored track into one
        // composition-timeline track (the reel editor is the source of truth).
        // The branches below read `mode`, the one the job is rendered with.
        if reelSubtitles, let comp = dcpComposition {
            job.burnInTrack = Self.mergedReelBurnInTrack(composition: comp, tracks: tracks)
        } else if case .burnIn = mode, tracks.indices.contains(burnInTrackIndex) {
            job.burnInTrack = tracks[burnInTrackIndex]
        }
        if case .sidecar = mode {
            let indices = sidecarTrackIndices.isEmpty ? [burnInTrackIndex] : Array(sidecarTrackIndices)
            job.sidecarTracks = indices.sorted().compactMap { tracks.indices.contains($0) ? tracks[$0] : nil }
        }
        if case .soft(.cea608) = mode, tracks.indices.contains(burnInTrackIndex) {
            job.captionTrack = tracks[burnInTrackIndex]
        }
        if case .soft(let kind) = mode, kind != .cea608 {
            // MKV embeds every non-empty track by default (archival); other
            // containers carry the selected track.
            if job.preset.container == .mkv && sidecarTrackIndices.isEmpty {
                job.softSubTracks = tracks.filter { !$0.subtitles.isEmpty }
            } else {
                let indices = sidecarTrackIndices.isEmpty ? [burnInTrackIndex] : Array(sidecarTrackIndices)
                job.softSubTracks = indices.sorted().compactMap {
                    tracks.indices.contains($0) ? tracks[$0] : nil
                }
            }
        }
        // The burn-in track's own appearance wins over the job-wide one: a DCP
        // subtitle asset states how a projector draws it, and a reference file
        // that ignores that is not a reference to anything.
        job.appearance = input.appearance(forTrackID: job.burnInTrack?.id)
        // A track that came out of a package is drawn the package's way, with
        // the CPL's picture areas — the same inputs the player uses, so the
        // reference file and the viewer cannot disagree.
        job.dcpOverlayStyle = input.dcpOverlayStyle(forTrackID: job.burnInTrack?.id)
            ?? Self.mergedTrackDCPStyle(composition: dcpComposition, input: input)
        job.storedPictureSize = input.storedPictureSize
        job.activePictureSize = input.activePictureSize
        job.display = input.display
        job.activeInsets = input.activeInsets
        job.timecodeOffset = input.timecodeOffset
        job.panOffset = panOffset
        if bitcEnabled { job.bitc = BITCOptions(position: bitcPosition) }
        if watermarkEnabled {
            job.watermark = WatermarkOptions(
                text: watermarkText.isEmpty ? WatermarkOptions().text : watermarkText,
                opacity: watermarkOpacity,
                vertical: watermarkVertical,
                horizontal: watermarkHorizontal)
        }
        // The DCP's 5.1 or the fold-down, and where the picture comes from:
        // both are in the file, so both are in the job and in its row.
        job.dcpSound = jobSound(for: input, preset: effective)
        job.rendersFromProxy = dcpComposition != nil && !useDirectDCP

        return PreparedJob(job: job, composition: dcpComposition,
                           useDirectDCP: useDirectDCP, proxyToBuild: proxyToBuild)
    }

    /// True when a reel of `composition` carries a subtitle placed in the reel
    /// editor: those assignments then decide the export's subtitles and the
    /// panel offers no mode. The window asks this too, of the same CPL the
    /// job is made from — it used to look at the package's first CPL, and so
    /// could show a Mode picker for a job that was not going to follow it.
    public static func hasReelAssignedSubtitles(_ composition: DCPComposition?) -> Bool {
        composition?.reels.contains { $0.subtitle?.isAuthored == true } ?? false
    }

    /// The subtitle mode a job is rendered with.
    ///
    /// Without reel-assigned subtitles it is the panel's. With them the panel
    /// shows no picker, so `panelMode` is only the preset's own default, and
    /// the reels' assignments are burned in — except for a preset that embeds
    /// a subtitle track (mov_text, CEA-608, the MKV archive): that one goes on
    /// embedding, as it always did. Burning in over it would change what such
    /// a file is, and the MKV archive copies its video and cannot draw at all.
    static func jobSubtitleMode(panelMode: SubtitleMode, reelSubtitles: Bool) -> SubtitleMode {
        guard reelSubtitles else { return panelMode }
        if case .soft = panelMode { return panelMode }
        return .burnIn
    }

    /// The stereo mix a direct-decode export takes its sound from, extracted
    /// now unless the cache holds it; nil when the composition has no sound
    /// track. 24 bits, like the 5.1: the mix used to be the 16-bit file the
    /// player listens to, so a master's 24-bit stereo track had its low
    /// eight bits empty. The fold-down is the player's own, summed from the
    /// DCP's 24-bit samples.
    ///
    /// A composition that declares no sound track has nothing to extract,
    /// and that is no failure of the direct decode. The extractor's refusal
    /// used to be caught with every real error, and the job fell back to the
    /// 720p viewing proxy without a word: a ProRes master of a 2K picture
    /// came out 1365×720 under a panel that said "No proxy". Such a
    /// composition is exported silent, at the picture's own size.
    ///
    /// Only that case. A sound track that is declared and not in the package
    /// (a Version File without its Original Version) is still a refusal, as
    /// it was: its sound exists and this export would not have it. And only
    /// when every reel's picture is on disk — the decode strings together
    /// the pictures it finds, so with one missing it would write a shorter
    /// film and call it done.
    ///
    /// Internal rather than private so a test can hold it to that.
    nonisolated static func ensureStereoMixAudio(for composition: DCPComposition,
                                                 contentKeys: [UUID: Data]) async throws -> URL? {
        if let cached = DCPMediaExtractor.cachedAudioURL(for: composition, bitsPerSample: 24) {
            return cached
        }
        let extractor = DCPMediaExtractor()
        extractor.contentKeys = contentKeys
        do {
            return try await Self.cancellable(extractor) {
                try extractor.extractAudio(composition: composition, bitsPerSample: 24)
            }
        } catch DCPMediaExtractor.ExtractError.noSoundTrack
                    where composition.reels.allSatisfy({ $0.picture?.filePath != nil }) {
            // Nothing to extract: the export has no sound track.
            return nil
        }
    }

    /// The sound file a direct-decode job of `composition` reads: the six
    /// channels or the stereo mix, at 24 bits. Both are made for exports
    /// alone — the player has 16-bit files of its own — so the queue removes
    /// them when no job needs them any more (`ExportSoundLease`).
    nonisolated static func exportSoundURL(for composition: DCPComposition,
                                           sound: DCPExportSound) -> URL {
        switch sound {
        case .surround51:
            return DCPMediaExtractor.discreteAudioCacheURL(
                for: composition, channelLimit: DCPExportSound.surround51.channelCount, bitsPerSample: 24)
        case .stereoMix:
            return DCPMediaExtractor.audioCacheURL(for: composition, bitsPerSample: 24)
        }
    }

    /// The six channels of the composition's 5.1 as one WAV, L R C LFE Ls
    /// Rs, extracted now unless the cache holds it. 24 bits, the DCP's own:
    /// the 16-bit file the player is fed from would cost a master the eight
    /// low bits of every sample, inside a track that says 24.
    nonisolated static func ensureSurroundAudio(for composition: DCPComposition,
                                                contentKeys: [UUID: Data]) async throws -> URL {
        let channels = DCPExportSound.surround51.channelCount
        if let cached = DCPMediaExtractor.cachedDiscreteAudioURL(for: composition, channelLimit: channels,
                                                                 bitsPerSample: 24) {
            return cached
        }
        let extractor = DCPMediaExtractor()
        extractor.contentKeys = contentKeys
        return try await Self.cancellable(extractor) {
            try extractor.extractDiscreteAudio(composition: composition, channelLimit: channels,
                                               bitsPerSample: 24)
        }
    }

    /// Runs an extraction off the caller's thread and stops it when the job
    /// is cancelled. A detached task does not hear of its caller's
    /// cancellation: Cancel did nothing until the whole sound of a feature
    /// had been read, and the queue stood behind it.
    nonisolated private static func cancellable<T: Sendable>(
        _ extractor: DCPMediaExtractor,
        _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated, operation: work).value
        } onCancel: {
            extractor.cancel()
        }
    }

    /// The direct decode strings together the pictures it finds. With a
    /// reel's picture missing — a Version File without its Original Version
    /// — it would write a shorter film under the sound of the whole one and
    /// call it done: refused here, in the extractor's own words for a
    /// picture that is not on disk.
    nonisolated static func requireEveryPicture(of composition: DCPComposition) throws {
        guard composition.reels.allSatisfy({ $0.picture?.filePath != nil }) else {
            throw DCPMediaExtractor.ExtractError.noAsset("picture")
        }
    }

    /// What a master's row says when the DCP's own frames cannot be had.
    struct MasterNeedsFullSize: LocalizedError {
        let reason: String
        init(because error: Error) { reason = error.localizedDescription }
        var errorDescription: String? {
            String(localized: "Not exported: this DCP could not be decoded at its own size, and a master is not made from the 720p viewing proxy. \(reason)")
        }
    }

    /// Why the DCP's own frames are not to be had, when that is known before
    /// the job runs: this Mac has no direct decode, or the decoder is not
    /// there, or no picture of the composition is on disk.
    nonisolated static func directDecodeObstacle() -> Error {
        #if arch(arm64)
        if !GrokDecoder().isAvailable { return GrokDecoder.DecodeError.grokMissing }
        return DCPMediaExtractor.ExtractError.noAsset("picture")
        #else
        return NeedsAppleSilicon()
        #endif
    }

    struct NeedsAppleSilicon: LocalizedError {
        var errorDescription: String? {
            String(localized: "Decoding a DCP at its own size needs a Mac with Apple silicon.")
        }
    }

    /// Internal rather than private: a test queues a job without running it.
    func addJob(input: VideoExportInput, outputURL: URL) {
        guard let prepared = prepareJob(input: input, outputURL: outputURL) else { return }
        let job = prepared.job
        let useDirectDCP = prepared.useDirectDCP
        let proxyToBuild = prepared.proxyToBuild
        let composition = prepared.composition

        // What the row says if the picture ends up coming from the proxy
        // after all: written now, shown by the run when it falls back.
        var fallen = job
        fallen.rendersFromProxy = true
        fallen.dcpSound = .stereoMix
        let fallenDetail = Self.jobDetail(for: fallen)
        let jobID = job.id
        let saysItFellBack: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in self?.setDetail(jobID, fallenDetail) }
        }

        // One preset from here on, the job's: the engine renders from it, so
        // the sidecar and the queue row are read from it too.
        let sidecarFormat: FormatID?
        if case .sidecar(let f) = job.preset.subtitleDefault { sidecarFormat = f } else { sidecarFormat = nil }
        let platform = job.preset.platform
        let run: @Sendable (@escaping @Sendable (ExportProgress) -> Void) async throws -> [URL] = { [job] progress in
            var job = job

            // A master is not made from the 720p viewing proxy, whatever the
            // reason the DCP's own frames are not to be had — known from the
            // start, as here, or found out below.
            if composition != nil, !useDirectDCP, Self.refusesProxy(job.preset) {
                throw MasterNeedsFullSize(because: Self.directDecodeObstacle())
            }

            // Direct decode (arm64 + Grok): build the adapter and set the job's
            // DCP source. The audio WAV is needed for the sink; if it hasn't
            // been extracted yet (the open flow may still be running), extract
            // it first — same as the proxy path does for its audio.
            if useDirectDCP, let comp = composition {
                let prepLabel = String(localized: "Preparing DCP direct decode")
                progress(ExportProgress(phase: .preparing, fraction: 0, fps: 0,
                                        framesWritten: 0, totalFrames: 0, label: prepLabel))
                do {
                    try Self.requireEveryPicture(of: comp)
                    let contentKeys = await Self.resolveContentKeys(for: comp)
                    // The sound the file will carry: the DCP's six channels,
                    // or the fold-down — or none, when there is none to have.
                    // Either way a 24-bit file of this export's own.
                    let sound: URL?
                    if job.dcpSound == .surround51 {
                        sound = try await Self.ensureSurroundAudio(for: comp, contentKeys: contentKeys)
                    } else {
                        sound = try await Self.ensureStereoMixAudio(for: comp, contentKeys: contentKeys)
                    }
                    // The preset picks the display space the DCP is decoded
                    // into; unset keeps the historical Rec.709.
                    let adapter = try await DCPExportSourceAdapter(
                        composition: comp, contentKeys: contentKeys,
                        colorSpace: job.preset.colorSpace ?? .rec709,
                        audio: sound)
                    job.dcpSource = adapter
                    // Point sourceURL at the WAV so FFmpegPipeSink reads audio
                    // from it (the native path opens its own reader).
                    if let wav = adapter.audioURL ?? DCPMediaExtractor.cachedAudioURL(for: comp) {
                        job.sourceURL = wav
                    }
                } catch {
                    // The DCP's own frames cannot be had. This used to fall
                    // back to the 720p viewing proxy without a word, for every
                    // preset: a master came out 720 lines high under a row
                    // that said nothing of it.
                    if Task.isCancelled { throw CancellationError() }
                    job.dcpSource = nil
                    // A master is not made from the proxy: it says why and stops.
                    if Self.refusesProxy(job.preset) {
                        throw MasterNeedsFullSize(because: error)
                    }
                    // Anything else is: a smaller picture with two channels,
                    // and a row that says so.
                    job.dcpSound = .stereoMix
                    job.rendersFromProxy = true
                    saysItFellBack()
                    if let proxyToBuild {
                        let proxyLabel = String(localized: "Building DCP viewing proxy")
                        progress(ExportProgress(phase: .preparing, fraction: 0, fps: 0,
                                                framesWritten: 0, totalFrames: 0, label: proxyLabel))
                        job.sourceURL = try await Task.detached(priority: .userInitiated) {
                            if let cached = DCPMediaExtractor.cachedProxyURL(for: comp) { return cached }
                            return try DCPMediaExtractor().generateProxy(composition: comp) { fraction in
                                progress(ExportProgress(phase: .preparing, fraction: fraction, fps: 0,
                                                        framesWritten: 0, totalFrames: 0, label: proxyLabel))
                            }
                        }.value
                    }
                }
            } else if let comp = proxyToBuild {
                let proxyLabel = String(localized: "Building DCP viewing proxy")
                progress(ExportProgress(phase: .preparing, fraction: 0, fps: 0,
                                        framesWritten: 0, totalFrames: 0, label: proxyLabel))
                job.sourceURL = try await Task.detached(priority: .userInitiated) {
                    // Another job may have built it while this one waited.
                    if let cached = DCPMediaExtractor.cachedProxyURL(for: comp) { return cached }
                    return try DCPMediaExtractor().generateProxy(composition: comp) { fraction in
                        progress(ExportProgress(phase: .preparing, fraction: fraction, fps: 0,
                                                framesWritten: 0, totalFrames: 0, label: proxyLabel))
                    }
                }.value
            }
            // The placeholder stands for "a DCP path will fill this in". If it
            // survives to here, neither did — fail loudly rather than asking the
            // engine to read a file that was never meant to exist.
            if job.sourceURL == Self.pendingDCPSource && job.dcpSource == nil {
                throw VideoExportError.sourceUnreadable(
                    String(localized: "The DCP's audio could not be extracted and no viewing proxy could be built."))
            }
            let engine = VideoExportEngine()
            try await engine.run(job) { progress($0) }
            if let sidecarFormat {
                try? SidecarEmitter.emit(tracks: job.sidecarTracks, format: sidecarFormat,
                                          besides: job.outputURL, platform: platform)
            }
            return [job.outputURL]
        }
        // The sound a direct decode will extract is this export's own, eight
        // gigabytes for a feature's 5.1: held from now, so that a job waiting
        // behind another of the same composition finds it still there, and
        // removed with the last job that needs it.
        if useDirectDCP, let composition {
            exportSounds.take(Self.exportSoundURL(for: composition, sound: job.dcpSound), for: job.id)
        }
        jobs.append(QueuedJob(id: job.id, presetName: job.preset.name, outputURL: outputURL,
                              detail: Self.jobDetail(for: job), run: run))
        if !queuePaused { pumpQueue() }
    }

    /// Stand-in `sourceURL` for a DCP job whose real source does not exist at
    /// the moment it is queued. Replaced inside the run closure by the
    /// extracted WAV or the freshly built proxy; the closure refuses to run if
    /// neither materialised, so this URL is never opened.
    static let pendingDCPSource = URL(fileURLWithPath: "/dev/null")

    // MARK: - DCP direct-decode helpers

    /// True when the direct decode path should be used: Apple Silicon with the
    /// Grok decoder available, and the composition has at least one picture
    /// asset on disk (or referenced — the reader opens the file).
    private static func grokAndPictureAvailable(composition: DCPComposition?) -> Bool {
        #if arch(arm64)
        guard GrokDecoder().isAvailable, let comp = composition else { return false }
        return comp.reels.contains { $0.picture?.filePath != nil }
        #else
        return false
        #endif
    }

    /// Builds a single composition-timeline burn-in track by merging every
    /// reel's authored subtitle assignment (project track slices, rebased
    /// onto the composition timeline). Cues from different reels are
    /// concatenated with their composition-timeline offsets preserved so the
    /// burn-in overlay lines up with the DCP picture. Returns nil if no reel
    /// has an authored subtitle.
    ///
    /// Internal rather than private: this decides which frame a burned-in
    /// subtitle is over, and it has to give the same answer as the timeline.

    /// The DCP look for a MERGED reel burn-in.
    ///
    /// `mergedReelBurnInTrack` builds a fresh Track to hold every reel's cues
    /// on one timeline, and a fresh Track has a fresh id — so looking the style
    /// up by the burn-in track's own id finds nothing, and a multi-reel DCP,
    /// which is most of them, quietly fell back to the viewer's compositor.
    /// Resolve it from the reels' own source tracks instead.
    ///
    /// The first reel that declares one wins. A package whose reels are styled
    /// differently cannot be drawn with one style anyway, and the player has
    /// the same limitation — agreeing with it is the point.
    static func mergedTrackDCPStyle(composition: DCPComposition?,
                                    input: VideoExportInput) -> DCPOverlayStyle? {
        guard let composition else { return nil }
        for reel in composition.reels {
            guard let sub = reel.subtitle, sub.isAuthored,
                  case .projectTrack(let id) = sub.subtitleSource,
                  let style = input.dcpOverlayStyle(forTrackID: id) else { continue }
            return style
        }
        return nil
    }

    static func mergedReelBurnInTrack(composition: DCPComposition,
                                      tracks: [Track]) -> Track? {
        let reelDurations = composition.reels.map(\.durationEditUnits)
        var merged = Track(name: "Reel subtitles", subtitles: [])
        merged.frameRate = FrameRate.closest(to: composition.editRate)
        var offset = 0.0
        for (reelIndex, reel) in composition.reels.enumerated() {
            let reelDuration = reelDurations.indices.contains(reelIndex)
                ? Double(reelDurations[reelIndex]) / composition.editRate : 0
            defer { offset += reelDuration }
            guard let sub = reel.subtitle, sub.isAuthored else { continue }
            guard case .projectTrack(let id) = sub.subtitleSource,
                  let track = tracks.first(where: { $0.id == id }) else { continue }
            // Reel-local tracks are already in the reel's own time base —
            // use them directly; composition-time tracks are sliced to the
            // reel's window. Both are then rebased to composition time by
            // adding the cumulative offset.
            //
            // `ReelTimebase` decides, because this burn-in has to agree with
            // the timeline it was spotted against. Asking the `dcp_reel_local`
            // metadata here instead meant a track handed over by AlphaDCP —
            // which carried no stamp of its own, only a reel naming it — was
            // sliced here while the timeline shifted it, so the burned-in
            // subtitles did not match the ones on screen.
            let sliced = ReelTimebase.isReelLocal(track, in: [composition])
                ? DCPPackageWriter.ReelSubtitles(track: track)
                : ReelMapper.sliceReel(track: track,
                                       reelDurations: reelDurations,
                                       editRate: composition.editRate,
                                       reelIndex: reelIndex)
            for cue in sliced.track.subtitles {
                var c = cue
                let fr = c.startTime.frameRate
                let compStart = c.startTime.seconds + offset
                let compEnd = c.endTime.seconds + offset
                c.startTime = Timecode(totalFrames: Int64((compStart * fr.value).rounded()),
                                        frameRate: fr)
                c.endTime = Timecode(totalFrames: Int64((compEnd * fr.value).rounded()),
                                     frameRate: fr)
                merged.subtitles.append(c)
            }
        }
        return merged.subtitles.isEmpty ? nil : merged
    }

    /// Re-resolves AES content keys for the composition at export time. The
    /// keys are not persisted in the document (they're secret); the open flow
    /// held them transiently. We re-discover from sibling `.keys.json` files
    /// and the keystore, matching by KeyId — the same resolution the import
    /// flow uses, conflicts included: a KeyId the key files disagree about
    /// and the essence cannot settle gets no key rather than the first one.
    private static func resolveContentKeys(for composition: DCPComposition) async -> [UUID: Data] {
        let neededKeyIDs = Set(composition.reels
            .flatMap { [$0.picture, $0.sound, $0.subtitle] }
            .compactMap { $0?.keyID })
        guard !neededKeyIDs.isEmpty else { return [:] }
        let sources = composition.packagePath.map {
            DCPPackageReader.discoverKeySources(near: URL(fileURLWithPath: $0))
        } ?? DCPContentKeyResolver.keystoreSources()
        return DCPContentKeyResolver.resolve(for: [composition], sources: sources).keys
    }

    /// Enqueues a DCP authoring job so it runs on the same serial queue as
    /// video exports. `write` performs the actual authoring (off the main
    /// actor) and reports (label, fraction) progress; `title`/`detail` are
    /// shown in the queue row; `onFinish` fires on the main actor with the
    /// produced package URL(s) (used for auto-QC + reveal).
    public func enqueueDCP(title: String, detail: String, outputURL: URL,
                    write: @escaping @Sendable (@escaping @Sendable (String, Double) -> Void) throws -> [URL],
                    onFinish: (@MainActor ([URL]) -> Void)? = nil) {
        let id = UUID()
        let run: @Sendable (@escaping @Sendable (ExportProgress) -> Void) async throws -> [URL] = { progress in
            try await Task.detached(priority: .userInitiated) {
                // Rewrap reports per FRAME (a feature = hundreds of thousands of
                // callbacks); coalesce to ~10 Hz so the main actor isn't flooded.
                let throttle = DCPProgressThrottle()
                return try write { label, fraction in
                    guard throttle.admit(label, fraction) else { return }
                    progress(ExportProgress(phase: .encoding, fraction: fraction, fps: 0,
                                            framesWritten: 0, totalFrames: 0, label: label))
                }
            }.value
        }
        var job = QueuedJob(id: id, presetName: title, outputURL: outputURL,
                            detail: detail, run: run, onFinish: onFinish)
        job.dcpPackageURL = outputURL
        jobs.append(job)
        if !queuePaused { pumpQueue() }
    }

    /// ~10 Hz coalescer for the per-frame DCP authoring progress callbacks.
    private final class DCPProgressThrottle: @unchecked Sendable {
        private let lock = NSLock()
        private var lastEmit = Date.distantPast
        private var lastLabel = ""
        func admit(_ label: String, _ fraction: Double) -> Bool {
            lock.lock(); defer { lock.unlock() }
            let now = Date()
            if label != lastLabel || fraction >= 1 || now.timeIntervalSince(lastEmit) >= 0.1 {
                lastLabel = label; lastEmit = now; return true
            }
            return false
        }
    }

    /// What the queue row says of a job. It reads the job's own preset — the
    /// one the engine renders from — so the row cannot promise what the file
    /// will not hold.
    static func jobDetail(for job: VideoExportJob) -> String {
        let preset = job.preset
        var parts: [String] = []
        if preset.copyVideo {
            parts.append(String(localized: "copy video"))
        } else {
            parts.append(preset.video.codec.shortName)
            if let mbps = preset.video.bitrateMbps { parts.append("\(Int(mbps)) Mbps") }
        }
        if case .fixed(let w, let h) = preset.raster { parts.append("\(w)×\(h)") }
        parts.append(preset.container.fileExtension.uppercased())
        switch preset.subtitleDefault {
        case .burnIn where job.burnInTrack != nil: parts.append(String(localized: "burn-in"))
        case .soft(let kind): parts.append(String(localized: "embedded (\(kind.rawValue))"))
        case .sidecar(let f): parts.append(String(localized: "sidecar \(f.rawValue.uppercased())"))
        default: break
        }
        if job.dcpSound == .surround51 { parts.append("5.1") }
        if job.bitc != nil { parts.append("BITC") }
        if job.watermark != nil { parts.append(String(localized: "watermark")) }
        if job.rendersFromProxy { parts.append(String(localized: "from the 720p viewing proxy")) }
        return parts.joined(separator: " · ")
    }

    /// Reorders queue rows (drag in the queue panel). Only the waiting
    /// order matters — the runner always picks the first waiting job.
    public func moveJobs(fromOffsets: IndexSet, toOffset: Int) {
        jobs.move(fromOffsets: fromOffsets, toOffset: toOffset)
    }

    /// True while a job is encoding.
    public var isRunning: Bool { runner != nil }

    public var hasWaitingJobs: Bool { jobs.contains { $0.state.isWaiting } }

    /// Lets the queue run: the Start button, and Export…. An Add to Queue or
    /// a Pause holds the queue, and Export… used to add its job to a held
    /// queue and leave it held — nothing rendered, under a hint that reads
    /// "Use Export… to render now" (seen in AlphaDCP 1.6.17, 2026-12-31).
    public func startQueue() {
        queuePaused = false
        pumpQueue()
    }

    /// Stops picking up new jobs (the current job finishes).
    public func pauseQueue() {
        queuePaused = true
    }

    public func removeJob(_ id: UUID) {
        if let idx = jobs.firstIndex(where: { $0.id == id }), jobs[idx].state.isWaiting {
            // It will never run: the sound kept for it is given back.
            exportSounds.giveBack(id)
            jobs.remove(at: idx)
        }
    }

    public func cancel(_ id: UUID) {
        if let idx = jobs.firstIndex(where: { $0.id == id }) {
            if case .waiting = jobs[idx].state {
                jobs[idx].state = .cancelled
                exportSounds.giveBack(id)
            }
        }
        // A running job gives its sound back when its run ends.
        if runningJobID == id { runner?.cancel() }
    }

    public func clearFinished() {
        jobs.removeAll {
            switch $0.state {
            case .done, .failed, .cancelled: return true
            default: return false
            }
        }
    }

    // MARK: Serial runner

    private var runningJobID: UUID?

    private func pumpQueue() {
        guard runner == nil, !queuePaused else { return }
        guard let next = jobs.first(where: { $0.state.isWaiting }) else { return }
        runningJobID = next.id
        setState(next.id, .running(ExportProgress(phase: .preparing, fraction: 0, fps: 0,
                                                  framesWritten: 0, totalFrames: 0)))
        let jobID = next.id
        let work = next.run
        let onFinish = next.onFinish
        let fallbackURL = next.outputURL
        // Held by the run itself: it ends, and gives its sound back, whether
        // or not this queue is still there.
        let exportSounds = exportSounds
        Self.rendering[jobID] = next.outputURL.lastPathComponent
        runner = Task { [weak self] in
            // Without this, App Nap drops the whole app — and every encoder
            // it spawns — to the background band on the efficiency cores as
            // soon as the window is covered, which a long export always is.
            // A user-initiated Task priority does not prevent it (AlphaDCP,
            // 2026-10-04: every thread at priority 4, P-cores idle).
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled,
                          .automaticTerminationDisabled, .suddenTerminationDisabled],
                reason: "Exporting video")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            do {
                let urls = try await work { progress in
                    Task { @MainActor [weak self] in self?.setState(jobID, .running(progress)) }
                }
                await MainActor.run { [weak self] in
                    self?.setState(jobID, .done(urls.first ?? fallbackURL))
                    onFinish?(urls)
                }
            } catch VideoExportError.cancelled {
                await MainActor.run { [weak self] in self?.setState(jobID, .cancelled) }
            } catch is CancellationError {
                await MainActor.run { [weak self] in self?.setState(jobID, .cancelled) }
            } catch {
                await MainActor.run { [weak self] in
                    self?.setState(jobID, .failed(error.localizedDescription))
                }
            }
            // Done, failed or cancelled: the export's own sound file is not
            // kept for it any longer.
            exportSounds.giveBack(jobID)
            await MainActor.run { [weak self] in
                // Without `self`: the render ends whether or not its window
                // is still there to hear of it.
                Self.rendering[jobID] = nil
                self?.runner = nil
                self?.runningJobID = nil
                self?.pumpQueue()
            }
        }
    }

    private func setState(_ id: UUID, _ state: QueuedJob.State) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[idx].state = state
    }

    private func setDetail(_ id: UUID, _ detail: String) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[idx].detail = detail
    }
}
