import Foundation
import AlphaSubCore
import AlphaSubUI
import AlphaSubDCPRead

// MARK: - What an export needs from whatever is open
//
// `VideoExportModel` used to take AlphaSUB's `SubtitleDocumentViewModel`
// directly. Only one method ever touched it — `addJob` — and it read seven
// fields. Everything else in the model (presets, the queue, the DCP helpers,
// the job summary) never knew a document existed.
//
// That one parameter was the whole reason a second application could not reuse
// any of it, and the alternative was a 555-line copy that would have to be
// kept in step by hand. So the seven fields became a struct, and both apps
// fill it in from whatever they happen to have: AlphaSUB from its subtitle
// document, AlphaDCP from a DCP project.
//
// Deliberately a snapshot of values rather than a reference to a model. A job
// is queued now and may run in ten minutes; it must export what the operator
// saw when they pressed the button, not whatever the document has become since.

public struct VideoExportInput: Sendable {

    /// The DCP being exported, when the source is a package rather than a
    /// video file. Drives direct JPEG2000 decode, the proxy fallback, content
    /// key resolution and the reel-authored subtitle merge.
    public var dcpComposition: DCPComposition?
    /// Every composition in the open package, when there is more than one. A
    /// multi-CPL DCP is a package of several deliverables — a feature and its
    /// trailer, or one CPL per language — and exporting whichever happened to
    /// be first is a guess the operator was never asked to confirm.
    public var dcpCompositions: [DCPComposition]

    /// The playable source: a video file, or — for a DCP — the extracted audio
    /// WAV, since the real-time picture never lives in a playable file. nil is
    /// legal only while a DCP proxy is still to be built.
    public var mediaURL: URL?

    /// Every subtitle track the operator can choose to burn in, embed or
    /// emit as a sidecar, in the order the export UI lists them.
    public var tracks: [Track]

    /// How subtitles are drawn: font, size, colour, outline, safe area.
    public var appearance: SubtitleAppearance
    public var display: SubtitleDisplaySettings
    /// Where the picture actually sits inside the raster, so burn-in lands on
    /// the image rather than on the letterbox.
    public var activeInsets: PlayerMath.ActivePictureInsets
    /// Seconds added to every cue so burned-in text matches a timeline that
    /// does not start at zero.
    public var timecodeOffset: Double

    /// Per-track overrides, used in preference to `appearance` when the track
    /// being burned in has one.
    ///
    /// A DCP states exactly how a projector will draw its text, and that is a
    /// property of the subtitle asset rather than of the application's
    /// settings. Burning in the global appearance instead produces a reference
    /// file that disagrees with the package it is supposed to represent —
    /// which is the one thing a reference file must not do. Empty means "use
    /// `appearance` for everything", which is what a video-plus-SRT job wants.
    public var appearanceByTrackID: [UUID: SubtitleAppearance]
    /// The DCP's own subtitle look, per track, for tracks that came out of a
    /// package. Present means "draw this one the way the player draws it" —
    /// through DCPOverlayRenderer rather than the viewer's compositor.
    public var dcpOverlayStyleByTrackID: [UUID: DCPOverlayStyle]
    /// The CPL's declared picture areas. Vposition 7 has to sit 7% up the
    /// picture a cinema shows, not 7% up a pillarboxed frame — the player
    /// letterboxes to these and the export has to do the same or every cue
    /// lands somewhere else.
    public var storedPictureSize: CGSize?
    public var activePictureSize: CGSize?

    /// True when the compositions' sound files are sources the host still
    /// routes into the DCP's channels — an AlphaDCP project whose sound came
    /// in as WAVs, each channel assigned by hand. Their channel order is the
    /// files', not the DCP's: the first six are not known to be L R C LFE Ls
    /// Rs, and no 5.1 is offered from them.
    public var dcpSoundIsRouted = false

    public init(dcpComposition: DCPComposition? = nil,
                dcpCompositions: [DCPComposition] = [],
                mediaURL: URL? = nil,
                tracks: [Track] = [],
                appearance: SubtitleAppearance = SubtitleAppearance(),
                display: SubtitleDisplaySettings = SubtitleDisplaySettings(),
                activeInsets: PlayerMath.ActivePictureInsets = PlayerMath.ActivePictureInsets(),
                timecodeOffset: Double = 0,
                appearanceByTrackID: [UUID: SubtitleAppearance] = [:],
                dcpOverlayStyleByTrackID: [UUID: DCPOverlayStyle] = [:],
                storedPictureSize: CGSize? = nil,
                activePictureSize: CGSize? = nil) {
        self.dcpComposition = dcpComposition
        // A single-CPL package still has a list, so the picker and the export
        // read the same collection rather than two that can disagree.
        self.dcpCompositions = dcpCompositions.isEmpty
            ? [dcpComposition].compactMap { $0 }
            : dcpCompositions
        self.mediaURL = mediaURL
        self.tracks = tracks
        self.appearance = appearance
        self.display = display
        self.activeInsets = activeInsets
        self.timecodeOffset = timecodeOffset
        self.appearanceByTrackID = appearanceByTrackID
        self.dcpOverlayStyleByTrackID = dcpOverlayStyleByTrackID
        self.storedPictureSize = storedPictureSize
        self.activePictureSize = activePictureSize
    }

    /// Whether there is anything to export at all. A DCP with no extracted
    /// audio yet still qualifies — the proxy or the direct decode path will
    /// produce a source.
    public var isExportable: Bool {
        mediaURL != nil || dcpComposition != nil
    }

    /// The appearance to draw `track` with: its own if it declared one, the
    /// job-wide one otherwise.
    public func appearance(forTrackID id: UUID?) -> SubtitleAppearance {
        guard let id, let specific = appearanceByTrackID[id] else { return appearance }
        return specific
    }

    /// The composition to export: the operator's choice when they made one and
    /// it is still in the package, otherwise the first — which is what every
    /// export did before there was a choice to make.
    public func composition(withUUID uuid: UUID?) -> DCPComposition? {
        if let uuid, let match = dcpCompositions.first(where: { $0.uuid == uuid }) {
            return match
        }
        return dcpComposition ?? dcpCompositions.first
    }

    /// The DCP look to draw `track` with, when it has one. nil means the track
    /// did not come from a package and the viewer's compositor is right for it.
    public func dcpOverlayStyle(forTrackID id: UUID?) -> DCPOverlayStyle? {
        guard let id else { return nil }
        return dcpOverlayStyleByTrackID[id]
    }
}
