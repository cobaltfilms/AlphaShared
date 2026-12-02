import SwiftUI
import AlphaSubCore
import AlphaSubWaveform
import ObjCExceptionCatcher

/// Measure + draw a string, guarded against the transient `NSException`
/// CoreText can raise deep inside text layout (a nil-insert while copying
/// the attributes during a redraw triggered by display sleep/wake, a
/// resolution change, or a light/dark switch). Swift can't catch that
/// exception, so it would abort the whole app; here it degrades to skipping
/// the one label for one frame — the next redraw draws it fine.
/// `place` receives the measured size and returns the draw origin.
@inline(__always)
func drawTextGuarded(_ s: NSString,
                     attributes: [NSAttributedString.Key: Any],
                     place: (CGSize) -> NSPoint) {
    _ = ObjCExceptionCatcher.catchException {
        let size = s.size(withAttributes: attributes)
        s.draw(at: place(size), withAttributes: attributes)
    }
}

/// A review-session note pinned on the timeline. `time` is in the waveform's
/// media/playback-seconds domain (the caller converts from the note's
/// track-timecode domain), exactly like `shotChanges`.
public struct WaveformReviewMarker: Equatable {
    public enum Kind: Equatable { case flag, star, text }
    public let time: Double
    public let kind: Kind
    public init(time: Double, kind: Kind) {
        self.time = time
        self.kind = kind
    }
}

/// The colours the overlay gives the SELECTED cue: its full-height band, its
/// edge lines, its label bar and the bar's text. `.standard` is the green the
/// overlay has always drawn; an app passes its own accent (AlphaSUB's console
/// look: `.accent(red: 0.965, green: 0.757, blue: 0.314)`, its gold).
public struct WaveformOverlayStyle: Equatable {
    // The selected cue.
    public var selectedRegion: CGColor
    public var selectedEdge: CGColor
    public var selectedBar: CGColor
    public var selectedBarText: CGColor
    // Every other cue.
    public var region: CGColor
    public var edge: CGColor
    public var bar: CGColor
    public var barText: CGColor

    /// The overlay's teal, for cues that are not selected.
    public static let tealRegion  = CGColor(red: 0.05, green: 0.58, blue: 0.62, alpha: 0.10)
    public static let tealEdge    = CGColor(red: 0.08, green: 0.75, blue: 0.78, alpha: 0.55)
    public static let tealBar     = CGColor(red: 0.06, green: 0.55, blue: 0.60, alpha: 0.88)
    public static let tealBarText = CGColor(red: 1, green: 1, blue: 1, alpha: 0.84)

    public init(selectedRegion: CGColor, selectedEdge: CGColor, selectedBar: CGColor,
                selectedBarText: CGColor = CGColor(red: 1, green: 1, blue: 1, alpha: 1),
                region: CGColor = WaveformOverlayStyle.tealRegion,
                edge: CGColor = WaveformOverlayStyle.tealEdge,
                bar: CGColor = WaveformOverlayStyle.tealBar,
                barText: CGColor = WaveformOverlayStyle.tealBarText) {
        self.selectedRegion = selectedRegion
        self.selectedEdge = selectedEdge
        self.selectedBar = selectedBar
        self.selectedBarText = selectedBarText
        self.region = region
        self.edge = edge
        self.bar = bar
        self.barText = barText
    }

    /// Today's look, unchanged: teal cues, the selected one green. Every
    /// caller that passes no style gets it.
    public static let standard = WaveformOverlayStyle(
        selectedRegion: CGColor(red: 0.12, green: 0.90, blue: 0.50, alpha: 0.16),
        selectedEdge:   CGColor(red: 0.18, green: 1.00, blue: 0.62, alpha: 0.95),
        selectedBar:    CGColor(red: 0.12, green: 0.90, blue: 0.50, alpha: 0.96))

    /// Every cue in one accent colour, the selected one clearly apart:
    /// - other cues: the band at 9 %, the edges at 45 %, the bar a dark
    ///   shade of the accent (42 % of it over black) with light text;
    /// - the selected cue: the band at 16 %, the edges at 95 %, the bar the
    ///   accent itself at 96 % with `ink` for its text (dark on a light accent).
    public static func accent(red: CGFloat, green: CGFloat, blue: CGFloat,
                              ink: CGColor = CGColor(red: 0.125, green: 0.086, blue: 0.012, alpha: 1),
                              lightText: CGColor = CGColor(red: 1.00, green: 0.95, blue: 0.84, alpha: 0.92)) -> WaveformOverlayStyle {
        let shade: CGFloat = 0.42
        return WaveformOverlayStyle(
            selectedRegion: CGColor(red: red, green: green, blue: blue, alpha: 0.16),
            selectedEdge:   CGColor(red: red, green: green, blue: blue, alpha: 0.95),
            selectedBar:    CGColor(red: red, green: green, blue: blue, alpha: 0.96),
            selectedBarText: ink,
            region:  CGColor(red: red, green: green, blue: blue, alpha: 0.09),
            edge:    CGColor(red: red, green: green, blue: blue, alpha: 0.45),
            bar:     CGColor(red: red * shade, green: green * shade, blue: blue * shade, alpha: 0.92),
            barText: lightText)
    }
}

// MARK: - SwiftUI Wrapper

public struct WaveformOverlay: NSViewRepresentable {
    let renderer: WaveformRenderer
    let subtitles: [Subtitle]
    let selectedIDs: Set<UUID>
    let currentTime: Double
    let totalDuration: Double
    let visibleStart: Double
    let visibleDuration: Double
    let frameRate: FrameRate
    let timecodeOffset: Double
    let timeProvider: () -> Double
    /// Which way the picture runs: positive forward, negative in reverse,
    /// 0 at rest. While it runs the playhead is held in the middle.
    let directionProvider: () -> Float
    let onSeek: (Double) -> Void
    let onZoomPan: (Double, Double) -> Void
    /// The window the playhead follow moved to, every frame while the picture
    /// plays. Nil: told through `onZoomPan` like any other move. A host that
    /// keeps the window in published state passes this to store it without
    /// announcing it — the timeline already shows it, and announcing it
    /// sixty times a second re-renders everything observing that state.
    let onFollow: ((Double, Double) -> Void)?
    let spottingIn: Double?
    let spottingOut: Double?
    let onSpottingInChanged: ((Double) -> Void)?
    let onSpottingOutChanged: ((Double) -> Void)?
    let onSelectSubtitle: ((UUID) -> Void)?
    let onEditSubtitle: ((UUID) -> Void)?
    let onMarkIn: (() -> Void)?
    let onMarkOut: (() -> Void)?
    let onConfirmSpotting: (() -> Void)?
    let onPrevSubtitle: (() -> Void)?
    let onNextSubtitle: (() -> Void)?
    let onSetSelectedIn: ((Double) -> Void)?
    let onSetSelectedOut: ((Double) -> Void)?
    let onMoveSelected: ((UUID, Double) -> Void)?
    /// An IN/OUT edge drag started at the given media-seconds position. The
    /// host uses this to park the playhead on the dragged edge (and to start
    /// audio scrubbing) so the user sees the frame they are trimming to.
    let onEdgeDragBegan: ((Double) -> Void)?
    /// The dragged edge moved to a new media-seconds position.
    let onEdgeDragChanged: ((Double) -> Void)?
    /// The edge was released — the host restores the playhead.
    let onEdgeDragEnded: (() -> Void)?
    /// Dragging the playhead itself across the waveform. Separate from the
    /// edge callbacks because the picture already follows the seek and the
    /// playhead must stay where it is dropped — only the audio needs help.
    let onPlayheadScrubBegan: ((Double) -> Void)?
    let onPlayheadScrubChanged: ((Double) -> Void)?
    let onPlayheadScrubEnded: (() -> Void)?
    let onPlayPause: (() -> Void)?
    let onReverse: (() -> Void)?
    let onPause: (() -> Void)?
    let onForward: (() -> Void)?
    /// Blend the analyzed spectrogram (from `renderer.spectrogramImage`) under
    /// the waveform.
    let showSpectrogram: Bool
    /// Detected shot changes (seconds, media time, ascending).
    let shotChanges: [Double]
    /// Draw the shot-change markers and enable edge snapping to them.
    let showShotChanges: Bool
    /// Review-session note pins (media-seconds domain). Drawn whenever non-empty.
    let reviewMarkers: [WaveformReviewMarker]
    /// Vertical gain on the waveform envelope (1.0 = raw), clamped when drawn.
    let amplitudeScale: Double
    /// End (media-seconds from file start) of a detected counting leader, or
    /// nil when the video has none. Drawn as a tinted band over the leader span.
    let leaderSeconds: Double?
    /// Multi-reel DCP: reel boundaries in media-seconds (composition time).
    /// Each reel beyond the first is tinted (distinct from the leader band)
    /// and the ruler labels restart at the reel's own 00:00:00:00.
    let reelBoundaries: [(start: Double, end: Double)]
    /// User-placed timeline markers (media-seconds domain). Draggable pins.
    let timelineMarkers: [TimelineMarker]
    /// Marker dragged to a new position (id, new media-seconds time).
    let onMoveMarker: ((UUID, Double) -> Void)?
    /// Marker pin double-clicked — open its comment editor.
    let onEditMarker: ((UUID) -> Void)?
    /// Add a marker at the given media-seconds time (fired by the "M" key).
    let onAddMarker: ((Double) -> Void)?
    /// When the parent recentres the window (e.g. on subtitle selection) it
    /// bumps this timestamp so the NSView's auto-scroll timer stands down for a
    /// beat — otherwise it fights the recentre and pins the playhead to the edge.
    var suppressAutoScrollUntil: CFAbsoluteTime = 0
    /// The selected cue's colours (`WaveformOverlayStyle.standard` by default).
    var style: WaveformOverlayStyle = .standard

