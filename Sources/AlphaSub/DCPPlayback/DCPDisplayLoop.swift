import Foundation
import AVFoundation
import CoreMedia
import CoreVideo

// MARK: - Off-main DCP picture display loop
//
// The picture pipeline must NEVER run on the main thread: at 24 fps it would
// compete with SwiftUI's own 60 Hz work (timeline playhead, subtitle overlay,
// waveform) and lose — the symptom being "decode is busy but the picture
// crawls". So the tick, frame fetch and AVSampleBufferDisplayLayer enqueue all
// happen on a dedicated userInitiated queue. The clock is a thread-safe closure
// (e.g. the live AVPlayer time), read off-main. AVSampleBufferDisplayLayer.
// enqueue is thread-safe, so nothing here touches the main thread.

/// Running totals of what the display loop did with each frame.
///
/// Written on the display queue, read from the main actor a couple of times a
/// second by the statistics panel — hence a lock rather than bare `Int`s. The
/// lock is uncontended and held for one increment, which is the cheapest thing
/// that is also correct; nothing here allocates, so it is safe on the display
/// queue at frame rate.
public final class DCPFrameCounters: @unchecked Sendable {
    private let lock = NSLock()
    private var presentedCount = 0
    private var droppedCount = 0

    public init() {}

    func recordPresented() {
        lock.lock(); presentedCount += 1; lock.unlock()
    }

    /// A frame that was decoded but never shown: the playhead had already moved
    /// past it, or the decode failed outright. Only counted while playing —
    /// during a scrub, superseded frames are the mechanism working, not a fault.
    func recordDropped() {
        lock.lock(); droppedCount += 1; lock.unlock()
    }

    /// `(shown, thrown away)` since this player was created.
    public var totals: (presented: Int, dropped: Int) {
        lock.lock(); defer { lock.unlock() }
        return (presentedCount, droppedCount)
    }
}

final class DCPDisplayLoop: @unchecked Sendable {

    /// Shared with the owning DCPPlayer so the host can sample it.
    let counters = DCPFrameCounters()

    /// Output layers — main video area, fullscreen, detached window — all fed
    /// the same frames. Mutated only on `queue`.
    private var layers: [AVSampleBufferDisplayLayer] = []
    /// Per-frame observers (DeckLink SDI output, video scopes) receiving the
    /// shown pixel buffer, keyed so they do not evict each other. Called on
    /// `queue`, and — like `layers` — mutated only on `queue`:
    /// `setFrameObserver` hops, so nothing else may touch this directly.
    ///
    /// It used to be a single slot, which meant turning on the scopes silently
    /// turned off SDI output and vice versa: whichever attached last won, and
    /// the other simply went quiet with nothing to say why.
    private var observers: [String: @Sendable (CVPixelBuffer) -> Void] = [:]

    private let source: DCPFrameSource
    private let clock: DCPPlaybackClock
    private let hz: Double
    /// Thread-safe: returns the current master time (seconds) and whether it is
    /// advancing. Called on the display queue.
    private let clockSource: @Sendable () -> (time: Double, isPlaying: Bool)

