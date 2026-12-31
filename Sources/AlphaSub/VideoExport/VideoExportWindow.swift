import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AlphaSubCore
import AlphaSubDCPRead
import AlphaSubDCPNaming
import AlphaSubRender
import AlphaSubVideoExport
import AlphaSubColor

// MARK: - Export Video window

/// Dedicated window for the video export module: preset browser (sidebar),
/// job configuration (detail) and the export queue (bottom bar).
public struct VideoExportWindow: View {
    /// What is currently open, re-read on every redraw.
    ///
    /// A closure rather than a stored value because the window stays open
    /// while the operator keeps working — loading a DCP or adding a track has
    /// to reach the preset form. Each host wraps this in a view that observes
    /// its own document, so a change there redraws here.
    let input: () -> VideoExportInput
    /// Hides the vertical/social presets. AlphaDCP masters for cinema, and a
    /// TikTok raster in a DCP mastering tool is noise — but the catalogue
    /// stays one list with one set of platform-researched bitrates, filtered
    /// at the point of display rather than forked.
    let excludesVerticalPresets: Bool

    @StateObject private var model = VideoExportModel()

    public init(excludesVerticalPresets: Bool = false,
                input: @escaping () -> VideoExportInput) {
        self.excludesVerticalPresets = excludesVerticalPresets
        self.input = input
    }

    public var body: some View {
        // Presets | configuration | render queue (Resolve-style, managed
        // on the right).
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } content: {
            configForm
                .navigationSplitViewColumnWidth(min: 360, ideal: 430)
        } detail: {
            RenderQueuePanel(model: model)
                .navigationSplitViewColumnWidth(min: 260, ideal: 300)
        }
        // The model is created by this view, so the host's choice has to be
        // handed over once it exists. Also re-selects a sensible preset when
        // the stored one is a vertical the host does not offer — otherwise the
        // form would show a preset absent from the sidebar.
        .onAppear {
            model.excludesVerticalPresets = excludesVerticalPresets
            if excludesVerticalPresets,
               model.groupedPresets.allSatisfy({ group in
                   !group.presets.contains { $0.id == model.selectedPresetID }
               }),
               let first = model.groupedPresets.first?.presets.first {
                model.selectPreset(first)
            }
        }
        .frame(minWidth: 980, minHeight: 540)
    }

    // MARK: Sidebar

    /// Split out of `sidebar` because moving the model behind a module
    /// boundary tipped the whole `List(selection:)` expression over the Swift
    /// type-checker's budget — the same thing that happened to `ContentView`
    /// when its sheets moved. Naming the pieces is what it was asking
    /// for.
    private var presetSelection: Binding<String?> {
        Binding(
            get: { model.selectedPresetID },
            set: { id in
                if let id, let preset = model.allPresets.first(where: { $0.id == id }) {
                    model.selectPreset(preset)
                }
            })
    }

    @ViewBuilder
    private func presetRow(_ preset: ExportPreset) -> some View {
        Text(preset.name)
            .tag(preset.id)
            .contextMenu {
                Button(String(localized: "Duplicate as My Preset")) {
                    model.selectPreset(preset)
                    model.duplicateSelected()
                }
                if !preset.isBuiltIn {
                    Button(String(localized: "Delete"), role: .destructive) {
                        model.deleteUserPreset(id: preset.id)
                    }
                }
            }
    }

    private var sidebar: some View {
        List(selection: presetSelection) {
            ForEach(model.groupedPresets, id: \.platform) { group in
                Section(group.platform.displayName) {
                    ForEach(group.presets) { preset in
                        presetRow(preset)
                    }
                }
            }
        }
        .searchable(text: $model.searchText, placement: .sidebar, prompt: Text("Find preset"))
    }

    // MARK: Detail

    private var configForm: some View {
        Group {
            if let preset = model.selectedPreset {
                ExportConfigForm(input: input, model: model, preset: preset)
            } else {
                ContentUnavailableView(String(localized: "Select a preset"),
                                       systemImage: "film.stack")
            }
        }
    }
}

// MARK: - Config form