    public init(
        renderer: WaveformRenderer,
        subtitles: [Subtitle] = [],
        selectedIDs: Set<UUID> = [],
        currentTime: Double,
        totalDuration: Double,
        visibleStart: Double,
        visibleDuration: Double,
        frameRate: FrameRate = .fps25,
        timecodeOffset: Double = 0,
        timeProvider: @escaping () -> Double = { 0 },
        directionProvider: @escaping () -> Float = { 0 },
        onSeek: @escaping (Double) -> Void = { _ in },
        onZoomPan: @escaping (Double, Double) -> Void = { _, _ in },
        onFollow: ((Double, Double) -> Void)? = nil,
        spottingIn: Double? = nil,
        spottingOut: Double? = nil,
        onSpottingInChanged: ((Double) -> Void)? = nil,
        onSpottingOutChanged: ((Double) -> Void)? = nil,
        onSelectSubtitle: ((UUID) -> Void)? = nil,
        onEditSubtitle: ((UUID) -> Void)? = nil,
        onMarkIn: (() -> Void)? = nil,
        onMarkOut: (() -> Void)? = nil,
        onConfirmSpotting: (() -> Void)? = nil,
        onPrevSubtitle: (() -> Void)? = nil,
        onNextSubtitle: (() -> Void)? = nil,
        onSetSelectedIn:      ((Double) -> Void)? = nil,
        onSetSelectedOut:     ((Double) -> Void)? = nil,
        onMoveSelected:       ((UUID, Double) -> Void)? = nil,
        onEdgeDragBegan:      ((Double) -> Void)? = nil,
        onEdgeDragChanged:    ((Double) -> Void)? = nil,
        onEdgeDragEnded:      (() -> Void)? = nil,
        onPlayheadScrubBegan:   ((Double) -> Void)? = nil,
        onPlayheadScrubChanged: ((Double) -> Void)? = nil,
        onPlayheadScrubEnded:   (() -> Void)? = nil,
        onPlayPause:          (() -> Void)? = nil,
        onReverse:            (() -> Void)? = nil,
        onPause:              (() -> Void)? = nil,
        onForward:            (() -> Void)? = nil,
        showSpectrogram:      Bool = false,
        shotChanges:          [Double] = [],
        showShotChanges:      Bool = false,
        reviewMarkers:        [WaveformReviewMarker] = [],
        amplitudeScale:       Double = 1.0,
        leaderSeconds:        Double? = nil,
        reelBoundaries:       [(start: Double, end: Double)] = [],
        timelineMarkers:      [TimelineMarker] = [],
        onMoveMarker:         ((UUID, Double) -> Void)? = nil,
        onEditMarker:         ((UUID) -> Void)? = nil,
        onAddMarker:          ((Double) -> Void)? = nil,
        suppressAutoScrollUntil: CFAbsoluteTime = 0,
        style: WaveformOverlayStyle = .standard
    ) {
        self.renderer             = renderer
        self.subtitles            = subtitles
        self.selectedIDs          = selectedIDs
        self.currentTime          = currentTime
        self.totalDuration        = totalDuration
        self.visibleStart         = visibleStart
        self.visibleDuration     = visibleDuration
        self.frameRate            = frameRate
        self.timecodeOffset       = timecodeOffset
        self.timeProvider         = timeProvider
        self.directionProvider    = directionProvider
        self.onSeek               = onSeek
        self.onZoomPan            = onZoomPan
        self.onFollow             = onFollow
        self.spottingIn           = spottingIn
        self.spottingOut          = spottingOut
        self.onSpottingInChanged  = onSpottingInChanged
        self.onSpottingOutChanged = onSpottingOutChanged
        self.onSelectSubtitle     = onSelectSubtitle
        self.onEditSubtitle       = onEditSubtitle
        self.onMarkIn             = onMarkIn
        self.onMarkOut            = onMarkOut
        self.onConfirmSpotting     = onConfirmSpotting
        self.onPrevSubtitle       = onPrevSubtitle
        self.onNextSubtitle       = onNextSubtitle
        self.onSetSelectedIn      = onSetSelectedIn
        self.onSetSelectedOut     = onSetSelectedOut
        self.onMoveSelected       = onMoveSelected
        self.onEdgeDragBegan      = onEdgeDragBegan
        self.onEdgeDragChanged    = onEdgeDragChanged
        self.onEdgeDragEnded      = onEdgeDragEnded
        self.onPlayheadScrubBegan   = onPlayheadScrubBegan
        self.onPlayheadScrubChanged = onPlayheadScrubChanged
        self.onPlayheadScrubEnded   = onPlayheadScrubEnded
        self.onPlayPause          = onPlayPause
        self.onReverse            = onReverse
        self.onPause              = onPause
        self.onForward            = onForward
        self.showSpectrogram      = showSpectrogram
        self.shotChanges          = shotChanges
        self.showShotChanges      = showShotChanges
        self.reviewMarkers        = reviewMarkers
        self.amplitudeScale       = amplitudeScale
        self.leaderSeconds        = leaderSeconds
        self.reelBoundaries       = reelBoundaries
        self.timelineMarkers      = timelineMarkers
        self.onMoveMarker         = onMoveMarker
        self.onEditMarker         = onEditMarker
        self.onAddMarker          = onAddMarker
        self.suppressAutoScrollUntil = suppressAutoScrollUntil
        self.style = style
    }

    public func makeNSView(context: Context) -> WaveformDrawingView {
        let v = WaveformDrawingView()
        v.wantsLayer = true
        return v
    }

    public func updateNSView(_ nsView: WaveformDrawingView, context: Context) {
        nsView.renderer              = renderer
        nsView.subtitles             = subtitles
        nsView.selectedIDs           = selectedIDs
        nsView.takeHostTime(currentTime)
        nsView.totalDuration         = totalDuration
        nsView.visibleStart          = visibleStart
        nsView.visibleDuration      = visibleDuration
        nsView.frameRate             = frameRate
        nsView.timecodeOffset        = timecodeOffset
        nsView.timeProvider          = timeProvider
        nsView.directionProvider     = directionProvider
        nsView.onSeek                = onSeek
        nsView.onZoomPan             = onZoomPan
        nsView.onFollow              = onFollow
        nsView.spottingIn            = spottingIn
        nsView.spottingOut           = spottingOut
        nsView.onSpottingInChanged   = onSpottingInChanged
        nsView.onSpottingOutChanged  = onSpottingOutChanged
        nsView.onSelectSubtitle      = onSelectSubtitle
        nsView.onEditSubtitle        = onEditSubtitle
        nsView.onMarkIn              = onMarkIn
        nsView.onMarkOut             = onMarkOut
        nsView.onConfirmSpotting     = onConfirmSpotting
        nsView.onPrevSubtitle        = onPrevSubtitle
        nsView.onNextSubtitle        = onNextSubtitle
        nsView.onSetSelectedIn       = onSetSelectedIn
        nsView.onSetSelectedOut      = onSetSelectedOut
        nsView.onMoveSelected        = onMoveSelected
        nsView.onEdgeDragBegan       = onEdgeDragBegan
        nsView.onEdgeDragChanged     = onEdgeDragChanged
        nsView.onEdgeDragEnded       = onEdgeDragEnded
        nsView.onPlayheadScrubBegan   = onPlayheadScrubBegan
        nsView.onPlayheadScrubChanged = onPlayheadScrubChanged
        nsView.onPlayheadScrubEnded   = onPlayheadScrubEnded
        nsView.onPlayPause           = onPlayPause
        nsView.onReverse             = onReverse
        nsView.onPause               = onPause
        nsView.onForward             = onForward
        nsView.showSpectrogram       = showSpectrogram
        nsView.shotChanges           = shotChanges
        nsView.showShotChanges       = showShotChanges
        nsView.reviewMarkers         = reviewMarkers
        nsView.amplitudeScale        = amplitudeScale
        nsView.leaderSeconds         = leaderSeconds
        nsView.reelBoundaries        = reelBoundaries
        nsView.timelineMarkers       = timelineMarkers
        nsView.onMoveMarker          = onMoveMarker
        nsView.onEditMarker          = onEditMarker
        nsView.onAddMarker           = onAddMarker
        nsView.style                 = style
        if suppressAutoScrollUntil > nsView.suppressAutoScrollUntil {
            nsView.suppressAutoScrollUntil = suppressAutoScrollUntil
        }
        if spottingIn != nil && spottingOut != nil {
            nsView.spottingPhase = .bothSet
        } else if spottingIn != nil {
            nsView.spottingPhase = .inSet
        } else {
            nsView.spottingPhase = .idle
        }
        nsView.invalidateStaticCacheIfInputsChanged()
        nsView.needsDisplay          = true
    }
}

// MARK: - NSView

public final class WaveformDrawingView: NSView {

    // State passed from SwiftUI
    var renderer: WaveformRenderer?
    var subtitles:       [Subtitle]  = []
    var selectedIDs:     Set<UUID>   = []
    var currentTime:     Double      = 0
    var totalDuration:   Double      = 0
    var visibleStart:    Double      = 0
    var visibleDuration: Double      = 0
    var frameRate:       FrameRate   = .fps25
    var timecodeOffset:  Double      = 0
    var timeProvider:    (() -> Double)?
    var directionProvider: (() -> Float)?
    var onSeek:          ((Double) -> Void)?
    var onZoomPan:       ((Double, Double) -> Void)?
    var onFollow:        ((Double, Double) -> Void)?
    var spottingIn:      Double?
    var spottingOut:     Double?
    var onSpottingInChanged:   ((Double) -> Void)?
    var onSpottingOutChanged:  ((Double) -> Void)?
    var onSelectSubtitle:      ((UUID) -> Void)?
    var onEditSubtitle:        ((UUID) -> Void)?
    var onMarkIn:             (() -> Void)?
    var onMarkOut:            (() -> Void)?
    var onConfirmSpotting:    (() -> Void)?
    var onPrevSubtitle:       (() -> Void)?
    var onNextSubtitle:       (() -> Void)?
    var onSetSelectedIn:      ((Double) -> Void)?
    var onSetSelectedOut:     ((Double) -> Void)?
    var onMoveSelected:       ((UUID, Double) -> Void)?
    var onEdgeDragBegan:      ((Double) -> Void)?
    var onEdgeDragChanged:    ((Double) -> Void)?
    var onEdgeDragEnded:      (() -> Void)?
    var onPlayheadScrubBegan:   ((Double) -> Void)?
    var onPlayheadScrubChanged: ((Double) -> Void)?
    var onPlayheadScrubEnded:   (() -> Void)?
    var onPlayPause:          (() -> Void)?
    var onReverse:            (() -> Void)?
    var onPause:              (() -> Void)?
    var onForward:            (() -> Void)?
    var showSpectrogram:      Bool = false
    var shotChanges:          [Double] = []
    var showShotChanges:      Bool = false
    var reviewMarkers:        [WaveformReviewMarker] = []
    /// Vertical gain on the waveform envelope (1.0 = raw peaks).
    var amplitudeScale:       Double = 1.0
    var leaderSeconds:        Double? = nil
    var reelBoundaries:       [(start: Double, end: Double)] = []
    var timelineMarkers:      [TimelineMarker] = []
    var style:                WaveformOverlayStyle = .standard
    var onMoveMarker:         ((UUID, Double) -> Void)?
    var onEditMarker:         ((UUID) -> Void)?
    var onAddMarker:          ((Double) -> Void)?

    /// Paced by the display, not a free-running timer: a 60 Hz timer drifts
    /// against the refresh, and while the timeline scrolls under a centred
    /// playhead every repeated or skipped frame shows.
    private var frameLink: CADisplayLink?
    /// The time the refresh tick read last. The follow asks whether the
    /// playhead moved since then; `currentTime` could not answer that while
    /// the host wrote it too.
    private var lastTimerTime: Double?
    var suppressAutoScrollUntil: CFAbsoluteTime = 0