    private let queue = DispatchQueue(label: "com.alphasub.dcp.display", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    /// Which frame the loop has claimed, and the bounded retry for one whose
    /// fetch came back empty. The rule is pure and lives in
    /// `DCPFramePresentation` so it can be tested without a decoder.
    private var presentation = DCPFramePresentation()
    /// Which frames to have decoding around the playhead, leading in the
    /// direction of travel. Pure, like `presentation`: see
    /// `DCPDecodeWindowPlanner`.
    private var planner = DCPDecodeWindowPlanner()
    /// Thread-safe: the master clock's signed rate, when the host can supply
    /// it. Without one the planner reads the direction from the frames.
    private let rateSource: (@Sendable () -> Double)?
    private let formatCache = FrameFormatCache()

    /// Notified on `queue` with the presentation time of each frame actually
    /// put on screen, so the subtitle overlay can be driven by the picture the
    /// operator is looking at rather than by the transport clock. Mutated only
    /// on `queue`, for the same reason `observers` is.
    private var presentationObserver: (@Sendable (Double) -> Void)?

    // MARK: Timed presentation (forward playback with a master timebase)
    //
    // Without a timebase a frame reaches the screen at the first tick after it
    // became current: a 60 Hz timer with no relation to the display's refresh,
    // so a frame is up for one refresh more or less than its neighbours and
    // the cadence wobbles. With one, the layers follow the master clock's own
    // timebase and are handed each frame a little AHEAD, stamped with its
    // time: the layer shows it at the refresh that matches the clock, which is
    // the cadence the material has. Paused, scrubbing or in reverse, frames
    // still go up immediately — there is no steady clock to follow there.
    //
    // Everything below is touched only on `queue`.
    private var timebaseSource: (@Sendable () -> CMTimebase?)?
    /// The timebase the layers follow now.
    private var attachedTimebase: CMTimebase?
    /// While timed: the last frame handed to the layers. Nil when not timed.
    private var timedThrough: Int?
    /// The frame being fetched for an early hand-off, one at a time so the
    /// layers receive frames in order.
    private var aheadFetch: Int?
    /// How many frames past the playhead to hand over early. Two covers a
    /// late tick; more only lengthens what a pause has to throw away.
    private let timedLead = 2

    init(source: DCPFrameSource,
         clock: DCPPlaybackClock,
         hz: Double,
         clockSource: @escaping @Sendable () -> (time: Double, isPlaying: Bool),
         rateSource: (@Sendable () -> Double)? = nil) {
        self.source = source
        self.clock = clock
        self.hz = max(30, hz)
        self.clockSource = clockSource
        self.rateSource = rateSource
    }

    func addLayer(_ layer: AVSampleBufferDisplayLayer) {
        queue.async { [weak self] in
            guard let self, !self.layers.contains(where: { $0 === layer }) else { return }
            self.layers.append(layer)
            if let timebase = self.attachedTimebase { layer.controlTimebase = timebase }
            // The frames already queued went to the other layers only: start
            // the timed hand-off again so this one is fed too.
            self.leaveTimed()
            self.presentation.invalidate()   // force a fresh frame into the new layer
        }
    }

    func removeLayer(_ layer: AVSampleBufferDisplayLayer) {
        queue.async { [weak self] in
            guard let self else { return }
            if self.layers.contains(where: { $0 === layer }), self.attachedTimebase != nil {
                layer.flush()
                layer.controlTimebase = nil
            }
            self.layers.removeAll { $0 === layer }
            self.viewports[ObjectIdentifier(layer)] = nil
        }
    }

    func setTimebaseSource(_ source: (@Sendable () -> CMTimebase?)?) {
        queue.async { [weak self] in self?.timebaseSource = source }
    }

    /// Install (or clear) the per-frame hook.
    ///
    /// Hops to `queue` for the same reason `addLayer` does. The hook is
    /// assigned from the main actor — every playback start re-attaches it, and
    /// starting or stopping SDI output sets and clears it — while the display
    /// loop reads it on `queue` at frame rate. Writing the closure reference
    /// straight across those two threads is a data race, and the way it shows
    /// up is the card going quiet: the loop keeps calling a hook that the
    /// other thread has already replaced, or reads a half-published one.
    func setFrameObserver(_ hook: (@Sendable (CVPixelBuffer) -> Void)?, for key: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.observers[key] = hook
            // A new observer has seen nothing. Paused, no further frame is
            // coming: scopes shown again over a still picture stayed blank
            // until the operator moved. Same remedy as a new layer.
            if hook != nil { self.presentation.invalidate() }
        }
    }

