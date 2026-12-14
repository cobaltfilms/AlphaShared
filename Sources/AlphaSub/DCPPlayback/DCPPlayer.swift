import Foundation
import AVFoundation
import CoreMedia
import CoreVideo

// MARK: - DCP picture player
//
// Presents a DCP picture track (Grok-decoded JPEG2000, X'Y'Z'→Rec709) in one or
// more AVSampleBufferDisplayLayers — the main video area, plus fullscreen and
// detached windows — all fed by a single off-main display loop. In the app it
// runs in FOLLOWER mode: the host's PlaybackEngine plays the DCP's extracted
// WAV (the master clock), and this player only shows the frame for the current
// time — so scrubbing, JKL, play/pause and subtitle sync come from the existing
// engine unchanged.
//
// AVFoundation can't decode cinema JPEG2000, so this is a parallel picture
// engine to the app's AVPlayer. The display loop runs entirely OFF the main
// thread (DCPDisplayLoop) so it never competes with SwiftUI.

@MainActor
public final class DCPPlayer: ObservableObject {

    public let duration: Double
    public var fps: Double { clock.fps }

    /// FOLLOWER clock: thread-safe, returns the master time (seconds) and
    /// whether it is advancing. Read off the main thread by the display loop —
    /// a plain `@Sendable` closure (e.g. reading the live AVPlayer time).
    public var externalClock: (@Sendable () -> (time: Double, isPlaying: Bool))?

    /// The master clock's signed rate (negative in reverse), thread-safe, for
    /// a host that can supply it. Optional: without it the display loop reads
    /// the direction of travel from successive frames, which costs it two
    /// frames at each change of direction. Set before the first layer is
    /// added, like `externalClock`.
    public var externalRate: (@Sendable () -> Double)?

    /// The master clock's own timebase — `AVPlayerItem.timebase` — thread-safe,
    /// for a host that can supply it. Optional. With it, forward playback hands
    /// the screen each frame a little ahead, stamped with its time, and the
    /// layer shows it at the refresh that matches the clock; without it a frame
    /// goes up at the first tick of the display loop after it became current,
    /// a timer that knows nothing of the display's refresh, and the cadence
    /// wobbles by up to a refresh. Read on every tick, so a replaced item is
    /// followed. Set before the first layer is added, like `externalClock`.
    public var externalTimebase: (@Sendable () -> CMTimebase?)? {
        didSet { loop?.setTimebaseSource(externalTimebase) }
    }

    private let source: DCPFrameSource
    private let clock: DCPPlaybackClock
    private var loop: DCPDisplayLoop?

    /// Frames shown and frames thrown away since this player was created, for
    /// the statistics panel. Zero until the display loop exists (it starts with
    /// the first layer or frame hook), which is also the honest answer.
    public var frameTotals: (presented: Int, dropped: Int) {
        loop?.counters.totals ?? (0, 0)
    }

    public convenience init(pictureURL: URL, fps: Double, pictureKey: Data? = nil,
                             cacheCapacity: Int = 64) throws {
        let source = try DCPFrameSource(pictureURL: pictureURL, pictureKey: pictureKey,
                                         cacheCapacity: cacheCapacity)
        self.init(source: source, fps: fps)
    }

    /// Multi-reel init: one (URL, key) pair per reel that has a picture asset.
    /// The caller (which can see DCPComposition) builds this list; the player
    /// stays free of the DCP authoring types. `fps` is the composition edit
    /// rate (all reels share it).
    public convenience init(pictureURLs: [(url: URL, key: Data?)],
                             fps: Double,
                             cacheCapacity: Int = 64) throws {
        let segments: [(MXFPictureReader, Data?)] = try pictureURLs.map { entry in
            let reader = try MXFPictureReader(url: entry.url, pictureKey: entry.key)
            return (reader, entry.key)
        }
        let source = try DCPFrameSource(segments: segments, cacheCapacity: cacheCapacity)
        self.init(source: source, fps: fps)
    }

    public init(source: DCPFrameSource, fps: Double) {
        self.source = source
        self.clock = DCPPlaybackClock(fps: fps, frameCount: source.frameCount)
        self.duration = clock.duration
    }

    /// Kept for the host view's lifecycle symmetry — the loop actually starts
    /// lazily when the first output layer is added.
    public func beginFollowing() { ensureLoop() }
    public func endFollowing() {}