struct ExportConfigForm: View {
    let input: () -> VideoExportInput
    @ObservedObject var model: VideoExportModel
    let preset: ExportPreset


    /// What to call a composition in the picker.
    ///
    /// The LANGUAGE leads. A package's CPLs usually differ in exactly one
    /// thing — which language version they are — and a list of titles that
    /// are identical except for a date makes the operator read sixty
    /// characters to find the one difference that matters. "EN-FR" says it in
    /// five.
    ///
    /// It also removes a duplication: picking the CPL and picking the
    /// subtitle track were two controls answering one question, and nothing
    /// on screen said they were related.
    private func compositionLabel(_ comp: DCPComposition) -> String {
        let title = comp.title.isEmpty ? comp.uuid.uuidString.prefix(8).description : comp.title
        var detail: [String] = []
        if !comp.contentKind.isEmpty { detail.append(comp.contentKind) }
        let seconds = comp.reels.reduce(0.0) { total, reel in
            total + (comp.editRate > 0 ? Double(reel.durationEditUnits) / comp.editRate : 0)
        }
        if seconds > 0 {
            detail.append(String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60))
        }
        let body = detail.isEmpty ? title : "\(title) — \(detail.joined(separator: ", "))"
        let language = comp.languageLabel { id in
            input().tracks.first(where: { $0.id == id })?.language.rawValue
        }
        return language.isEmpty ? body : "\(language) · \(body)"
    }

    /// The project subtitle track a composition's reels point at, so choosing
    /// a CPL moves the burn-in selection with it rather than leaving the two
    /// controls disagreeing.
    private func trackIndex(matching comp: DCPComposition) -> Int? {
        let assigned = comp.reels.compactMap { $0.subtitle?.sourceTrackID }
        if let id = assigned.first,
           let index = input().tracks.firstIndex(where: { $0.id == id }) {
            return index
        }
        // No project track assigned (an imported package): match on the
        // language the CPL declares.
        let language = comp.subtitleDCNC { id in
            input().tracks.first(where: { $0.id == id })?.language.rawValue
        }
        guard language != "XX" else { return nil }
        return input().tracks.firstIndex { track in
            let tag = track.language.rawValue
            return (ISDCFLanguageTable.dcnc(forBCP47: tag) ?? tag.uppercased()) == language
        }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent(String(localized: "Source")) {
                    if let comp = input().dcpComposition {
                        Text("DCP · \(comp.title)")
                            .lineLimit(1)
                            .help(comp.title)
                    } else {
                        Text(input().mediaURL?.lastPathComponent
                             ?? String(localized: "No video loaded"))
                            .foregroundStyle(input().mediaURL == nil ? .secondary : .primary)
                    }
                }
                // A package can hold several deliverables — a feature and its
                // trailer, or one CPL per language. Exporting whichever the
                // reader listed first is a guess nobody was asked to confirm.
                if input().dcpCompositions.count > 1 {
                    Picker(String(localized: "Composition (CPL)"),
                           selection: $model.selectedCompositionUUID) {
                        ForEach(input().dcpCompositions, id: \.uuid) { comp in
                            Text(verbatim: compositionLabel(comp))
                                .tag(Optional(comp.uuid))
                        }
                    }
                    .onChange(of: model.selectedCompositionUUID) { _, uuid in
                        // The CPL leads. Choosing a language version and then
                        // being asked again, separately, which subtitles to
                        // burn is two controls for one decision — and the two
                        // could disagree, which is how a French CPL got
                        // exported with the English track burned into it.
                        guard let comp = input().dcpCompositions.first(where: { $0.uuid == uuid }),
                              let index = trackIndex(matching: comp) else { return }
                        model.burnInTrackIndex = index
                    }
                }
                if input().dcpComposition != nil {
                    if model.usesDirectDCPDecode {
                        Text("Renders directly from the DCP picture — JPEG2000 decoded frame-by-frame (Grok). No proxy, multi-reel and encrypted packages supported.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Renders from the DCP viewing proxy — built automatically before the first export if it doesn't exist yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent(String(localized: "Format")) {
                    Text(summaryLine)
                }
                if preset.container == .mkv {
                    Toggle(String(localized: "Re-encode video (H.264)"), isOn: Binding(
                        get: { !model.copyVideo },
                        set: { model.copyVideo = !$0 }))
                    if model.copyVideo {
                        Text("Source video and audio are copied bit-exact — fast, no quality loss.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if model.supportsBitrateOverride {
                    HStack {
                        Text("Bitrate")
                        Spacer()
                        TextField("", value: $model.bitrateMbps, format: .number.precision(.fractionLength(0...1)))
                            .frame(width: 70)
                            .multilineTextAlignment(.trailing)
                        Text("Mbps")
                            .foregroundStyle(.secondary)
                    }
                }
                if !preset.notes.isEmpty {
                    Text(preset.notes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Only a DCP is actually converted on the way out — its X'Y'Z'
            // has to become some display space before it can be encoded. A
            // file source passes through untouched, so offering the choice
            // there would promise a conversion that never happens.
            if input().dcpComposition != nil {
                Section(String(localized: "Color management")) {
                    Picker(String(localized: "Output color space"), selection: colorSpaceBinding) {
                        ForEach(ColorSpace.displayTargets, id: \.self) { space in
                            Text(Self.colorSpaceName(space)).tag(space)
                        }
                    }
                    Text(Self.colorSpaceNote(colorSpaceBinding.wrappedValue))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // A DCP's sound is a 5.1, and the file used to carry only the
            // two-channel fold-down made for listening at a desk, without a
            // word. Where the 5.1 can be had the choice is the operator's;
            // where it cannot, the file is the fold-down as before and there
            // is nothing to choose.
            if model.offersSurround(for: input(), preset: preset) {
                Section(String(localized: "Sound")) {
                    Picker(String(localized: "Channels"), selection: $model.dcpSound) {
                        Text(verbatim: "5.1 — L, R, C, LFE, Ls, Rs").tag(DCPExportSound.surround51)
                        Text("Stereo mix").tag(DCPExportSound.stereoMix)
                    }
                    Text(model.dcpSound == .surround51
                         ? String(localized: "The DCP's six channels, each as it is, in one 5.1 track.")
                         : String(localized: "The DCP's 5.1 folded down to two channels: centre and surrounds at −3 dB, no LFE."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section(String(localized: "Subtitles")) {
                if compositionDrivenSubtitles {
                    // The reel editor drives per-reel subtitle assignments;
                    // the track picker is hidden. Burn-in slices each reel's
                    // assigned track into the composition timeline.
                    Label(String(localized: "Subtitles are assigned per reel in the reel editor — one composition is exported using those assignments (the track list above is ignored)."),
                          systemImage: "film.stack")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Picker(String(localized: "Mode"), selection: $model.subtitleMode) {
                        if !preset.copyVideo {
                            Text("Burn in").tag(SubtitleMode.burnIn)
                        }
                        if case .sidecar(let fmt) = preset.subtitleDefault, preset.sidecarAllowed {
                            Text("Sidecar file (\(fmt.rawValue.uppercased()))")
                                .tag(preset.subtitleDefault)
                        }
                        if preset.container == .mkv {
                            Text("Embedded tracks (SRT)").tag(SubtitleMode.soft(.srt))
                            Text("Embedded tracks (ASS, styled)").tag(SubtitleMode.soft(.ass))
                        }
                        if preset.container == .mp4 || preset.container == .mov {
                            Text("Embedded track (mov_text)").tag(SubtitleMode.soft(.movText))
                        }
                        if preset.container == .mov {
                            Text("Closed captions (CEA-608 track)").tag(SubtitleMode.soft(.cea608))
                        }
                        Text("None").tag(SubtitleMode.none)
                    }
                    if usesMultiTrackSelection {
                        // Embedded (MKV) and sidecar modes carry several tracks;
                        // empty selection = all non-empty tracks.
                        ForEach(Array(input().tracks.enumerated()), id: \.offset) { idx, track in
                            Toggle(isOn: Binding(
                                get: { model.sidecarTrackIndices.contains(idx) },
                                set: { on in
                                    if on { model.sidecarTrackIndices.insert(idx) }
                                    else { model.sidecarTrackIndices.remove(idx) }
                                })) {
                                Text("\(track.name) (\(track.subtitles.count) cues)")
                            }
                            .disabled(track.subtitles.isEmpty)
                        }
                        if model.sidecarTrackIndices.isEmpty {
                            Text("No selection — all tracks with cues are included.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if model.subtitleMode != SubtitleMode.none {
                        Picker(String(localized: "Track"), selection: $model.burnInTrackIndex) {
                            ForEach(Array(input().tracks.enumerated()), id: \.offset) { idx, track in
                                Text(track.name).tag(idx)
                            }
                        }
                    }
                }
            }

            if preset.aspect == .v9x16 || preset.aspect == .square1x1 || preset.aspect == .v4x5 {
                Section(String(localized: "Vertical framing")) {
                    LabeledContent(String(localized: "Fill")) {
                        Text(preset.verticalFill.displayName)
                    }
                    if preset.verticalFill == .centerCrop {
                        Slider(value: $model.panOffset, in: -1...1) {
                            Text("Pan")
                        } minimumValueLabel: {
                            Image(systemName: "arrow.left")
                        } maximumValueLabel: {
                            Image(systemName: "arrow.right")
                        }
                    }
                }
            }

            Section(String(localized: "Reference marks")) {
                Toggle(String(localized: "Burn timecode window (BITC)"), isOn: $model.bitcEnabled)
                if model.bitcEnabled {
                    Picker(String(localized: "Position"), selection: $model.bitcPosition) {
                        Text("Top").tag(BITCOptions.Position.top)
                        Text("Bottom").tag(BITCOptions.Position.bottom)
                    }
                    .pickerStyle(.segmented)
                }
                Toggle(String(localized: "Watermark"), isOn: $model.watermarkEnabled)
                if model.watermarkEnabled {
                    TextField(String(localized: "Text"), text: $model.watermarkText,
                              prompt: Text(WatermarkOptions().text))
                    Slider(value: $model.watermarkOpacity, in: 0.05...1) {
                        Text("Density")
                    } minimumValueLabel: {
                        Image(systemName: "circle.dotted")
                    } maximumValueLabel: {
                        Image(systemName: "circle.fill")
                    }
                    Picker(String(localized: "Vertical"), selection: $model.watermarkVertical) {
                        ForEach(WatermarkOptions.VerticalPlacement.allCases, id: \.self) {
                            Text($0.displayName).tag($0)
                        }
                    }
                    .pickerStyle(.segmented)
                    Picker(String(localized: "Horizontal"), selection: $model.watermarkHorizontal) {
                        ForEach(WatermarkOptions.HorizontalPlacement.allCases, id: \.self) {
                            Text($0.displayName).tag($0)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                if model.bitcEnabled || model.watermarkEnabled {
                    BurnInPreviewView(model: model, backdrop: model.previewBackdrop)
                        .task(id: input().mediaURL) {
                            await model.loadPreviewBackdrop(from: input().mediaURL)
                        }
                }
            }

            Section {
                HStack {
                    Button {
                        chooseDestinationAndExport(startImmediately: true)
                    } label: {
                        Label(String(localized: "Export…"), systemImage: "square.and.arrow.up")
                    }
                    .disabled(!canExport)
                    .keyboardShortcut(.defaultAction)

                    Button(String(localized: "Add to Queue")) {
                        chooseDestinationAndExport(startImmediately: false)
                    }
                    .disabled(!canExport)

                    Spacer()

                    Button(String(localized: "Duplicate as My Preset")) {
                        model.duplicateSelected()
                    }
                }
            }
        }
        .formStyle(.grouped)
        // How wide the chosen CPL's sound is, read once per CPL and off the
        // main actor: the Sound section waits for it.
        .task(id: soundTaskID) {
            await model.refreshSound(for: selectedComposition)
        }
    }

    /// The CPL the job will be made from: the one chosen in the picker.
    private var selectedComposition: DCPComposition? {
        input().composition(withUUID: model.selectedCompositionUUID)
    }

    /// Changes when the chosen CPL, or the sound files it points at, do.
    private var soundTaskID: String {
        guard let composition = selectedComposition else { return "" }
        return composition.uuid.uuidString + "|"
            + composition.reels.map { $0.sound?.filePath ?? "-" }.joined(separator: "|")
    }

    private var summaryLine: String {
        var parts = [preset.video.codec.shortName, preset.container.displayName]
        if case .fixed(let w, let h) = preset.raster { parts.append("\(w)×\(h)") }
        if let mbps = preset.video.bitrateMbps { parts.append("\(Int(mbps)) Mbps") }
        return parts.joined(separator: " · ")
    }

    private var usesMultiTrackSelection: Bool {
        switch model.subtitleMode {
        case .sidecar: return true
        case .soft(let kind): return kind == .srt || kind == .ass
        default: return false
        }
    }

    /// Export is enabled when there is a regular video loaded, OR a DCP
    /// composition is imported (the direct-decode path doesn't need a
    /// pre-extracted WAV — it extracts audio inside the job).
    private var canExport: Bool {
        input().isExportable
    }

    /// True when the reel editor holds at least one authored subtitle
    /// assignment — in that case the video export burns the reel editor's
    /// assignments (sliced per reel), and the track picker is hidden.
    /// Falls back to the preset's own choice, and to Rec.709 when it has
    /// none — the space every DCP export used before this was selectable.
    private var colorSpaceBinding: Binding<ColorSpace> {
        Binding(get: { model.colorSpaceOverride ?? preset.colorSpace ?? .rec709 },
                set: { model.colorSpaceOverride = $0 })
    }

    static func colorSpaceName(_ space: ColorSpace) -> String {
        switch space {
        case .sRGB:          return String(localized: "sRGB (web)")
        case .rec709:        return String(localized: "Rec.709 / BT.1886 (broadcast, gamma 2.4)")
        case .rec709Gamma22: return String(localized: "Rec.709 gamma 2.2 (consumer monitor)")
        case .dciP3:         return String(localized: "DCI P3 (theatrical, gamma 2.6)")
        case .p3D65:         return String(localized: "Display P3 (P3-D65, sRGB curve)")
        case .p3D65Gamma26:  return String(localized: "P3-D65 (mastering, gamma 2.6)")
        case .dcdmXYZ:       return String(localized: "DCDM X'Y'Z' (SMPTE ST 428-1)")
        }
    }

    static func colorSpaceNote(_ space: ColorSpace) -> String {
        switch space {
        case .sRGB:
            return String(localized: "Web and computer playback. Same primaries as Rec.709 with a lighter shadow curve.")
        case .rec709:
            return String(localized: "The broadcast SDR standard, and the safe default for any deliverable.")
        case .rec709Gamma22:
            return String(localized: "A simplified curve some consumer monitors expect. Not the broadcast standard.")
        case .dciP3:
            return String(localized: "Theatrical projection, at DCI white. Keeps the DCP's own gamut and needs a P3 display to judge.")
        case .p3D65:
            return String(localized: "Wide gamut at D65 on a computer-display curve. Correct on a modern Mac display; oversaturated on a Rec.709 one.")
        case .p3D65Gamma26:
            return String(localized: "P3-D65 as cinema mastering means it: D65 white, gamma 2.6. Needs a P3 display set to 2.6 to judge.")
        case .dcdmXYZ:
            return String(localized: "The DCP's own encoding. Not a display space.")
        }
    }

    /// Asked of the CPL the job will be made from (the one chosen in the
    /// picker above), with the model's own test, so the panel and the job
    /// answer for the same CPL: the Mode picker is hidden when the reels'
    /// assignments decide, and shown when the job will follow it.
    private var compositionDrivenSubtitles: Bool {
        VideoExportModel.hasReelAssignedSubtitles(selectedComposition)
    }

    private func chooseDestinationAndExport(startImmediately: Bool) {
        // The CPL's own name, then the codec: "…_CBT_SMPTE_OV_ProRes422HQ.mov".
        // It used to keep only the title parsed out of the ISDCF name, which
        // dropped everything a lab reads a file name for — language, format,
        // version — and appended the preset's internal id instead of a codec.
        let baseName: String
        if let comp = input().dcpComposition {
            baseName = comp.title.isEmpty ? "Untitled" : comp.title
        } else {
            baseName = input().mediaURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        }
        let ext = preset.container.fileExtension
        let panel = NSSavePanel()
        let safeBase = baseName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = safeBase + "_" + preset.codecFileLabel + "." + ext
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        // MKV and MXF have no system UTType, so the panel is left unrestricted
        // and will happily return a name with no extension (or the wrong one)
        // whenever the user retypes it. Force the container's extension —
        // AVAssetWriter and the ffmpeg muxer both infer the format from it.
        if let type = UTType(filenameExtension: ext) { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let picked = panel.url else { return }
        let url = picked.pathExtension.caseInsensitiveCompare(ext) == .orderedSame
            ? picked : picked.appendingPathExtension(ext)
        model.enqueue(input: input(), outputURL: url,
                      startImmediately: startImmediately)
    }
}

// MARK: - Render queue panel (right column)

struct RenderQueuePanel: View {
    @ObservedObject var model: VideoExportModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Render Queue")
                    .font(.headline)
                Spacer()
                if model.queuePaused && model.hasWaitingJobs {
                    Button {
                        model.startQueue()
                    } label: {
                        Label(String(localized: "Start"), systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else if model.isRunning || model.hasWaitingJobs {
                    Button {
                        model.pauseQueue()
                    } label: {
                        Label(String(localized: "Pause"), systemImage: "pause.fill")
                    }
                    .controlSize(.small)
                    .help(String(localized: "The current job finishes; waiting jobs hold."))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()

            if model.jobs.isEmpty {
                ContentUnavailableView {
                    Label(String(localized: "No renders queued"), systemImage: "tray")
                } description: {
                    Text("Use Export… to render now or Add to Queue to batch jobs. Drag rows to reorder.")
                }
            } else {
                List {
                    ForEach(model.jobs) { queued in
                        RenderQueueRow(model: model, queued: queued)
                    }
                    .onMove { from, to in
                        model.moveJobs(fromOffsets: from, toOffset: to)
                    }
                }
                .listStyle(.inset)

                Divider()
                HStack {
                    Spacer()
                    Button("Clear Finished") { model.clearFinished() }
                        .buttonStyle(.link).font(.caption)
                }
                .padding(8)
            }
        }
    }
}

struct RenderQueueRow: View {
    @ObservedObject var model: VideoExportModel
    let queued: VideoExportModel.QueuedJob

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                statusIcon
                Text(queued.presetName)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Spacer()
                trailingAction
            }
            Text(queued.outputURL.lastPathComponent)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(queued.outputURL.path)
            Text(queued.detail)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(2)

            switch queued.state {
            case .running(let p):
                HStack(spacing: 8) {
                    ProgressView(value: p.fraction)
                    Text(progressLabel(p))
                        .font(.caption2).monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            case .failed(let message):
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
                    .help(message)
                    .contextMenu {
                        Button(String(localized: "Copy Error")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message, forType: .string)
                        }
                    }
            default:
                EmptyView()
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var statusIcon: some View {
        switch queued.state {
        case .waiting: Image(systemName: "clock").foregroundStyle(.secondary)
        case .running: Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.blue)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
        case .cancelled: Image(systemName: "slash.circle").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var trailingAction: some View {
        switch queued.state {
        case .waiting:
            Button {
                model.removeJob(queued.id)
            } label: {
                Image(systemName: "xmark.circle")
            }
            .buttonStyle(.plain)
            .help(String(localized: "Remove from queue"))
        case .running:
            Button("Cancel") { model.cancel(queued.id) }
                .buttonStyle(.link).font(.caption)
        case .done(let url):
            if let package = queued.dcpPackageURL {
                Button {
                    Self.openDCPInNewInstance(package)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .buttonStyle(.plain)
                .help(String(localized: "Open this DCP in a new AlphaSUB project (separate window — the current project stays open)"))
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Image(systemName: "magnifyingglass.circle")
            }
            .buttonStyle(.plain)
            .help(String(localized: "Show in Finder"))
        default:
            EmptyView()
        }
    }

    /// Launches a SEPARATE AlphaSub instance with the exported DCP opened as
    /// a fresh project — visual verification without closing the current
    /// project. Real bundles go through LaunchServices (`open -n --args`),
    /// which registers the new instance properly; the bare debug binary is
    /// spawned directly. The new process receives `--open-dcp <path>`,
    /// handled by the AppDelegate's launch-argument scan.
    private static func openDCPInNewInstance(_ package: URL) {
        if Bundle.main.bundleURL.pathExtension == "app" {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-n", Bundle.main.bundleURL.path,
                                 "--args", "--open-dcp", package.path]
            try? process.run()
        } else if let executable = Bundle.main.executableURL {
            let process = Process()
            process.executableURL = executable
            process.arguments = ["--open-dcp", package.path]
            try? process.run()
        }
    }

    private func progressLabel(_ p: ExportProgress) -> String {
        if let label = p.label, !label.isEmpty { return "\(label) · \(Int(p.fraction * 100)) %" }
        guard p.fps > 0, p.totalFrames > 0 else { return "\(Int(p.fraction * 100)) %" }
        let remaining = max(Double(p.totalFrames - p.framesWritten) / p.fps, 0)
        let eta = remaining >= 60
            ? String(localized: "\(Int(remaining / 60)) min left")
            : String(localized: "\(Int(remaining)) s left")
        return "\(Int(p.fps)) fps · \(eta)"
    }
}


// MARK: - Live preview of the burnt-in marks
//
// A timecode window and a watermark cannot be taken out of a picture once they
// are in it, and they used to be configured blind — pickers, a slider, and no
// way to find out where any of it landed short of exporting a file and opening
// it. This draws what the export will draw, through the same renderers, so the
// answer arrives before the encode rather than after it.

private struct BurnInPreviewView: View {
    @ObservedObject var model: VideoExportModel
    /// The source's own picture, when there is one to be had. AlphaSUB exports
    /// from a playable file, so a real frame can stand behind the marks and
    /// show whether a watermark reads over that shot. A DCP has no such file —
    /// its picture is decoded from JPEG2000 at export time — so it keeps the
    /// card, which still tells the truth about placement.
    let backdrop: CGImage?

    /// The canvas the preview is composed into. Small on purpose: every metric
    /// in the renderers is a proportion of the raster height, so a miniature of
    /// the right aspect is geometrically exact, and re-composing it on every
    /// tick of the density slider stays cheap.
    private static let width: CGFloat = 460

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let image = composed {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.secondary.opacity(0.35), lineWidth: 1))
            }
            Text(backdrop == nil
                 ? String(localized: "Placement, size and density exactly as they will be burned in. The picture behind is a stand-in — the dashed line is the margin the watermark sits inside.")
                 : String(localized: "Placement, size and density exactly as they will be burned in, over a frame of the source."))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 2)
    }

    private var composed: CGImage? {
        // The real frame's aspect when there is one, so a scope master is not
        // previewed as though it were 16:9 — the margins a watermark sits in
        // are a proportion of HEIGHT, and the wrong aspect moves them.
        let ratio: CGFloat = backdrop.map { CGFloat($0.height) / CGFloat($0.width) } ?? 9.0 / 16.0
        let size = CGSize(width: Self.width, height: (Self.width * ratio).rounded())
        return BurnInPreview.image(
            size: size,
            backdrop: backdrop.map { .image($0) } ?? .card,
            bitc: model.bitcEnabled ? BITCOptions(position: model.bitcPosition) : nil,
            watermark: model.watermarkEnabled
                ? WatermarkOptions(
                    text: model.watermarkText.isEmpty ? WatermarkOptions().text : model.watermarkText,
                    opacity: model.watermarkOpacity,
                    vertical: model.watermarkVertical,
                    horizontal: model.watermarkHorizontal)
                : nil,
            // A second in, so the digits read as a timecode rather than as a
            // row of zeros that could be a placeholder.
            frameIndex: 24)
    }
}