    /// Install (or clear) the presentation hook. Hops to `queue` like every
    /// other cross-thread mutation here.
    func setPresentationObserver(_ hook: (@Sendable (Double) -> Void)?) {
        queue.async { [weak self] in
            self?.presentationObserver = hook
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self, self.timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: 1.0 / self.hz, leeway: .milliseconds(1))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            self.timer = t
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.timer?.cancel()
            self?.timer = nil
        }
    }

    /// Force the frame for the current time to be shown now (e.g. right after
    /// attaching, so a paused DCP isn't blank).
    func showCurrentFrame() {
        queue.async { [weak self] in self?.render(force: true) }
    }

    // MARK: Loop body (runs on `queue`)

    private func tick() { render(force: false) }

    private func render(force: Bool) {
        let clockStart = DispatchTime.now().uptimeNanoseconds
        let (t, playing) = clockSource()
        let frame = clock.frameIndex(at: min(max(0, t), clock.duration))
        let trace = DCPPlaybackTrace.shared
        if !force { trace.tick(clockReadMs: DCPPlaybackTrace.ms(since: clockStart)) }
        trace.flushIfDue(playing: playing, clockTime: t, frame: frame)
        var jumped = false
        defer { updateTimedPresentation(frame: frame, playing: playing, jumped: jumped) }
        // A refinement belongs to a parked frame: playing, or anywhere else,
        // it must not keep a decode slot from the frames now wanted.
        if playing || frame != parkedFrame { cancelRefinement() }

        // Keep a modest buffer in front of the playhead — enough to smooth a
        // slow decode, but not so deep that filling it bursts CPU and starves
        // the UI. "In front" is the direction of travel, so a reverse shuttle
        // leads downwards. Only re-arm when the playhead actually moved:
        // scanning the window is actor traffic that competes with the
        // visible-frame fetch at 60 Hz.
        //
        // A jump beyond the normal advance/prefetch window is a seek (scrub,
        // cue jump, stepped shuttle): the source also drops decodes for the old
        // position, otherwise the newly visible frame queues behind them and
        // the picture "hangs" on the pre-seek frame. Cancel and arm go in ONE
        // call — as two unordered Tasks the cancel can land after the arm and
        // kill the window it just queued.
        if let window = planner.plan(frame: frame, lastClaimed: presentation.current,
                                     playing: playing, rate: rateSource?()) {
            if playing { trace.frameChanged(jumped: window.cancelStale) }
            jumped = window.cancelStale
            Task {
                await source.reposition(to: frame, ahead: window.ahead, behind: window.behind,
                                        cancelStale: window.cancelStale,
                                        descending: window.direction == .reverse)
            }
        }

        guard presentation.shouldFetch(frame, force: force) else { return }
        Task { [weak self] in
            guard let self else { return }
            guard let f = try? await self.source.frame(at: frame) else {
                self.queue.async {
                    if playing { self.counters.recordDropped(); trace.fetchFailed() }
                    // Nothing reached the screen, so the picture still shows
                    // the PREVIOUS frame. Reopen this one for another attempt
                    // unless the playhead has already moved on (a newer target
                    // owns the marker now) or this frame has failed too often.
                    _ = self.presentation.noteFailure(of: frame)
                }
                return
            }
            // The fetch is async; by the time it returns the playhead may have
            // moved on. Only present it if it's still the current frame — this
            // prevents an out-of-order stale frame flashing (a perceived drop).
            self.queue.async {
                let now = self.clock.frameIndex(at: min(max(0, self.clockSource().time), self.clock.duration))
                guard self.presentation.isCurrent(frame) else {
                    if playing { trace.late(lag: now - frame) }
                    // Decoded too late to be of use. While playing that is a
                    // genuine dropped frame; while scrubbing it is the loop
                    // discarding work the operator has already moved past, and
                    // counting it would bury the signal in noise.
                    if playing { self.counters.recordDropped() }
                    return
                }
                if let through = self.timedThrough {
                    // Normally already handed over ahead of time; this frame
                    // only goes up here when the early fetch did not make it.
                    if frame > through {
                        self.enqueueToLayers(f.pixelBuffer, timedAt: frame)
                        self.timedThrough = frame
                    }
                } else {
                    self.enqueueToLayers(f.pixelBuffer, timedAt: nil)
                }
                self.notifyObservers(f.pixelBuffer)
                self.counters.recordPresented()
                if playing { trace.presented(lag: now - frame) }
                self.presentation.notePresented(frame)
                // Parked: once the playhead has settled, show this frame again
                // at the viewer's resolution. Playing, nothing changes.
                if playing { self.parkedFrame = nil } else { self.scheduleRefinement(of: frame) }
                // Announce the picture AFTER it has been handed to the layers,
                // so a consumer that redraws in response (the subtitle
                // overlay) is never ahead of the frame it belongs to.
                self.presentationObserver?(self.clock.time(ofFrame: frame))
            }
        }
    }

    // MARK: Timed presentation (runs on `queue`)

    /// Enters, keeps up or leaves timed presentation after each render.
    private func updateTimedPresentation(frame: Int, playing: Bool, jumped: Bool) {
        let timebase = timebaseSource?()
        if timebase !== attachedTimebase {
            leaveTimed()
            for layer in layers { layer.controlTimebase = timebase }
            attachedTimebase = timebase
        }
        let timed = playing && !layers.isEmpty
            && timebase.map { CMTimebaseGetRate($0) > 0 } == true
        guard timed else { leaveTimed(); return }

        // A seek while playing, or a playhead that has run far past what was
        // handed over: what is queued belongs to another place.
        if let through = timedThrough,
           jumped || frame < through - timedLead - 1 || frame > through + 8 {
            leaveTimed()
        }
        if timedThrough == nil {
            for layer in layers { layer.flush() }
            timedThrough = frame - 1
            aheadFetch = nil
        }
        scheduleAhead(playhead: frame)
    }

    /// Back to immediate presentation: drop the frames queued for later, keep
    /// the one on screen, and have the current frame shown again at once.
    private func leaveTimed() {
        guard timedThrough != nil else { return }
        timedThrough = nil
        aheadFetch = nil
        for layer in layers { layer.flush() }
        presentation.invalidate()
    }

    /// Fetches the next frame not yet handed over, if it is within the lead,
    /// and queues it on the layers at its own time; then the one after.
    private func scheduleAhead(playhead: Int) {
        guard aheadFetch == nil, let through = timedThrough else { return }
        // Never a frame the playhead has already left.
        let next = max(through + 1, playhead)
        guard next <= playhead + timedLead, next < clock.frameCount else { return }
        aheadFetch = next
        Task { [weak self] in
            guard let self else { return }
            let fetched = try? await self.source.frame(at: next)
            self.queue.async {
                guard self.aheadFetch == next, let through = self.timedThrough else { return }
                self.aheadFetch = nil
                let now = self.clock.frameIndex(at: min(max(0, self.clockSource().time), self.clock.duration))
                if next > through {
                    // A frame that failed, or that the playhead passed while
                    // it decoded, is skipped: the current-frame path counts it.
                    if let fetched, next >= now {
                        self.enqueueToLayers(fetched.pixelBuffer, timedAt: next)
                    }
                    self.timedThrough = next
                }
                self.scheduleAhead(playhead: now)
            }
        }
    }

    // MARK: Parked frame at the viewer's resolution (runs on `queue`)
    //
    // Playback decodes at the source's `reduceLevel`, chosen for real time: one
    // wavelet level down when the decoders cannot hold the rate at full
    // resolution, and always for 4K. That is the right trade while the picture
    // moves, and the wrong one for the frame an operator stops on to look at:
    // on a Retina viewer it is half the screen's resolution (GitHub issue
    // cobaltfilms/AlphaSub#42). So when the playhead has stayed on a frame for
    // `refineSettle`, that frame is decoded again at the level the viewer's
    // device pixels need, and put on the layers in place of the playback one.
    //
    // Only then: nothing here runs while playing, and a scrub or a step that
    // moves on before the settle time cancels it. The frame observers (SDI,
    // scopes) and the presentation observer are not called again: the frame
    // is the same one, already reported.

    /// Each output layer's size in device pixels, as its host reports it.
    private var viewports: [ObjectIdentifier: CGSize] = [:]
    /// Bumped by every scheduled refinement, so only the latest lands.
    private var refineToken = 0
    /// The frame shown while parked, nil while playing.
    private var parkedFrame: Int?
    /// How long the playhead stays on a frame before it is refined: longer
    /// than the gap between two steps of a held arrow key or a scrub's moves.
    static let refineSettle: TimeInterval = 0.15
    /// The size of the last refined frame put on the layers. Test hook.
    private(set) var lastRefinedSize: CGSize?
    /// The frame it was. Test hook.
    private(set) var lastRefinedFrame: Int?
    /// The refinement scheduled or decoding, if any.
    private var refineTask: Task<Void, Never>?
    private var refinePending = false
    /// Refinements given up before they landed. Test hook.
    private(set) var refinementsCancelled = 0

    func setViewport(_ size: CGSize, for layer: AVSampleBufferDisplayLayer) {
        queue.async { [weak self] in
            guard let self else { return }
            let key = ObjectIdentifier(layer)
            guard self.viewports[key] != size else { return }
            self.viewports[key] = size
            // A window made larger, or moved to a Retina screen, over a
            // parked frame: refine it for the new size.
            if let parked = self.parkedFrame, self.isParked(on: parked) {
                self.scheduleRefinement(of: parked)
            }
        }
    }

    /// The largest viewer: the frame is decoded once for all of them.
    private var largestViewport: CGSize {
        viewports.values.reduce(.zero) {
            CGSize(width: max($0.width, $1.width), height: max($0.height, $1.height))
        }
    }

    /// True while `frame` is on screen with the clock parked on it.
    private func isParked(on frame: Int) -> Bool {
        let (t, playing) = clockSource()
        return !playing && timedThrough == nil && !layers.isEmpty
            && presentation.isCurrent(frame)
            && clock.frameIndex(at: min(max(0, t), clock.duration)) == frame
    }

    /// Gives up the refinement scheduled or decoding: the playhead moved,
    /// playback started, or the viewer changed size.
    private func cancelRefinement() {
        guard refinePending || refineTask != nil else { return }
        refineToken &+= 1
        refineTask?.cancel()
        refineTask = nil
        refinePending = false
        refinementsCancelled += 1
    }

    private func scheduleRefinement(of frame: Int) {
        cancelRefinement()
        parkedFrame = frame
        let token = refineToken
        let viewport = largestViewport
        guard viewport.width > 0, viewport.height > 0 else { return }
        refinePending = true
        queue.asyncAfter(deadline: .now() + Self.refineSettle) { [weak self] in
            guard let self, self.refineToken == token else { return }
            guard self.isParked(on: frame) else { self.refinePending = false; return }
            let source = self.source
            self.refineTask = Task { [weak self] in
                let refined = try? await source.refinedFrame(at: frame, toCover: viewport)
                self?.queue.async {
                    guard let self, self.refineToken == token else { return }
                    self.refineTask = nil
                    self.refinePending = false
                    guard let refined, self.isParked(on: frame) else { return }
                    self.enqueueToLayers(refined.pixelBuffer, timedAt: nil)
                    self.lastRefinedSize = CGSize(width: refined.width, height: refined.height)
                    self.lastRefinedFrame = frame
                }
            }
        }
    }

    /// Reads `lastRefinedSize` on the loop's queue. Test hook.
    func refinedSizeForTesting() -> CGSize? { queue.sync { lastRefinedSize } }

    /// What the refinement machinery is doing, read on the loop's queue.
    /// Test hook.
    func refinementStateForTesting() -> (inFlight: Bool, cancelled: Int, lastFrame: Int?, lastSize: CGSize?) {
        queue.sync { (refineTask != nil, refinementsCancelled, lastRefinedFrame, lastRefinedSize) }
    }

    // MARK: Hand-off

    /// Puts a frame on every layer: at once, or — `timedAt` a frame index — at
    /// that frame's time on the layers' timebase (at once if already due).
    private func enqueueToLayers(_ pixelBuffer: CVPixelBuffer, timedAt frame: Int?) {
        if !layers.isEmpty, let format = formatCache.format(for: pixelBuffer) {
            var timing = CMSampleTimingInfo(duration: .invalid,
                                            presentationTimeStamp: .invalid,
                                            decodeTimeStamp: .invalid)
            var immediately = true
            if let frame, let timebase = attachedTimebase {
                let pts = CMTime(value: CMTimeValue(frame) * 1_000_000,
                                 timescale: CMTimeScale((clock.fps * 1_000_000).rounded()))
                timing.presentationTimeStamp = pts
                timing.duration = CMTime(value: 1_000_000, timescale: pts.timescale)
                immediately = CMTimeCompare(pts, CMTimebaseGetTime(timebase)) <= 0
            }
            var sample: CMSampleBuffer?
            let status = CMSampleBufferCreateReadyWithImageBuffer(
                allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
            if status == noErr, let sample {
                if immediately,
                   let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
                   CFArrayGetCount(attachments) > 0 {
                    let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
                    CFDictionarySetValue(dict,
                        unsafeBitCast(kCMSampleAttachmentKey_DisplayImmediately, to: UnsafeRawPointer.self),
                        unsafeBitCast(kCFBooleanTrue, to: UnsafeRawPointer.self))
                }
                for layer in layers {
                    if layer.status == .failed { layer.flush() }
                    layer.enqueue(sample)
                }
            }
        }
    }

    /// Hands the frame now current to the observers (SDI, scopes). Called after
    /// the on-screen enqueue: a slow DeckLink feed or a scope raster must never
    /// delay the picture the operator is looking at. Always at the moment the
    /// frame becomes current, never early: the card keeps its own schedule.
    private func notifyObservers(_ pixelBuffer: CVPixelBuffer) {
        for observer in observers.values { observer(pixelBuffer) }
    }
}

/// Caches the CMVideoFormatDescription for a pixel-buffer geometry so we don't
/// rebuild it every frame (all frames of a reel share one format).
final class FrameFormatCache {
    private var format: CMVideoFormatDescription?
    private var w = 0, h = 0
    func format(for pb: CVPixelBuffer) -> CMVideoFormatDescription? {
        let pw = CVPixelBufferGetWidth(pb), ph = CVPixelBufferGetHeight(pb)
        if let format, pw == w, ph == h { return format }
        var fmt: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &fmt)
        guard status == noErr else { return nil }
        format = fmt; w = pw; h = ph
        return fmt
    }
}