    // Drag state. inPoint/outPoint = the spotting (new-subtitle) markers;
    // selectedIn/selectedOut = the IN/OUT diamonds of the selected subtitle;
    // subtitleRegion = dragging a whole subtitle bar to retime it;
    // panTimeline = middle-mouse drag to scroll the visible window.
    private enum DragTarget: Equatable {
        case inPoint, outPoint, selectedIn, selectedOut, subtitleRegion, panTimeline
        // playhead = plain click-drag on the waveform to move the playhead;
        // tracked so the drag can scrub audio and be ended cleanly on mouseUp.
        case playhead
        case marker(UUID)
    }
    private var dragging: DragTarget?

    // Offset (in view-time seconds) between the cursor and the dragged
    // subtitle's IN point, so the grab point stays under the cursor.
    private var dragGrabOffset: Double = 0
    // The subtitle bar the user grabbed (the anchor of a group move).
    private var draggedSubID: UUID?
    // Anchor state for middle-mouse panning.
    private var panStartVisibleStart: Double = 0
    private var panStartMouseX: CGFloat = 0

    private static let markerHitWidth: CGFloat = 12
    private static let barHitHeight: CGFloat = 30   // click-zone height at bottom for subtitle bars

    // ── Palette ────────────────────────────────────────────────────────
    private static let bg              = CGColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1.00)
    // Vertical background gradient (top → bottom) for a DAW-like lane.
    private static let bgTop           = CGColor(red: 0.11, green: 0.115, blue: 0.14, alpha: 1.00)
    private static let bgBottom        = CGColor(red: 0.06, green: 0.06, blue: 0.08, alpha: 1.00)
    private static let centerLine      = CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 0.06)
    // Waveform (blue) — bars outside speech regions
    private static let wavePlayed      = CGColor(red: 0.22, green: 0.75, blue: 0.95, alpha: 0.92)
    private static let waveUnplayed    = CGColor(red: 0.22, green: 0.75, blue: 0.95, alpha: 0.58)
    // Waveform (yellow) — bars inside speech-detected regions
    private static let speechPlayed    = CGColor(red: 1.00, green: 0.85, blue: 0.10, alpha: 0.95)
    private static let speechUnplayed  = CGColor(red: 1.00, green: 0.85, blue: 0.10, alpha: 0.65)
    // Subtitle region fills — kept very light so waveform shows through
    private static let regionDimmed    = CGColor(red: 0.40, green: 0.42, blue: 0.50, alpha: 0.05)
    // Subtitle label bars (solid bottom strip)
    private static let barDimmed       = CGColor(red: 0.35, green: 0.37, blue: 0.45, alpha: 0.38)
    // Region edge lines
    private static let edgeDimmed      = CGColor(red: 0.50, green: 0.52, blue: 0.62, alpha: 0.22)
    // Playhead
    private static let playheadColor   = CGColor(red: 1.00, green: 0.24, blue: 0.24, alpha: 0.96)

    // Waveform envelope gradient colours (shared by the base render and the
    // per-frame "played" overlay).
    private static let wfCyDark:  (CGFloat, CGFloat, CGFloat) = (0.13, 0.45, 0.62)
    private static let wfCyBright:(CGFloat, CGFloat, CGFloat) = (0.36, 0.86, 1.00)
    private static let wfYlDark:  (CGFloat, CGFloat, CGFloat) = (0.70, 0.55, 0.06)
    private static let wfYlBright:(CGFloat, CGFloat, CGFloat) = (1.00, 0.92, 0.32)
    private static let wfUnplayed: CGFloat = 0.55
    private static let wfPlayed:   CGFloat = 0.96

    // MARK: Static-content cache
    //
    // During playback only the playhead (and the "played" brightening left of
    // it) move; the waveform envelope, spectrogram, ruler and subtitle bands are
    // identical frame-to-frame. Re-rendering all of that at 60 Hz congests the
    // MAIN thread and stalls the timecode readout. So we render the static
    // layers once into an image and per-frame just blit it + draw the moving
    // parts. The cache is invalidated (in updateNSView) only when a non-time
    // input actually changes.
    fileprivate var staticCache: NSImage?
    fileprivate var cacheSignature: Int = .min
    private var cacheBoundsSize: CGSize = .zero
    /// Waveform envelope path + speech rects, captured during the static render
    /// so the per-frame "played" overlay can reuse them without rebuilding.
    private var cachedWavePath: CGPath?
    private var cachedSpeechRects: [CGRect] = []
    private var cachedWaveformDimmed = false

    // MARK: Timer

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { startTimer() } else { stopTimer() }
    }

    private func startTimer() {
        guard frameLink == nil else { return }
        let target = WaveformFrameLinkTarget { [weak self] in
            guard let self else { return false }
            self.frameTick()
            return true
        }
        let link = displayLink(target: target, selector: #selector(WaveformFrameLinkTarget.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        frameLink = link
    }

    private func frameTick() {
        if let time = timeProvider?() { follow(time: time, now: CFAbsoluteTimeGetCurrent()) }
        needsDisplay = true
    }

    /// The host's playhead, from a SwiftUI update. Taken only until the
    /// view's own clock has a reading: the host's value is the engine's
    /// published one, up to a tick older, and writing it between ticks drew
    /// the playhead a frame back and then forth again.
    func takeHostTime(_ time: Double) {
        guard lastTimerTime == nil else { return }
        currentTime = time
    }

    /// One tick of the playhead follow, with the time the timer just read.
    /// Moves the window only when the playhead moved since the last tick
    /// (a pan with the playhead at rest stays where the user put it) and no
    /// interaction is holding the follow off.
    func follow(time: Double, now: CFAbsoluteTime) {
        // Not `currentTime`: a host that observes the engine has already
        // written the same value there, so the playhead never looked as if
        // it moved and the window never followed.
        let prev = lastTimerTime ?? time
        lastTimerTime = time
        currentTime = time
        guard visibleDuration < totalDuration, abs(time - prev) > 0, now > suppressAutoScrollUntil,
              let newStart = Self.followedStart(playhead: time, visibleStart: visibleStart,
                                                visibleDuration: visibleDuration, totalDuration: totalDuration,
                                                direction: directionProvider?() ?? 0)
        else { return }
        // The window moves here, in the frame that draws the playhead, and
        // the host hears of it at once. Moved later, after a round trip
        // through SwiftUI, the playhead was drawn at the new time over the
        // old window — past the middle — and pulled back a frame later.
        visibleStart = newStart
        invalidateStaticCacheIfInputsChanged()
        (onFollow ?? onZoomPan)?(newStart, visibleDuration)
    }

    /// Auto-scroll: the window start that brings `playhead` back inside the
    /// part of the window it may wander in, by the minimum amount; nil when
    /// it is there already. At rest it may come within 10 % of either edge.
    /// While the picture runs (`direction` positive forward, negative in
    /// reverse) the margin on the side it is heading to is half the window:
    /// the playhead reaches the middle and the timeline scrolls under it, so
    /// the cues coming up are on screen.
    static func followedStart(playhead: Double, visibleStart: Double, visibleDuration: Double,
                              totalDuration: Double, direction: Float) -> Double? {
        let margin = visibleDuration * 0.10
        let lead = visibleDuration * 0.5
        let leftMargin = direction < 0 ? lead : margin
        let rightMargin = direction > 0 ? lead : margin
        let start: Double
        if playhead < visibleStart + leftMargin {
            start = max(0, playhead - leftMargin)
        } else if playhead > visibleStart + visibleDuration - rightMargin {
            start = max(0, min(totalDuration - visibleDuration, playhead - visibleDuration + rightMargin))
        } else {
            return nil
        }
        return start == visibleStart ? nil : start
    }

    private func stopTimer() { frameLink?.invalidate(); frameLink = nil }

    /// Invalidate the static-content cache only when a non-time input actually
    /// changed — a currentTime-only update just re-blits the cache + playhead.
    /// `updateNSView` calls this after pushing every input.
    func invalidateStaticCacheIfInputsChanged() {
        let sig = computeStaticSignature()
        if sig != cacheSignature {
            staticCache = nil
            cacheSignature = sig
        }
    }

    /// Hash of every input that affects the CACHED static content (everything
    /// except the playhead position). When this changes the cache is rebuilt.
    func computeStaticSignature() -> Int {
        var h = Hasher()
        h.combine(renderer.map { ObjectIdentifier($0) })
        h.combine(renderer?.isLoaded ?? false)
        h.combine(renderer?.revision ?? 0)   // partial waveforms while audio is read
        h.combine(renderer?.spectrogramImage != nil)
        h.combine(showSpectrogram)
        h.combine(visibleStart); h.combine(visibleDuration); h.combine(totalDuration)
        // The ruler's labels are drawn into the cache. A start timecode that
        // arrives after the first draw (the probe answers after the picture)
        // left the ruler counting from 00:00:00:00 until something else
        // changed — for a PAD read off a share, the half hour its waveform
        // takes.
        h.combine(timecodeOffset); h.combine(frameRate)
        h.combine(Double(bounds.width)); h.combine(Double(bounds.height))
        h.combine(amplitudeScale)
        h.combine(subtitles.count)
        for s in subtitles {
            h.combine(s.id); h.combine(s.startTime.totalFrames); h.combine(s.endTime.totalFrames)
        }
        h.combine(selectedIDs)
        h.combine(showShotChanges); h.combine(shotChanges)
        h.combine(leaderSeconds ?? -1)
        h.combine(reelBoundaries.count)
        for b in reelBoundaries { h.combine(b.start); h.combine(b.end) }
        // Every marker property the static layer draws: position, colour,
        // name and comment. Hashing only the count left a recoloured, renamed
        // or moved marker on screen as it was until something else changed.
        h.combine(timelineMarkers.count)
        for m in timelineMarkers {
            h.combine(m.id); h.combine(m.time); h.combine(m.color); h.combine(m.name); h.combine(m.comment)
        }
        h.combine(reviewMarkers.count)
        for r in reviewMarkers {
            h.combine(r.time)
            switch r.kind { case .flag: h.combine(0); case .star: h.combine(1); case .text: h.combine(2) }
        }
        h.combine(style.selectedRegion.components ?? []); h.combine(style.selectedEdge.components ?? [])
        h.combine(style.selectedBar.components ?? []); h.combine(style.selectedBarText.components ?? [])
        h.combine(style.region.components ?? []); h.combine(style.edge.components ?? [])
        h.combine(style.bar.components ?? []); h.combine(style.barText.components ?? [])
        h.combine(frameRate.value)
        return h.finalize()
    }

    // MARK: Input

    override public var acceptsFirstResponder: Bool { true }
    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override public func keyDown(with event: NSEvent) {
        let chars = event.charactersIgnoringModifiers
        // Playback shortcuts are handled directly so focus in the waveform view
        // never falls through to `super.keyDown` and beeps.
        if chars == " " {
            onPlayPause?()
            return
        }
        if chars == "j" && !event.modifierFlags.contains(.command) {
            onReverse?()
            return
        }
        if chars == "k" && !event.modifierFlags.contains(.command) {
            onPause?()
            return
        }
        if chars == "l" && !event.modifierFlags.contains(.command) {
            onForward?()
            return
        }
        if chars == "i" && !event.modifierFlags.contains(.command) {
            onMarkIn?()
            return
        }
        if chars == "o" && !event.modifierFlags.contains(.command) {
            onMarkOut?()
            return
        }
        if chars == "m" && !event.modifierFlags.contains(.command) {
            onAddMarker?(currentTime)
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return or Enter
            onConfirmSpotting?()
            return
        }
        switch event.keyCode {
        case 123: // ←  previous frame
            stepFrame(-1); return
        case 124: // →  next frame
            stepFrame(1); return
        case 126: // ↑  previous subtitle
            onPrevSubtitle?(); return
        case 125: // ↓  next subtitle
            onNextSubtitle?(); return
        default:
            break
        }
        super.keyDown(with: event)
    }

    /// Step the playhead by `delta` frames using the current frame rate.
    private func stepFrame(_ delta: Int) {
        let fps = frameRate.value
        guard fps > 0 else { return }
        let frameDur = 1.0 / fps
        let target = max(0, min(totalDuration, currentTime + Double(delta) * frameDur))
        onSeek?(target)
    }

    enum SpottingPhase { case idle, inSet, bothSet }
    var spottingPhase: SpottingPhase = .idle

    override public func mouseDown(with event: NSEvent) {
        // 0. Timeline markers (pins hanging from the ruler): double-click a pin
        //    to edit its comment, single-click-drag to move it.
        if let markerID = hitTestMarker(event: event) {
            if event.clickCount >= 2 {
                onEditMarker?(markerID)
                return
            }
            dragging = .marker(markerID)
            needsDisplay = true
            return
        }

        // 1. If spotting markers exist and user clicks on one, start dragging it
        if let target = hitTestSpottingMarker(event: event) {
            dragging = target
            onEdgeDragBegan?(timeFromEvent(event))
            // Don't move the marker on initial click — only on drag
            needsDisplay = true
            return
        }

        // 2. If the user grabs the selected subtitle's IN/OUT diamond, retime it
        if let edge = hitTestSelectedMarker(event: event) {
            dragging = edge
            onEdgeDragBegan?(timeFromEvent(event))
            needsDisplay = true
            return
        }

        // 3. If click is in the bottom bar zone, begin dragging the whole block
        //    (retimes IN+OUT together). If the grabbed bar is already part of a
        //    multi-selection, keep that selection so the whole group moves;
        //    otherwise select just this one.
        if let subID = hitTestSubtitleBar(event: event) {
            // Double-click a subtitle bar → select it and open the editor for typing.
            if event.clickCount >= 2 {
                onEditSubtitle?(subID)
                return
            }
            if !selectedIDs.contains(subID) { onSelectSubtitle?(subID) }
            if let sub = subtitles.first(where: { $0.id == subID }) {
                dragGrabOffset = timeFromEvent(event) - (sub.startTime.seconds - timecodeOffset)
                draggedSubID = subID
                dragging = .subtitleRegion
            }
            return
        }

        // 3. If both markers are set, clicking the waveform seeks the playhead
        //    (user must use Enter/+ button to confirm — no auto-create on click)
        // 4. Normal click: seek playhead, and start scrubbing it.
        dragging = .playhead
        seekTo(event: event)
        onPlayheadScrubBegan?(timeFromEvent(event))
    }

    override public func mouseDragged(with event: NSEvent) {
        guard let target = dragging else {
            seekTo(event: event)
            return
        }
        let t = timeFromEvent(event)
        switch target {
        case .playhead:
            seekTo(event: event)
            onPlayheadScrubChanged?(t)
            return
        case .subtitleRegion:
            guard let id = draggedSubID else { return }
            suppressAutoScrollUntil = CFAbsoluteTimeGetCurrent() + 0.5
            onMoveSelected?(id, t - dragGrabOffset)
            return
        case .panTimeline:
            // Panning is driven by otherMouseDragged; nothing to do here.
            return
        case .marker(let id):
            onMoveMarker?(id, max(0, t))
            return
        case .selectedIn:
            onSetSelectedIn?(t)
            onEdgeDragChanged?(t)
            return
        case .selectedOut:
            onSetSelectedOut?(t)
            onEdgeDragChanged?(t)
            return
        case .inPoint:
            spottingIn = t
            onSpottingInChanged?(t)
            onEdgeDragChanged?(t)
            // If we drag the IN marker while only IN was set, we're still in inSet
            // If both were set, dragging IN stays in bothSet
        case .outPoint:
            spottingOut = t
            onSpottingOutChanged?(t)
            onEdgeDragChanged?(t)
            // Dragging the OUT marker: when phase is inSet (only IN set, starting to drag OUT),
            // transition to bothSet once OUT has a value
            if spottingPhase == .inSet && spottingIn != nil {
                spottingPhase = .bothSet
                // Reconcile with SwiftUI
                if let sIn = spottingIn, let sOut = spottingOut, sIn > sOut {
                    spottingIn = sOut
                    spottingOut = sIn
                    onSpottingInChanged?(sOut)
                    onSpottingOutChanged?(sIn)
                }
            }
        }
        needsDisplay = true
    }

    override public func mouseUp(with event: NSEvent) {
        // No auto-confirmation — the user must press Enter or click the + button
        // to create the subtitle. We just end the drag here.
        //
        // Shot-change snapping on drop (Netflix convention): when the released
        // edge lands within ±6 frames of a detected cut, pull an IN point onto
        // the cut and an OUT point to 2 frames before it. Gated on
        // `showShotChanges` so snapping only happens when the markers are
        // visible (predictable for the user).
        if let target = dragging {
            let t = timeFromEvent(event)
            switch target {
            case .selectedIn:
                let snapped = snappedToShotChange(t, isStart: true)
                if snapped != t { onSetSelectedIn?(snapped) }
            case .selectedOut:
                let snapped = snappedToShotChange(t, isStart: false)
                if snapped != t { onSetSelectedOut?(snapped) }
            case .inPoint:
                let snapped = snappedToShotChange(t, isStart: true)
                if snapped != t {
                    spottingIn = snapped
                    onSpottingInChanged?(snapped)
                    needsDisplay = true
                }
            case .outPoint:
                let snapped = snappedToShotChange(t, isStart: false)
                if snapped != t {
                    spottingOut = snapped
                    onSpottingOutChanged?(snapped)
                    needsDisplay = true
                }
            case .subtitleRegion, .panTimeline, .playhead, .marker:
                break   // whole-bar moves / panning / seeks / markers don't snap
            }
            switch target {
            case .selectedIn, .selectedOut, .inPoint, .outPoint:
                onEdgeDragEnded?()   // host returns the playhead and stops scrub audio
            case .playhead:
                onPlayheadScrubEnded?()   // playhead stays where it was dropped
            default:
                break
            }
        }
        dragging = nil
        draggedSubID = nil
    }

    /// Snap a dropped edge time to a nearby shot change: an IN point lands ON
    /// the cut, an OUT point lands 2 frames before it (the Netflix timing
    /// convention), when the drop is within ±6 frames of a cut. Returns `t`
    /// unchanged when shot changes are hidden or none is close enough.
    private func snappedToShotChange(_ t: Double, isStart: Bool) -> Double {
        guard showShotChanges, !shotChanges.isEmpty else { return t }
        let fps = frameRate.value
        guard fps > 0 else { return t }
        let frameDur = 1.0 / fps
        let tolerance = 6.0 * frameDur + 1e-9
        var nearest: Double?
        var best = Double.infinity
        for cut in shotChanges {
            let d = abs(cut - t)
            if d < best { best = d; nearest = cut }
        }
        guard let cut = nearest, best <= tolerance else { return t }
        return isStart ? cut : max(0, cut - 2 * frameDur)
    }

    // ── Middle-mouse panning (⌘ + middle button) ───────────────────────
    // Grab-and-drag the visible window left/right. buttonNumber 2 = middle.
    override public func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2,
              totalDuration > 0, visibleDuration > 0,
              visibleDuration < totalDuration else {
            super.otherMouseDown(with: event); return
        }
        dragging = .panTimeline
        panStartVisibleStart = visibleStart
        panStartMouseX = convert(event.locationInWindow, from: nil).x
        NSCursor.closedHand.set()
    }

    override public func otherMouseDragged(with event: NSEvent) {
        guard dragging == .panTimeline, visibleDuration > 0 else {
            super.otherMouseDragged(with: event); return
        }
        let x = convert(event.locationInWindow, from: nil).x
        let pps = Double(bounds.width) / visibleDuration
        // Drag right → reveal earlier time (window moves left), so subtract dx.
        let newStart = max(0, min(totalDuration - visibleDuration,
                                  panStartVisibleStart - Double(x - panStartMouseX) / pps))
        suppressAutoScrollUntil = CFAbsoluteTimeGetCurrent() + 0.5
        onZoomPan?(newStart, visibleDuration)
    }

    override public func otherMouseUp(with event: NSEvent) {
        if dragging == .panTimeline {
            dragging = nil
            NSCursor.arrow.set()
        } else {
            super.otherMouseUp(with: event)
        }
    }

    /// The marker whose pin is under the cursor, if any. Only the top strip
    /// (where the pennant head + label sit) is a grab zone, so clicks lower down
    /// still seek or hit subtitle bars.
    private func hitTestMarker(event: NSEvent) -> UUID? {
        guard !timelineMarkers.isEmpty, visibleDuration > 1e-6 else { return nil }
        let pt = convert(event.locationInWindow, from: nil)
        guard pt.y >= bounds.height - 28 else { return nil }
        let hitW = Self.markerHitWidth
        var best: (id: UUID, dx: CGFloat)?
        for marker in timelineMarkers {
            guard let x = markerX(marker) else { continue }
            let dx = pt.x - x
            if dx >= -hitW && dx <= hitW + 12 {
                let adx = abs(dx)
                if best == nil || adx < best!.dx { best = (marker.id, adx) }
            }
        }
        return best?.id
    }

    private func hitTestSpottingMarker(event: NSEvent) -> DragTarget? {
        guard visibleDuration > 1e-6 else { return nil }
        let pt = convert(event.locationInWindow, from: nil)
        let x = pt.x
        let y = pt.y
        // Hit zone: vertical band ±markerHitWidth around the line, plus the diamond handle area
        // Diamond is at y ≈ bounds.height - 16 (near top in flipped coords, bottom in screen coords)
        let hitW = Self.markerHitWidth
        let diamondY = bounds.height - 16  // matches drawSpottingMarker hy
        let diamondHitSize: CGFloat = 14     // a bit larger than the visual diamond (hs=6)
        if let sIn = spottingIn {
            let inX = CGFloat(sIn - visibleStart) / CGFloat(visibleDuration) * bounds.width
            // Check vertical line proximity
            if abs(x - inX) <= hitW { return .inPoint }
            // Check diamond handle proximity
            if abs(x - inX) <= diamondHitSize && abs(y - diamondY) <= diamondHitSize { return .inPoint }
        }
        if let sOut = spottingOut {
            let outX = CGFloat(sOut - visibleStart) / CGFloat(visibleDuration) * bounds.width
            if abs(x - outX) <= hitW { return .outPoint }
            if abs(x - outX) <= diamondHitSize && abs(y - diamondY) <= diamondHitSize { return .outPoint }
        }
        return nil
    }

    /// Hit-test the selected subtitle's IN/OUT diamonds/lines. Active only in the
    /// upper area so it doesn't steal clicks from the bottom bar-selection zone.
    private func hitTestSelectedMarker(event: NSEvent) -> DragTarget? {
        guard visibleDuration > 1e-6,
              let idx = subtitles.firstIndex(where: { selectedIDs.contains($0.id) })
        else { return nil }
        let pt = convert(event.locationInWindow, from: nil)
        guard pt.y >= Self.barHitHeight else { return nil }

        let (inX, outX) = inOutX(sub: subtitles[idx])
        let hitW = Self.markerHitWidth
        let dIn  = abs(pt.x - inX)
        let dOut = abs(pt.x - outX)
        if dIn <= hitW, dIn <= dOut { return .selectedIn }
        if dOut <= hitW            { return .selectedOut }
        return nil
    }

    /// Check whether the click landed on a subtitle bottom bar.
    /// The bar zone is the bottom `barHitHeight` pixels of the view, matching the drawn label bars.
    private func hitTestSubtitleBar(event: NSEvent) -> UUID? {
        guard visibleDuration > 1e-6 else { return nil }
        let pt = convert(event.locationInWindow, from: nil)
        guard pt.y < Self.barHitHeight else { return nil }
        let timeAtClick = visibleStart + Double(pt.x / bounds.width) * visibleDuration
        // Walk subtitles in reverse so the topmost (last-drawn, visually on top) wins
        for sub in subtitles.reversed() {
            let start = sub.startTime.seconds - timecodeOffset
            let end = sub.endTime.seconds - timecodeOffset
            if timeAtClick >= start && timeAtClick <= end {
                return sub.id
            }
        }
        return nil
    }

    override public func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    private var trackingArea: NSTrackingArea?
    override public func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingArea { removeTrackingArea(ta) }
        let ta = NSTrackingArea(rect: bounds,
                                options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                owner: self, userInfo: nil)
        addTrackingArea(ta)
        trackingArea = ta
    }

    /// Show a left/right resize cursor over any draggable marker so the user
    /// knows the IN/OUT diamonds can be grabbed.
    override public func mouseMoved(with event: NSEvent) {
        if hitTestSelectedMarker(event: event) != nil || hitTestSpottingMarker(event: event) != nil {
            NSCursor.resizeLeftRight.set()
        } else if hitTestSubtitleBar(event: event) != nil {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    private func timeFromEvent(_ event: NSEvent) -> Double {
        guard visibleDuration > 0 else { return 0 }
        let x = convert(event.locationInWindow, from: nil).x
        let t = visibleStart + Double(x / bounds.width) * visibleDuration
        return max(0, min(totalDuration, t))
    }

    private func seekTo(event: NSEvent) {
        guard visibleDuration > 0 else { return }
        let x = convert(event.locationInWindow, from: nil).x
        let t = visibleStart + Double(x / bounds.width) * visibleDuration
        onSeek?(snappedToFrameAtDeepZoom(max(0, min(totalDuration, t))))
    }

    /// Frame magnetism (#59): once a single frame spans a few pixels, quantize
    /// the playhead to whole frames so frame-accurate positioning doesn't
    /// land between frames. Below the threshold the raw time is kept.
    private func snappedToFrameAtDeepZoom(_ t: Double) -> Double {
        let fps = frameRate.value
        guard fps > 0, visibleDuration > 1e-6 else { return t }
        let framePx = Double(bounds.width) / visibleDuration / fps
        guard framePx >= 4 else { return t }
        return (t * fps).rounded() / fps
    }

    /// Vertical scroll → zoom keeping the **playhead centred**.
    /// Horizontal scroll → pan.
    override public func scrollWheel(with event: NSEvent) {
        guard totalDuration > 0, visibleDuration > 0 else { return }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let pps = Double(bounds.width) / visibleDuration
        // Wheel mice report whole-notch deltas (no precise trackpad stream),
        // which at 1:1 content mapping pans only a few pixels per notch —
        // boost those (#59). Trackpads stay 1:1 (content follows the finger).
        let panBoost: Double = event.hasPreciseScrollingDeltas ? 1.0 : 8.0
        // ⌘ + scroll wheel → pan the timeline left/right. A plain wheel mouse
        // only scrolls vertically, so fold the dominant axis into the pan.
        if event.modifierFlags.contains(.command) {
            let delta = abs(dx) > abs(dy) ? dx : dy
            suppressAutoScrollUntil = CFAbsoluteTimeGetCurrent() + 0.5
            pan(by: -Double(delta) * panBoost / pps)
            return
        }
        if abs(dy) > abs(dx) {
            // Gentle exponential zoom. `scrollingDeltaY` can spike large with
            // momentum / precise trackpads, so clamp it and use a small per-unit
            // base — the old pow(1.08, dy) zoomed far too fast (issue #30).
            // Scroll up (dy > 0) zooms IN (#59 — the old mapping was inverted).
            let step = max(-20, min(20, dy))
            zoomCentred(factor: pow(1.02, Double(-step)))
        } else {
            pan(by: -Double(dx) * panBoost / pps)
        }
    }

    /// Trackpad pinch → zoom keeping the playhead centred.
    override public func magnify(with event: NSEvent) {
        guard totalDuration > 0, visibleDuration > 0 else { return }
        zoomCentred(factor: 1.0 / max(0.1, 1.0 + Double(event.magnification)))
    }

    /// Zoom so the playhead stays in the centre of the view (wherever it is).
    private func zoomCentred(factor: Double) {
        let minDur: Double = 1.0
        let newDur   = max(minDur, min(totalDuration, visibleDuration * factor))
        let newStart = max(0, min(totalDuration - newDur, currentTime - newDur / 2))
        onZoomPan?(newStart, newDur)
    }

    private func pan(by dt: Double) {
        let newStart = max(0, min(totalDuration - visibleDuration, visibleStart + dt))
        onZoomPan?(newStart, visibleDuration)
    }

    // MARK: Drawing

    override public func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let hasDuration = totalDuration > 1e-6
        let hasVisible  = visibleDuration > 1e-6

        if !hasDuration || !hasVisible {
            drawBackground(ctx: ctx)
            drawPlaceholder(ctx: ctx)
            return
        }

        // Rebuild the cached static content only when it's stale (invalidated in
        // updateNSView on a real input change, or on a resize).
        if staticCache == nil || cacheBoundsSize != bounds.size {
            rebuildStaticCache()
            cacheBoundsSize = bounds.size
        }
        // Blit the static layers (background, spectrogram, waveform base, shot
        // changes, subtitle bands, ruler, markers) — a single cheap copy.
        staticCache?.draw(in: bounds, from: .zero, operation: .copy, fraction: 1.0)

        // Per-frame moving parts only:
        drawWaveformPlayed(ctx: ctx)   // brighten the waveform left of the playhead
        drawPlayhead(ctx: ctx)
        drawSpottingRange(ctx: ctx)
    }

    /// Background vertical gradient (falls back to a flat fill).
    private func drawBackground(ctx: CGContext) {
        if let grad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [Self.bgTop, Self.bgBottom] as CFArray, locations: [0, 1]) {
            ctx.saveGState()
            ctx.clip(to: bounds)
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: bounds.maxY),
                end: CGPoint(x: 0, y: bounds.minY),
                options: [])
            ctx.restoreGState()
        } else {
            ctx.setFillColor(Self.bg)
            ctx.fill(bounds)
        }
    }

    /// Renders all playhead-independent layers into `staticCache`.
    private func rebuildStaticCache() {
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { staticCache = nil; cachedWavePath = nil; return }
        let img = NSImage(size: size)
        img.lockFocus()
        if let ctx = NSGraphicsContext.current?.cgContext {
            drawBackground(ctx: ctx)
            if let leaderEnd = leaderSeconds, leaderEnd > 0 { drawLeaderRegion(ctx: ctx, end: leaderEnd) }
            if !reelBoundaries.isEmpty { drawReelRegions(ctx: ctx) }
            let spectrogramShown = showSpectrogram && renderer?.spectrogramImage != nil
            cachedWaveformDimmed = spectrogramShown
            if spectrogramShown, let r = renderer { drawSpectrogram(ctx: ctx, renderer: r) }
            cachedWavePath = nil
            // A waveform still being read is drawn as far as it goes.
            if let r = renderer, r.isLoaded || r.loadProgress != nil {
                if spectrogramShown {
                    ctx.saveGState(); ctx.setAlpha(0.55)
                    drawWaveformBase(ctx: ctx, renderer: r)
                    ctx.restoreGState()
                } else {
                    drawWaveformBase(ctx: ctx, renderer: r)
                }
            }
            if showShotChanges, !shotChanges.isEmpty { drawShotChanges(ctx: ctx) }
            drawSubtitleRegions(ctx: ctx)
            drawRuler(ctx: ctx)
            if !reviewMarkers.isEmpty { drawReviewMarkers(ctx: ctx) }
            if !timelineMarkers.isEmpty { drawTimelineMarkers(ctx: ctx) }
        }
        img.unlockFocus()
        staticCache = img
    }

        // MARK: Ruler

    private func drawRuler(ctx: CGContext) {
        guard visibleDuration > 1e-6 else { return }
        let pps = bounds.width / CGFloat(visibleDuration)
        let interval = rulerInterval(pps: pps)
        guard interval > 0 else { return }

        // Frame grid (#59): at frame-level zoom, draw a faint vertical line
        // per frame so the ruler's frame quantum is visible.
        let fps = frameRate.value
        if fps > 0 {
            let framePx = pps / CGFloat(fps)
            if framePx >= 6 {
                let frameDur = 1.0 / fps
                let end = visibleStart + visibleDuration
                var ft = (visibleStart / frameDur).rounded(.up) * frameDur
                ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.06))
                ctx.setLineWidth(0.5)
                while ft <= end {
                    let x = CGFloat(ft - visibleStart) * pps
                    if x >= 0, x <= bounds.width {
                        ctx.move(to: CGPoint(x: x, y: 0))
                        ctx.addLine(to: CGPoint(x: x, y: bounds.height))
                    }
                    ft += frameDur
                }
                ctx.strokePath()
            }
        }

        let labelY = bounds.height - 22   // flipped-up: near visual top
        var t = (visibleStart / interval).rounded(.up) * interval
        let end = visibleStart + visibleDuration
        let tickColor = CGColor(red: 1, green: 1, blue: 1, alpha: 0.20)

        while t <= end {
            let x = CGFloat(t - visibleStart) * pps
            if x >= 0, x <= bounds.width {
                ctx.setStrokeColor(tickColor)
                ctx.setLineWidth(0.5)
                ctx.move(to: CGPoint(x: x, y: bounds.height))
                ctx.addLine(to: CGPoint(x: x, y: bounds.height - 7))
                ctx.strokePath()

                // Ruler labels: composition time, consistent with the cue
                // table and the export slicing. Reel-local time appears only
                // as the auxiliary badge next to the playhead timecode.
                let tc  = Timecode.fromSeconds(t + timecodeOffset, frameRate: frameRate)
                let str = tc.smpteString as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: 8, weight: .regular),
                    .foregroundColor: NSColor.white.withAlphaComponent(0.5)
                ]
                str.draw(at: NSPoint(x: x + 2, y: labelY), withAttributes: attrs)
            }
            t += interval
        }
    }

    private func rulerInterval(pps: CGFloat) -> Double {
        let minPx: CGFloat = 80
        let spm = Double(minPx / max(pps, 0.01))
        for i: Double in [0.04, 0.1, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600] {
            if i >= spm { return i }
        }
        return 600
    }

    // MARK: Spectrogram

    /// Blit the visible slice of the precomputed spectrogram, scaled to the
    /// view. The pyramid level is chosen so that one image column covers at
    /// most about one device pixel: zoomed out, that level has already averaged
    /// the analysis columns together, and zoomed in, the context's bilinear
    /// filter smooths the stretch instead of showing each cell as a block. We
    /// crop to the integer columns covering the window (plus one each side so
    /// the filter has neighbours at the edges) and place the crop at the exact
    /// time-mapped x so it stays aligned with the waveform/ruler.
    private func drawSpectrogram(ctx: CGContext, renderer: WaveformRenderer) {
        guard let spec = renderer.spectrogram,
              spec.hopSeconds > 0, spec.frames > 0,
              visibleDuration > 1e-6 else { return }
        let pyramid: SpectrogramImagePyramid
        if let p = renderer.spectrogramPyramid {
            pyramid = p
        } else if let image = renderer.spectrogramImage {
            pyramid = SpectrogramImagePyramid(levels: [image])
        } else {
            return
        }

        let pps = bounds.width / CGFloat(visibleDuration)
        let deviceScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let columnsPerPixel = 1.0 / (Double(pps) * Double(deviceScale) * spec.hopSeconds)
        let (image, stride) = pyramid.level(forColumnsPerPixel: columnsPerPixel)
        let colSeconds = spec.hopSeconds * Double(stride)

        let firstCol = max(0, Int((visibleStart / colSeconds).rounded(.down)) - 1)
        let lastCol  = min(image.width, Int(((visibleStart + visibleDuration) / colSeconds).rounded(.up)) + 1)
        guard lastCol > firstCol else { return }

        guard let crop = image.cropping(to: CGRect(
            x: firstCol, y: 0, width: lastCol - firstCol, height: image.height)) else { return }

        let x0 = CGFloat(Double(firstCol) * colSeconds - visibleStart) * pps
        let x1 = CGFloat(Double(lastCol) * colSeconds - visibleStart) * pps

        ctx.saveGState()
        ctx.clip(to: bounds)
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: x0, y: 0, width: x1 - x0, height: bounds.height))
        ctx.restoreGState()
    }

    // MARK: Waveform

    /// Builds the waveform envelope + speech rects, caches them for the
    /// per-frame "played" overlay, and draws the FUTURE (dim) fill. Called only
    /// while rendering the static cache.
    private func drawWaveformBase(ctx: CGContext, renderer: WaveformRenderer) {
        // One value per pixel → a smooth, continuous envelope (no bars, no flicker).
        let pxCount = max(2, Int(bounds.width.rounded()))
        let sf = max(0.0, min(1.0, visibleStart / totalDuration))
        let ef = max(sf, min(1.0, (visibleStart + visibleDuration) / totalDuration))
        var samples = renderer.downsampledRange(count: pxCount, startFraction: sf, endFraction: ef)
        if samples.isEmpty { samples = renderer.downsampled(count: pxCount) }
        guard samples.count >= 2 else { cachedWavePath = nil; return }
        let count = samples.count

        let cy   = bounds.height * 0.50
        let maxH = bounds.height * 0.82
        let dx   = bounds.width / CGFloat(count - 1)

        // Faint center baseline (skip when the spectrogram is the focus).
        if !showSpectrogram {
            ctx.setFillColor(Self.centerLine)
            ctx.fill(CGRect(x: 0, y: cy - 0.5, width: bounds.width, height: 1))
        }

        // Mirrored envelope: top edge left→right, bottom edge right→left, closed.
        // `amplitudeScale` boosts quiet material; clamp to the envelope so tall
        // peaks flatten at the top edge instead of overflowing the pane.
        let gain = max(1.0, amplitudeScale)
        let halfCap = maxH * 0.5
        func halfHeight(_ i: Int) -> CGFloat {
            min(halfCap, max(0.6, CGFloat(samples[i]) * halfCap * CGFloat(gain)))
        }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: cy + halfHeight(0)))
        for i in 1..<count { path.addLine(to: CGPoint(x: CGFloat(i) * dx, y: cy + halfHeight(i))) }
        for i in stride(from: count - 1, through: 0, by: -1) {
            path.addLine(to: CGPoint(x: CGFloat(i) * dx, y: cy - halfHeight(i)))
        }
        path.closeSubpath()

        let speechRects = speechXRects()
        cachedWavePath = path
        cachedSpeechRects = speechRects

        let topY = cy + maxH / 2
        let botY = cy - maxH / 2
        // Future (dim) fill everywhere; the "played" brightening is per-frame.
        fillEnvelope(ctx: ctx, path: path, topY: topY, botY: botY,
                     dark: Self.wfCyDark, bright: Self.wfCyBright, alpha: Self.wfUnplayed, extraClip: nil)
        if !speechRects.isEmpty {
            fillEnvelope(ctx: ctx, path: path, topY: topY, botY: botY,
                         dark: Self.wfYlDark, bright: Self.wfYlBright, alpha: Self.wfUnplayed, extraClip: speechRects)
        }
    }

    /// Per-frame: brighten the waveform to the LEFT of the playhead, reusing the
    /// cached path/speech rects so nothing is rebuilt each frame.
    private func drawWaveformPlayed(ctx: CGContext) {
        guard let path = cachedWavePath, visibleDuration > 1e-6 else { return }
        let phX = CGFloat((currentTime - visibleStart) / visibleDuration) * bounds.width
        guard phX > 0 else { return }
        let cy = bounds.height * 0.50
        let maxH = bounds.height * 0.82
        let topY = cy + maxH / 2
        let botY = cy - maxH / 2
        let playedClip = CGRect(x: 0, y: 0, width: min(phX, bounds.width), height: bounds.height)
        ctx.saveGState()
        if cachedWaveformDimmed { ctx.setAlpha(0.55) }   // match the spectrogram-dimmed base
        fillEnvelope(ctx: ctx, path: path, topY: topY, botY: botY,
                     dark: Self.wfCyDark, bright: Self.wfCyBright, alpha: Self.wfPlayed, extraClip: [playedClip])
        if !cachedSpeechRects.isEmpty {
            fillEnvelope(ctx: ctx, path: path, topY: topY, botY: botY,
                         dark: Self.wfYlDark, bright: Self.wfYlBright, alpha: Self.wfPlayed,
                         extraClip: intersect(cachedSpeechRects, playedClip))
        }
        ctx.restoreGState()
    }

    /// Fills the envelope `path` (optionally intersected with `extraClip`) with a
    /// vertical gradient that is brightest along the centre line.
    private func fillEnvelope(ctx: CGContext, path: CGPath, topY: CGFloat, botY: CGFloat,
                              dark: (CGFloat, CGFloat, CGFloat), bright: (CGFloat, CGFloat, CGFloat),
                              alpha: CGFloat, extraClip: [CGRect]?) {
        if let extraClip, extraClip.isEmpty { return }
        guard let grad = Self.verticalGradient(dark: dark, bright: bright, alpha: alpha) else { return }
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        if let extraClip { ctx.clip(to: extraClip) }
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: topY), end: CGPoint(x: 0, y: botY),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    /// The detected speech regions mapped to on-screen x-rects (for yellow fill).
    private func speechXRects() -> [CGRect] {
        guard let regions = renderer?.speechRegions, !regions.isEmpty, visibleDuration > 1e-6 else { return [] }
        let w = bounds.width
        var rects: [CGRect] = []
        for r in regions {
            let x0 = CGFloat((r.startSeconds - visibleStart) / visibleDuration) * w
            let x1 = CGFloat((r.endSeconds - visibleStart) / visibleDuration) * w
            let a = max(0, min(w, x0)), b = max(0, min(w, x1))
            if b > a { rects.append(CGRect(x: a, y: 0, width: b - a, height: bounds.height)) }
        }
        return rects
    }

    private func intersect(_ rects: [CGRect], _ clip: CGRect) -> [CGRect] {
        rects.map { $0.intersection(clip) }.filter { !$0.isNull && $0.width > 0 }
    }

    /// Vertical gradient that is `dark` at the edges and `bright` at the centre.
    private static func verticalGradient(
        dark: (CGFloat, CGFloat, CGFloat), bright: (CGFloat, CGFloat, CGFloat), alpha: CGFloat
    ) -> CGGradient? {
        let colors = [
            CGColor(red: dark.0,   green: dark.1,   blue: dark.2,   alpha: alpha),
            CGColor(red: bright.0, green: bright.1, blue: bright.2, alpha: alpha),
            CGColor(red: dark.0,   green: dark.1,   blue: dark.2,   alpha: alpha),
        ] as CFArray
        return CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors,
                          locations: [0, 0.5, 1])
    }

    // MARK: Shot changes

    private static let shotChangeColor = CGColor(red: 1.00, green: 0.58, blue: 0.10, alpha: 0.72)

    /// Thin full-height vertical lines at each detected cut. Drawn after the
    /// waveform but before the subtitle regions/bars so cues stay readable.
    private func drawShotChanges(ctx: CGContext) {
        guard visibleDuration > 1e-6 else { return }
        let pps = bounds.width / CGFloat(visibleDuration)
        ctx.setStrokeColor(Self.shotChangeColor)
        ctx.setLineWidth(1)
        for cut in shotChanges {
            // shotChanges is ascending — stop once past the right edge.
            if cut > visibleStart + visibleDuration { break }
            let x = CGFloat(cut - visibleStart) * pps
            guard x >= -1, x <= bounds.width + 1 else { continue }
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: bounds.height))
        }
        ctx.strokePath()
    }

    // MARK: Counting leader

    // Amber diagonal-safe band + a solid boundary line at the programme start.
    private static let leaderFill = CGColor(red: 0.95, green: 0.62, blue: 0.10, alpha: 0.14)
    private static let leaderEdge = CGColor(red: 1.00, green: 0.68, blue: 0.16, alpha: 0.80)

    // MARK: Multi-reel DCP regions

    /// Tints each reel with ITS OWN colour from the shared `ReelPalette` —
    /// the same ramp AlphaDCP tints its reel rows and reel timeline with, so
    /// reel 3 is the same turquoise in the application that builds the package
    /// and in the one that spots its subtitles. Draws a boundary line at each
    /// reel start and captions each reel R1, R2, … The first reel stays
    /// untinted (the default background) so the bands read as "new reel starts
    /// here" rather than as a full-width wash.
    private func drawReelRegions(ctx: CGContext) {
        guard visibleDuration > 1e-6 else { return }
        let pps = bounds.width / CGFloat(visibleDuration)
        for (i, reel) in reelBoundaries.enumerated() {
            let x0 = CGFloat(reel.start - visibleStart) * pps
            let x1 = CGFloat(reel.end - visibleStart) * pps
            let cx0 = max(0, min(bounds.width, x0))
            let cx1 = max(0, min(bounds.width, x1))
            if i > 0, cx1 > cx0 {
                ctx.setFillColor(ReelPalette.bandFill(i))
                ctx.fill(CGRect(x: cx0, y: 0, width: cx1 - cx0, height: bounds.height))
            }
            // Boundary line at each reel start (reel 1's at t=0 only if visible).
            if i > 0, x0 >= -1, x0 <= bounds.width + 1 {
                ctx.setStrokeColor(ReelPalette.bandEdge(i))
                ctx.setLineWidth(1.5)
                ctx.move(to: CGPoint(x: x0, y: 0))
                ctx.addLine(to: CGPoint(x: x0, y: bounds.height))
                ctx.strokePath()
            }
            // "R<n>" caption at the reel's left edge when there's room.
            if cx1 - cx0 > 26 {
                let s = "R\(i + 1)" as NSString
                let a: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 8, weight: .semibold),
                    .foregroundColor: ReelPalette.bandLabel(i),
                ]
                drawTextGuarded(s, attributes: a) { _ in
                    NSPoint(x: cx0 + 4, y: bounds.height - 44)
                }
            }
        }
    }

    /// Shades the counting-leader span [0, end] (media seconds) and draws a
    /// bright boundary line at `end` = the programme start (round hour).
    private func drawLeaderRegion(ctx: CGContext, end: Double) {
        guard visibleDuration > 1e-6 else { return }
        let pps = bounds.width / CGFloat(visibleDuration)
        let x0 = CGFloat(0 - visibleStart) * pps
        let x1 = CGFloat(end - visibleStart) * pps
        let clampedX0 = max(0, min(bounds.width, x0))
        let clampedX1 = max(0, min(bounds.width, x1))
        if clampedX1 > clampedX0 {
            ctx.setFillColor(Self.leaderFill)
            ctx.fill(CGRect(x: clampedX0, y: 0, width: clampedX1 - clampedX0, height: bounds.height))
        }
        // Boundary line at the programme start, if in view.
        if x1 >= -1, x1 <= bounds.width + 1 {
            ctx.setStrokeColor(Self.leaderEdge)
            ctx.setLineWidth(1.5)
            ctx.move(to: CGPoint(x: x1, y: 0))
            ctx.addLine(to: CGPoint(x: x1, y: bounds.height))
            ctx.strokePath()
        }
        // "LEADER" caption near the band top when there's room.
        if clampedX1 - clampedX0 > 44 {
            let s = "LEADER" as NSString
            let a: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 8, weight: .semibold),
                .foregroundColor: NSColor(red: 1.0, green: 0.72, blue: 0.24, alpha: 0.9),
            ]
            drawTextGuarded(s, attributes: a) { _ in
                NSPoint(x: clampedX0 + 4, y: bounds.height - 30)
            }
        }
    }

    // MARK: User timeline markers

    /// DaVinci-style colour name → a CGColor for the pin.
    private static func markerColor(_ name: String) -> CGColor {
        switch name {
        case "Cyan":     return CGColor(red: 0.20, green: 0.85, blue: 0.95, alpha: 0.98)
        case "Green":    return CGColor(red: 0.30, green: 0.85, blue: 0.35, alpha: 0.98)
        case "Yellow":   return CGColor(red: 1.00, green: 0.85, blue: 0.15, alpha: 0.98)
        case "Red":      return CGColor(red: 1.00, green: 0.30, blue: 0.28, alpha: 0.98)
        case "Pink":     return CGColor(red: 1.00, green: 0.55, blue: 0.75, alpha: 0.98)
        case "Purple":   return CGColor(red: 0.66, green: 0.42, blue: 0.95, alpha: 0.98)
        case "Fuchsia":  return CGColor(red: 0.95, green: 0.25, blue: 0.75, alpha: 0.98)
        case "Rose":     return CGColor(red: 0.98, green: 0.45, blue: 0.55, alpha: 0.98)
        case "Lavender": return CGColor(red: 0.72, green: 0.66, blue: 0.98, alpha: 0.98)
        case "Sky":      return CGColor(red: 0.40, green: 0.72, blue: 1.00, alpha: 0.98)
        case "Mint":     return CGColor(red: 0.45, green: 0.95, blue: 0.72, alpha: 0.98)
        case "Lemon":    return CGColor(red: 0.95, green: 0.95, blue: 0.35, alpha: 0.98)
        case "Sand":     return CGColor(red: 0.85, green: 0.75, blue: 0.50, alpha: 0.98)
        case "Cocoa":    return CGColor(red: 0.60, green: 0.44, blue: 0.34, alpha: 0.98)
        case "Cream":    return CGColor(red: 0.95, green: 0.92, blue: 0.80, alpha: 0.98)
        default:         return CGColor(red: 0.34, green: 0.62, blue: 1.00, alpha: 0.98) // Blue
        }
    }

    /// X position (view space) of a marker, or nil when off-screen.
    private func markerX(_ marker: TimelineMarker) -> CGFloat? {
        guard visibleDuration > 1e-6 else { return nil }
        let pps = bounds.width / CGFloat(visibleDuration)
        let x = CGFloat(marker.time - visibleStart) * pps
        guard x >= -12, x <= bounds.width + 12 else { return nil }
        return x
    }

    /// Draws each marker as a flag hanging from the ruler (a filled pennant head
    /// at the visual top + a full-height stem), with its name beside the head.
    private func drawTimelineMarkers(ctx: CGContext) {
        let top = bounds.height
        for marker in timelineMarkers {
            guard let x = markerX(marker) else { continue }
            let color = Self.markerColor(marker.color)
            // Full-height stem so the marker reads against the audio.
            ctx.setStrokeColor(color.copy(alpha: 0.45) ?? color)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: top))
            ctx.strokePath()
            // Pennant head at the top.
            let h: CGFloat = 11
            let w: CGFloat = 12
            ctx.setFillColor(color)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: x, y: top))
            ctx.addLine(to: CGPoint(x: x + w, y: top - h * 0.4))
            ctx.addLine(to: CGPoint(x: x, y: top - h))
            ctx.closePath()
            ctx.fillPath()
            // Marker name (or comment) beside the head.
            let label = marker.name.isEmpty ? marker.comment : marker.name
            if !label.isEmpty {
                let s = label as NSString
                let a: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 9, weight: .medium),
                    .foregroundColor: NSColor(cgColor: color) ?? NSColor.systemBlue,
                ]
                drawTextGuarded(s, attributes: a) { _ in
                    NSPoint(x: x + w + 3, y: top - h - 2)
                }
            }
        }
    }

    // MARK: Review markers

    private static func reviewMarkerColor(_ kind: WaveformReviewMarker.Kind) -> CGColor {
        switch kind {
        case .flag: return CGColor(red: 1.00, green: 0.55, blue: 0.20, alpha: 0.98) // orange
        case .star: return CGColor(red: 1.00, green: 0.82, blue: 0.15, alpha: 0.98) // yellow
        case .text: return CGColor(red: 0.34, green: 0.62, blue: 1.00, alpha: 0.98) // blue
        }
    }

    /// Draws each review note as a pin hanging from the ruler: a downward
    /// triangle head at the visual top with a thin stem, coloured by note kind
    /// (flag/star/text) to match the Issues-panel Review rows. The view is not
    /// flipped, so the visual top is `bounds.height`.
    private func drawReviewMarkers(ctx: CGContext) {
        guard visibleDuration > 1e-6 else { return }
        let pps = bounds.width / CGFloat(visibleDuration)
        let top = bounds.height
        let pinW: CGFloat = 9
        let pinH: CGFloat = 9
        let stem = bounds.height * 0.5
        for marker in reviewMarkers {
            let x = CGFloat(marker.time - visibleStart) * pps
            guard x >= -pinW, x <= bounds.width + pinW else { continue }
            let color = Self.reviewMarkerColor(marker.kind)
            // Stem down from the ruler so the note lines up with the audio.
            ctx.setStrokeColor(color.copy(alpha: 0.5) ?? color)
            ctx.setLineWidth(1.5)
            ctx.move(to: CGPoint(x: x, y: top))
            ctx.addLine(to: CGPoint(x: x, y: top - stem))
            ctx.strokePath()
            // Pin head: flat side flush with the top edge, point downward.
            ctx.setFillColor(color)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: x, y: top - pinH))
            ctx.addLine(to: CGPoint(x: x - pinW / 2, y: top))
            ctx.addLine(to: CGPoint(x: x + pinW / 2, y: top))
            ctx.closePath()
            ctx.fillPath()
        }
    }

    private func drawPlaceholder(ctx: CGContext) {
        let s = "Load a video to see the waveform" as NSString
        let a: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor(white: 0.40, alpha: 1)
        ]
        drawTextGuarded(s, attributes: a) { sz in
            NSPoint(x: (bounds.width - sz.width) / 2,
                    y: (bounds.height - sz.height) / 2)
        }
    }

    // MARK: Subtitle regions

    private func drawSubtitleRegions(ctx: CGContext) {
        guard visibleDuration > 1e-6 else { return }

        let selIdx  = subtitles.firstIndex { selectedIDs.contains($0.id) }

        // Pass 1: all regions. Neighbouring cues used to be dimmed around the
        // selection, which read as "these are disabled" — removed (#59); only
        // the selected cue is highlighted now.
        for sub in subtitles {
            let isSel = selectedIDs.contains(sub.id)
            drawRegion(ctx: ctx, sub: sub, selected: isSel, dimmed: false)
        }

        // Pass 2: IN/OUT markers on top of selected
        if let idx = selIdx {
            let sub = subtitles[idx]
            let (inX, outX) = inOutX(sub: sub)
            drawInOutMarker(ctx: ctx, x: inX,  isIn: true)
            drawInOutMarker(ctx: ctx, x: outX, isIn: false)
        }
    }

    /// Convert subtitle start/end to view-space x coordinates (may be outside bounds).
    private func inOutX(sub: Subtitle) -> (CGFloat, CGFloat) {
        let pps = bounds.width / CGFloat(visibleDuration)
        let inX  = CGFloat(sub.startTime.seconds - timecodeOffset - visibleStart) * pps
        let outX = CGFloat(sub.endTime.seconds   - timecodeOffset - visibleStart) * pps
        return (inX, outX)
    }

    private func drawRegion(ctx: CGContext, sub: Subtitle, selected: Bool, dimmed: Bool) {
        let (inX, outX) = inOutX(sub: sub)
        let rawW = outX - inX
        guard rawW > 0 else { return }

        // Clip to view
        let cx = max(0, inX)
        let cw = min(bounds.width - cx, inX + rawW - cx)
        guard cw > 0 else { return }

        // ── Full-height transparent band ──────────────────────────────
        let fill   = selected ? style.selectedRegion : dimmed ? Self.regionDimmed : style.region
        let edge   = selected ? style.selectedEdge   : dimmed ? Self.edgeDimmed   : style.edge
        let edgeW: CGFloat = selected ? 1.5 : 0.75

        ctx.setFillColor(fill)
        ctx.fill(CGRect(x: cx, y: 0, width: cw, height: bounds.height))

        // Left edge line (only if in-view)
        if inX >= -1, inX <= bounds.width + 1 {
            ctx.setStrokeColor(edge); ctx.setLineWidth(edgeW)
            ctx.move(to: CGPoint(x: inX, y: 0)); ctx.addLine(to: CGPoint(x: inX, y: bounds.height))
            ctx.strokePath()
        }
        // Right edge line
        if outX >= -1, outX <= bounds.width + 1 {
            ctx.setStrokeColor(edge); ctx.setLineWidth(edgeW)
            ctx.move(to: CGPoint(x: outX, y: 0)); ctx.addLine(to: CGPoint(x: outX, y: bounds.height))
            ctx.strokePath()
        }

        // ── Bottom label bar ─────────────────────────────────────────
        let barH: CGFloat = selected ? 24 : dimmed ? 18 : 20
        let barY: CGFloat = 3
        let bar  = CGRect(x: cx, y: barY, width: cw, height: barH)
        let path = CGPath(roundedRect: bar, cornerWidth: 3, cornerHeight: 3, transform: nil)
        let barFill = selected ? style.selectedBar : dimmed ? Self.barDimmed : style.bar
        ctx.addPath(path); ctx.setFillColor(barFill); ctx.fillPath()

        // ── Text inside bar (skip dimmed and very narrow bars) ───────
        guard !dimmed, cw > 20 else { return }
        let font   = NSFont.systemFont(ofSize: 9, weight: .medium)
        let textH: CGFloat = 11
        let para   = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: selected
                ? (NSColor(cgColor: style.selectedBarText) ?? NSColor.white)
                : (NSColor(cgColor: style.barText) ?? NSColor.white.withAlphaComponent(0.84)),
            .paragraphStyle: para
        ]
        let text = sub.plainText.replacingOccurrences(of: "\n", with: " ") as NSString
        // Text x: anchored to the raw IN position so the label follows the bar, even if clipped
        let textX = max(cx + 4, inX + 4)
        let textW = min(bounds.width - textX - 4, rawW - 8)
        guard textW > 4 else { return }
        text.draw(in: NSRect(x: textX, y: barY + (barH - textH) / 2, width: textW, height: textH),
                  withAttributes: attrs)
    }

    /// Dashed full-height line with a diamond handle at the top and an "IN"/"OUT" label.
    private func drawInOutMarker(ctx: CGContext, x: CGFloat, isIn: Bool) {
        guard x > -20, x < bounds.width + 20 else { return }

        // Dashed line through the waveform body (leaving room for handle and label bar)
        let lineAlpha = CGColor(red: 1, green: 1, blue: 1, alpha: 0.78)
        ctx.saveGState()
        ctx.setStrokeColor(lineAlpha)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        let dashBottom: CGFloat = 32    // above the label bar
        let dashTop:    CGFloat = bounds.height - 26  // below the diamond handle
        if dashTop > dashBottom {
            ctx.move(to: CGPoint(x: x, y: dashBottom)); ctx.addLine(to: CGPoint(x: x, y: dashTop))
            ctx.strokePath()
        }
        ctx.restoreGState()

        // Solid short line at the bottom (through the label bar area)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.88))
        ctx.setLineWidth(1.5)
        ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: dashBottom))
        ctx.strokePath()

        // Diamond handle near the top (below the ruler)
        let hy: CGFloat = bounds.height - 24
        let hs: CGFloat = 5.0
        let d = CGMutablePath()
        d.move(to:    CGPoint(x: x,     y: hy + hs))
        d.addLine(to: CGPoint(x: x + hs, y: hy))
        d.addLine(to: CGPoint(x: x,     y: hy - hs))
        d.addLine(to: CGPoint(x: x - hs, y: hy))
        d.closeSubpath()
        ctx.addPath(d)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
        ctx.fillPath()

        // "IN" / "OUT" label next to diamond
        let label = isIn ? "IN" : "OUT"
        let font  = NSFont.monospacedSystemFont(ofSize: 8, weight: .bold)
        let lAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white.withAlphaComponent(0.85)
        ]
        let lStr  = label as NSString
        drawTextGuarded(lStr, attributes: lAttrs) { lSize in
            let lX = isIn ? x + hs + 3 : x - hs - lSize.width - 3
            return NSPoint(x: lX, y: hy - lSize.height / 2)
        }
    }

    // MARK: Playhead

    private func drawPlayhead(ctx: CGContext) {
        guard visibleDuration > 1e-6 else { return }
        let x = CGFloat((currentTime - visibleStart) / visibleDuration) * bounds.width
        guard x >= 0, x <= bounds.width else { return }

        // Line
        ctx.setStrokeColor(Self.playheadColor)
        ctx.setLineWidth(1.5)
        ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: bounds.height))
        ctx.strokePath()

        // Downward triangle at visual top
        let ts: CGFloat = 7
        let tri = CGMutablePath()
        tri.move(to:    CGPoint(x: x - ts / 2, y: bounds.height))
        tri.addLine(to: CGPoint(x: x + ts / 2, y: bounds.height))
        tri.addLine(to: CGPoint(x: x,          y: bounds.height - ts))
        tri.closeSubpath()
        ctx.addPath(tri); ctx.setFillColor(Self.playheadColor); ctx.fillPath()
    }

    // MARK: Spotting Range

    private static let spottingFill   = CGColor(red: 0.18, green: 0.85, blue: 0.35, alpha: 0.15)
    private static let spottingEdge   = CGColor(red: 0.20, green: 0.92, blue: 0.45, alpha: 0.92)
    private static let spottingInColor  = CGColor(red: 0.30, green: 0.85, blue: 0.95, alpha: 0.95)
    private static let spottingOutColor = CGColor(red: 1.00, green: 0.55, blue: 0.20, alpha: 0.95)

    private func drawSpottingRange(ctx: CGContext) {
        guard visibleDuration > 1e-6,
              let sIn = spottingIn ?? spottingOut else { return }
        let sOut = spottingOut ?? spottingIn!
        let pps = bounds.width / CGFloat(visibleDuration)

        let x1 = CGFloat(min(sIn, sOut) - visibleStart) * pps
        let x2 = CGFloat(max(sIn, sOut) - visibleStart) * pps
        let cx  = max(0, x1)
        let cw  = min(bounds.width - cx, x2 - cx)

        if cw > 0 {
            ctx.setFillColor(Self.spottingFill)
            ctx.fill(CGRect(x: cx, y: 0, width: cw, height: bounds.height))
        }

        // IN marker
        if spottingIn != nil {
            let inX = CGFloat(sIn - visibleStart) * pps
            drawSpottingMarker(ctx: ctx, x: inX, label: "IN", time: sIn, color: Self.spottingInColor, isIn: true)
        }

        // OUT marker
        if spottingOut != nil {
            let outX = CGFloat(sOut - visibleStart) * pps
            drawSpottingMarker(ctx: ctx, x: outX, label: "OUT", time: sOut, color: Self.spottingOutColor, isIn: false)
        }
    }

    private func drawSpottingMarker(ctx: CGContext, x: CGFloat, label: String, time: Double, color: CGColor, isIn: Bool) {
        guard x > -40, x < bounds.width + 40 else { return }

        // Solid vertical line
        ctx.setStrokeColor(color)
        ctx.setLineWidth(2)
        ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: bounds.height))
        ctx.strokePath()

        // Diamond handle near top (below ruler)
        let hy: CGFloat = bounds.height - 16
        let hs: CGFloat = 6.0
        let d = CGMutablePath()
        d.move(to:    CGPoint(x: x,     y: hy + hs))
        d.addLine(to: CGPoint(x: x + hs, y: hy))
        d.addLine(to: CGPoint(x: x,     y: hy - hs))
        d.addLine(to: CGPoint(x: x - hs, y: hy))
        d.closeSubpath()
        ctx.addPath(d)
        ctx.setFillColor(color)
        ctx.fillPath()

        // Label + timecode next to diamond
        let tc = Timecode.fromSeconds(time + timecodeOffset, frameRate: frameRate)
        let fullLabel = "\(label) \(tc.smpteString)" as NSString
        let font = NSFont.monospacedSystemFont(ofSize: 9, weight: .bold)
        let lAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(cgColor: color) ?? .white
        ]
        drawTextGuarded(fullLabel, attributes: lAttrs) { lSize in
            let lX = isIn ? x + hs + 4 : x - hs - lSize.width - 4
            return NSPoint(x: lX, y: hy - lSize.height / 2)
        }
    }
}

/// A display link holds its target strongly. The view stops its link when it
/// leaves its window; this target holds it only weakly besides, so a view
/// freed some other way never keeps a link ticking.
@MainActor
private final class WaveformFrameLinkTarget: NSObject {
    private let tick: @MainActor () -> Bool

    init(_ tick: @escaping @MainActor () -> Bool) {
        self.tick = tick
    }

    @objc func step(_ link: CADisplayLink) {
        if !tick() { link.invalidate() }
    }
}