    /// Create a display layer bound to this player and start feeding it. Each
    /// host (main / fullscreen / detached) calls this for its own layer.
    public func addLayer() -> AVSampleBufferDisplayLayer {
        ensureLoop()
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        loop?.addLayer(layer)
        return layer
    }

    public func removeLayer(_ layer: AVSampleBufferDisplayLayer) {
        loop?.removeLayer(layer)
    }

    /// The size of `layer`'s viewer in device pixels (points × the screen's
    /// backing scale factor), from its host whenever it changes.
    ///
    /// A parked frame is shown again decoded at the resolution this needs
    /// when playback decodes below it (GitHub issue cobaltfilms/AlphaSub#42);
    /// playback itself is not affected. A host that never calls this gets
    /// exactly the playback decode, as before.
    public func setViewportPixelSize(_ size: CGSize, for layer: AVSampleBufferDisplayLayer) {
        loop?.setViewport(size, for: layer)
    }

    /// The size of the last parked frame refined for the viewer. Test hook.
    func refinedSizeForTesting() -> CGSize? { loop?.refinedSizeForTesting() }

    func refinementStateForTesting() -> (inFlight: Bool, cancelled: Int, lastFrame: Int?, lastSize: CGSize?)? {
        loop?.refinementStateForTesting()
    }

    /// Attaches a per-frame observer under `key`, replacing any previous one
    /// with that key. Nil detaches. Called on the display queue with the
    /// display-resolution buffer.
    ///
    /// Keys keep independent consumers — SDI output and the video scopes —
    /// from evicting each other; the hook used to be a single slot, so turning
    /// on one quietly turned off the other.
    public func setFrameObserver(_ hook: (@Sendable (CVPixelBuffer) -> Void)?,
                                 for key: String) {
        ensureLoop()
        frameObservers[key] = hook
        loop?.setFrameObserver(hook, for: key)
    }

    /// The SDI route, which predates the keyed registry and is the reason it
    /// exists.
    public func setFrameHook(_ hook: (@Sendable (CVPixelBuffer) -> Void)?) {
        setFrameObserver(hook, for: Self.sdiObserverKey)
    }

    public static let sdiObserverKey = "sdi"
    public static let scopesObserverKey = "scopes"

    /// Called with the presentation time (seconds) of each frame actually put
    /// on screen, off the main thread.
    ///
    /// The follower relationship is otherwise one-way — the player reads
    /// `externalClock` and shows whatever it can decode for that time — which
    /// leaves the subtitle overlay, driven by the transport clock, changing at
    /// the instant of a seek while the picture arrives a decode later. They are
    /// then simply two different clocks, and on a jump or a fast scrub the
    /// operator sees the cue for a frame that is not on screen yet. Reporting
    /// what was actually shown lets the overlay be driven by the picture, so
    /// the two change together.
    public var onFramePresented: (@Sendable (Double) -> Void)? {
        didSet { loop?.setPresentationObserver(onFramePresented) }
    }

    /// Change how the picture is converted while it is on screen.
    ///
    /// The source drops its cache, so the very next frame the loop asks for is
    /// decoded under the new treatment; `showCurrentFrame` then forces that
    /// frame out even when the transport is parked, which is the case an
    /// operator is actually in when they open Preferences and change a colour
    /// setting. Without the nudge a paused picture keeps showing the old look
    /// until something else moves the playhead.
    public func setColorTreatment(_ treatment: DCPFrameSource.ColorTreatment) {
        let source = self.source
        Task { [weak self] in
            await source.setColorTreatment(treatment)
            await MainActor.run { self?.loop?.showCurrentFrame() }
        }
    }

    /// Observers survive a loop being torn down and rebuilt — a scope that
    /// went blank when the clock was reattached would look like a scope bug.
    private var frameObservers: [String: @Sendable (CVPixelBuffer) -> Void] = [:]

    private func ensureLoop() {
        guard loop == nil, let externalClock else { return }
        let l = DCPDisplayLoop(source: source, clock: clock,
                               hz: max(60, clock.fps * 2), clockSource: externalClock,
                               rateSource: externalRate)
        loop = l
        for (key, hook) in frameObservers { l.setFrameObserver(hook, for: key) }
        l.setPresentationObserver(onFramePresented)
        l.setTimebaseSource(externalTimebase)
        l.start()
    }
}
