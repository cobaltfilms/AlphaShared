import Foundation
import AVFoundation
import MediaToolbox
import QuartzCore
import Combine
import AlphaSubCore

public enum PlaybackDirection: Float {
    case reverseFast = -2.0
    case reverse = -1.0
    case paused = 0.0
    case forward = 1.0
    case forwardFast = 2.0
}

public final class PlaybackEngine: ObservableObject, @unchecked Sendable {
    @Published public private(set) var currentTime: Double = 0
    @Published public private(set) var duration: Double = 0
    @Published public private(set) var direction: PlaybackDirection = .paused
    @Published public private(set) var rate: Float = 1.0
    @Published public private(set) var isVideoLoaded = false

    public var frameRate: FrameRate = .fps25 {
        didSet { updateTimecodeDisplay() }
    }
    public var timecodeOrigin: Timecode = Timecode.zero {
        didSet { updateTimecodeDisplay() }
    }
    /// Multi-reel DCP: reel boundaries in player-time seconds (composition
    /// time). When non-empty, the displayed timecode is reel-local — each
    /// reel starts at its own 00:00:00:00. Cue times and the export keep the
    /// composition-time model; only the display is reel-local.
    public var reelBoundaries: [(start: Double, end: Double)] = [] {
        didSet { updateTimecodeDisplay() }
    }
    @Published public private(set) var currentTimecode: Timecode = Timecode.zero

    // MARK: - Stereo downmix monitoring

    @Published public private(set) var audioChannelCount: Int = 0
    @Published public private(set) var audioLayoutDescription: String?

    /// The video's true on-screen presentation size, as AVFoundation computes it
    /// (pixel-aspect-ratio + clean-aperture + preferred-transform corrected).
    /// This is the authoritative "display size": for an anamorphic master (e.g.
    /// 2376×1080 stored, shown 16:9) it reports the 16:9 size, where a metadata
    /// heuristic on the coded size cannot. `.zero` until the item is ready.
    /// Consumers prefer this over the probed coded size for picture geometry so
    /// the subtitle overlay and DeckLink fit the picture actually displayed.
    @Published public private(set) var displaySize: CGSize = .zero

    /// When true and the source has > 2 channels, audio is folded down to
    /// stereo per ITU-R BS.775 for monitoring.
    public var downmixToStereo: Bool = true {
        didSet { scheduleApplyAudioMix() }
    }

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var cancellables = Set<AnyCancellable>()
    private var statusObservation: NSKeyValueObservation?
    private var durationObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var presentationSizeObservation: NSKeyValueObservation?

    /// Coalesces audio-mix reconfiguration; only one rebuild per runloop turn.
    private var pendingAudioMixRebuild = false
    /// Whether the current item actually carries a processing tap. Deferring a
    /// rebuild is only safe while the answer is yes — otherwise the deferral is
    /// indistinguishable from the feature not working.
    private var audioTapInstalled = false
    /// Timer driving the discrete reverse shuttle (J-key) at 2×/4× speed.
    private var reverseShuttleTimer: Timer?
    /// Whether the loaded item is sound alone, all of it linear PCM — the
    /// extracted WAV a DCP plays against. See `ReverseShuttleMode`.
    private var isLinearPCMAudioOnly = false
    /// Notices the player stopping by itself while running backwards.
    private var rateObservation: NSKeyValueObservation?
    /// The current item's end-of-play notification, replaced with the item.
    private var endObserver: NSObjectProtocol?
    /// One numbering of loads. Every `load(url:)` and `unload()` takes the
    /// next number (`loadRequest`) when it is asked; the item on the player is
    /// the one whose number is `loadToken`. A load mounts only if its number
    /// is still the newest asked for — a newer load or an unload supersedes
    /// it — and anything reported for an item (its end, a seek landing)
    /// counts only under the number it was mounted with. A load that fails
    /// mounts nothing and leaves `loadToken` to the item still playing.
    private(set) var loadRequest = 0
    private(set) var loadToken = 0
    /// Where the current item stopped when it played to its end; nil once
    /// anything else has happened (see `play`).
    private(set) var endedAt: Double?
    /// Where a seek asked of `seek(to:)` is going, until it lands.
    private var seekTarget: Double?

    public var onTimeChanged: ((Double) -> Void)?
    public var onPlaybackStarted: (() -> Void)?
    public var onPlaybackStopped: (() -> Void)?

    public var playerView: AVPlayer? { player }

    /// The clock as it is RIGHT NOW, rather than as it was last published.
    ///
    /// `currentTime` is sampled at 30 Hz on the main queue on purpose — see
    /// `setupTimeObserver`, where raising it to 60 Hz was measured to stall the
    /// timecode readout. The cost is that during playback the published value
    /// can be most of a sampling period stale, which at 24–25 fps is most of a
    /// frame; a cue chosen from it therefore appears after the picture it
    /// belongs to, while frame-stepping (a seek, published immediately) looks
    /// exact. That asymmetry is the whole of issue #68.
    ///
    /// So: anything deciding WHAT to draw for the frame on screen reads this.
    /// Anything that merely needs a redraw tick keeps observing `currentTime`,
    /// which is what makes the view re-evaluate and read this again.
    /// `SmoothTimecodeLabel` has always done the same thing for the same
    /// reason; this makes the subtitle overlay agree with it.
    public var liveCurrentTime: Double {
        // ONLY while the clock is actually running. Paused, `currentTime` is
        // the settled truth — it is written when a seek completes — whereas
        // `player.currentTime()` can still report where the playhead was
        // before that seek. Reading it unconditionally made stepping to a cue
        // with ↓ land on its first frame and show nothing, and made the
        // previous cue linger past its out point: both are the overlay being
        // asked about a time the playhead had already left.
        //
        // `rate` rather than the engine's own `direction`, because rate is the
        // property that actually says whether this clock is advancing.
        guard player.rate != 0 else { return currentTime }
        let live = player.currentTime().seconds
        return live.isFinite ? live : currentTime
    }

    /// Presentation time of the picture frame ACTUALLY on screen, when an
    /// external picture engine is driving the viewer (the Grok DCP player).
    /// `nil` whenever there is no such engine, or the transport is running.
    ///
    /// The DCP picture is decoded off-main and can only appear once it has
    /// been decoded, while the subtitle overlay reads the transport clock and
    /// changes the instant a seek lands. On a cue jump or a fast scrub that
    /// makes them two different clocks: the operator gets the cue for a frame
    /// that is not on screen yet. Published so the overlay redraws when the
    /// picture changes, not when the playhead does.
    @Published public private(set) var presentedPictureTime: Double?

    /// Report the frame just shown. Safe to call from any thread.
    public func notePresentedPicture(time: Double) {
        // The rate is checked BEFORE the hop, not inside it. While the
        // transport runs this is called once per displayed frame — 24 times a
        // second — and a block that hops to the main queue only to discard
        // itself is precisely the main-thread congestion `setupTimeObserver`
        // samples at 30 Hz to avoid. Reading `rate` off-main is what the
        // picture engine's own clock closure already does.
        // A non-finite report would be adopted as the overlay's clock and
        // then fed to every cue lookup, where it matches no interval at all.
        // `liveCurrentTime` screens the transport clock for exactly this; the
        // picture engine's is screened here, at the boundary it enters by.
        guard time.isFinite, player.rate == 0 else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.player.rate == 0 else { return }
            self.presentedPictureTime = time
        }
    }

    /// Drop any reported picture time — no external picture engine, or the
    /// transport has started and the two clocks agree again.
    public func clearPresentedPicture() {
        if Thread.isMainThread { presentedPictureTime = nil }
        else { DispatchQueue.main.async { [weak self] in self?.presentedPictureTime = nil } }
    }

    /// The time the SUBTITLE overlay should be drawn for.
    ///
    /// Parked, this is the picture actually on screen when one is being
    /// reported, so a cue and the frame it belongs to appear together instead
    /// of the cue arriving a decode early. Running, the transport clock is
    /// right for both and costs no extra main-thread traffic — see
    /// `notePresentedPicture`, which reports only while parked.
    public var subtitleClock: Double {
        guard player.rate == 0, let shown = presentedPictureTime, shown.isFinite else {
            return liveCurrentTime
        }
        return shown
    }

    /// When true, logs timing of play/pause/shuttle commands.
    public var logCommandLatency = false

    private func logLatency(_ label: String) {
        guard logCommandLatency else { return }
        let t = CACurrentMediaTime()
        print("[PlaybackEngine] \(String(format: "%.6f", t)) \(label)")
    }

    // MARK: - External-output taps (DeckLink)

    /// Decoded BGRA frames for the current item, pulled on a timer and handed
    /// to a sink (e.g. the DeckLink output controller). Independent of the UI's
    /// own video output path.
    private var videoOutput: AVPlayerItemVideoOutput?
    private var videoTapTimer: DispatchSourceTimer?
    private var videoFrameSink: ((CVPixelBuffer, CMTime) -> Void)?

    /// Dedicated high-priority queue for the frame-pull timer. The timer must NOT
    /// run on the main queue: at 25–30 fps it would contend with the UI runloop
    /// (periodic time observer, SwiftUI body updates, waveform redraws) and
    /// stutter both the on-screen player and the genlocked DeckLink output.
    /// `AVPlayerItemVideoOutput.copyPixelBuffer` is thread-safe, so the pump runs
    /// here; the sink hops to the main queue only to snapshot @Published state.
    private let videoTapQueue = DispatchQueue(label: "com.alphasub.videotap",
                                              qos: .userInteractive)

    /// Stereo float PCM for the current item, folded down from any channel
    /// count via `DownmixMatrix`, forwarded on the audio render thread. Setting
    /// this schedules an audio-mix rebuild so a tap is installed only when
    /// actually needed (DeckLink or monitor downmix). Rebuilds are coalesced
    /// and deferred until the player is paused to avoid stalling playback.
    public var audioTapSink: ((UnsafePointer<Float>, _ frames: Int, _ channels: Int) -> Void)? {
        didSet { scheduleApplyAudioMix() }
    }

    /// Per-channel PEAK levels for metering, taken BEFORE any stereo fold.
    ///
    /// Separate from `audioTapSink` on purpose. That one carries the folded
    /// L/R the SDI card embeds, and there is only one of it — a meter setting
    /// it would have silently taken the sound off the DeckLink output. It is
    /// also the wrong data: a 5.1 meter must show six channels, not a stereo
    /// downmix of them.
    ///
    /// The reduction to one peak per channel happens inside the tap rather
    /// than here. This runs on the audio render thread, so it hands up a
    /// handful of floats instead of copying a buffer of audio, and the array
    /// is owned by the tap — copy what you need before returning.
    public var audioMeterSink: ((UnsafePointer<Float>, _ channels: Int, _ frames: Int) -> Void)? {
        didSet { scheduleApplyAudioMix() }
    }

    /// Every channel's SAMPLES, interleaved, taken BEFORE any stereo fold —
    /// the discrete programme, for an SDI embedder that has to carry 5.1 or
    /// 7.1 rather than a downmix of it.
    ///
    /// The third sink, and each has a different job: `audioTapSink` gets the
    /// folded stereo, `audioMeterSink` gets one peak per channel, this gets
    /// the audio. A meter cannot drive an embedder (peaks are not sound) and
    /// the stereo tap cannot either (a fold is not 5.1), which is why neither
    /// was widened into doing both.
    ///
    /// Called on the audio render thread. The buffer belongs to the tap —
    /// copy what you need before returning, and do not allocate.
    public var audioProgramSink: ((UnsafePointer<Float>, _ channels: Int, _ frames: Int) -> Void)? {
        didSet { scheduleApplyAudioMix() }
    }

    /// Plays every channel on a chosen interface through a routing matrix,
    /// instead of AVPlayer's own output (see `MultichannelMonitorOutput`).
    /// While it routes — forward, at normal speed — AVPlayer's copy of the
    /// sound is silenced in the tap; at any other speed AVPlayer is heard as
    /// before. Nil is AVPlayer's output alone, as it always was.
    public var monitorOutput: MultichannelMonitorOutput? {
        didSet {
            guard monitorOutput !== oldValue else { return }
            monitorOutput?.setTimebase(player.currentItem?.timebase)
            monitorOutput?.setDelayMilliseconds(localAudioDelayMilliseconds)
            monitorOutput?.isMuted = player.isMuted
            // A tap built for the old output still holds it: rebuild now,
            // playing or not, or the new interface stays silent until a pause.
            pendingAudioMixRebuild = false
            applyAudioMix()
        }
    }

    /// Holds the Mac's own audio back so it lines up with an SDI picture.
    ///
    /// For the rig where sound leaves by a USB interface and only picture goes
    /// through the BlackMagic card, this is the ONLY offset that can help: the
    /// card's own audio trim moves a stream nobody is listening to. The card
    /// buffers frames and the projector processes them, so the picture is late
    /// and the sound has to wait for it.
    ///
    /// Positive milliseconds only — the Mac's output can be held back, but it
    /// cannot be made to arrive before it was decoded.
    public var localAudioDelayMilliseconds: Int = 0 {
        didSet {
            let clamped = max(0, localAudioDelayMilliseconds)
            if clamped != localAudioDelayMilliseconds {
                localAudioDelayMilliseconds = clamped
                return
            }
            localAudioDelay?.delayMilliseconds = clamped
            monitorOutput?.setDelayMilliseconds(clamped)
            // Going from none to some has to build a tap that may not exist.
            if (clamped > 0) != (oldValue > 0) { scheduleApplyAudioMix() }
        }
    }

    /// Built with the item's channel count, and shared with the tap so the
    /// delay can be nudged live without rebuilding it.
    private var localAudioDelay: AudioDelayLine?

    /// Silences the Mac's own audio device without touching the tap.
    ///
    /// When the sound is being embedded in an SDI stream, the Mac must stop
    /// playing it too: the operator is then listening to the card, and a
    /// second copy coming out of the desk — earlier, because it skips the
    /// card's buffering and the monitor's own processing — is heard as the
    /// picture being late. Every A/V offset in the world cannot fix that,
    /// because the offset moves the sound the operator is NOT listening to.
    ///
    /// The tap sits on the audio mix and runs ahead of this, so muting here
    /// takes the local speakers out without taking the SDI with them.
    public var localOutputMuted: Bool {
        get { player.isMuted }
        set {
            player.isMuted = newValue
            monitorOutput?.isMuted = newValue
        }
    }

    public init() {
        player.actionAtItemEnd = .pause
        setupTimeObserver()
        setupReverseEndObserver()
    }

    deinit {
        rateObservation?.invalidate()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let observer = timeObserver {
            player.removeTimeObserver(observer)
        }
    }

    /// Returns false only when a newer load or an `unload()` superseded this
    /// one before it mounted; a file that cannot be read returns true, as
    /// the caller then goes on exactly as it did before there was an answer.
    @discardableResult
    public func load(url: URL) async -> Bool {
        let request = await MainActor.run { reserveLoad() }
        return await load(url: url, reserved: request)
    }

    /// Takes the next load number now, on the main thread, at the moment the
    /// host decides to load — so that an `unload()` or another load asked
    /// after this point is numbered after it, which `load(url:)` cannot
    /// promise: an async call starts after a hop, and its number is taken
    /// then. Pass the number to `load(url:reserved:)`.
    public func reserveLoad() -> Int {
        loadRequest &+= 1
        return loadRequest
    }

    /// `load(url:)` under a number taken with `reserveLoad()`.
    @discardableResult
    public func load(url: URL, reserved request: Int) async -> Bool {
        await mount(AVAsset(url: url), probing: url, reserved: request)
    }

    /// Loads an asset that is not a file — `SilentTransport`'s, for a
    /// composition with no sound of its own — under a number taken with
    /// `reserveLoad()`, exactly as `load(url:reserved:)` loads a file: the
    /// same reset, the same numbering, the same end-of-item notification.
    /// An asset has no file to probe: `audioChannelCount` is 0.
    @discardableResult
    public func load(asset: AVAsset, reserved request: Int) async -> Bool {
        await mount(asset, probing: nil, reserved: request)
    }

    /// How a file's sound is probed after it is mounted. A test hook: the
    /// probe is the one write of a mount that lands later, after an await.
    var audioTrackProbe: @Sendable (URL) async -> (channels: Int, layout: String?)? = { url in
        guard let info = try? await VideoProbe.shared.probe(url: url).audioTrackInfo else { return nil }
        return (info.channelCount, info.layoutDescription)
    }
    /// The last probe started, so a test can wait for it to land.
    private(set) var audioProbeTask: Task<Void, Never>?

    private func mount(_ asset: AVAsset, probing url: URL?, reserved request: Int) async -> Bool {

        let duration: CMTime
        do {
            duration = try await asset.load(.duration)
        } catch {
            print("PlaybackEngine: Failed to load duration: \(error)")
            return true
        }

        let linearPCMOnly = await Self.isLinearPCMAudioOnly(asset)

        return await MainActor.run { () -> Bool in
            // Superseded while it read the file — another load, or an unload
            // that emptied the player on purpose: this item must not land.
            guard self.loadRequest == request else { return false }
            let playerItem = AVPlayerItem(asset: asset)
            self.stopReverseShuttle()
            self.isLinearPCMAudioOnly = linearPCMOnly

            self.statusObservation?.invalidate()
            self.statusObservation = nil
            self.durationObservation?.invalidate()
            self.durationObservation = nil
            self.itemStatusObservation?.invalidate()
            self.itemStatusObservation = nil
            self.presentationSizeObservation?.invalidate()
            self.presentationSizeObservation = nil

            self.duration = duration.seconds > 0 ? duration.seconds : 0
            self.currentTime = 0
            self.direction = .paused
            self.rate = 1.0
            self.isVideoLoaded = false
            self.displaySize = .zero

            // Every write that lands after this turn is for this load only,
            // checked on its token (set below, before the item goes in, and
            // moved on by the next load or an unload): a later mount, or an
            // unload, must not be overwritten by it.
            self.itemStatusObservation = playerItem.observe(\.status, options: [.new]) { [weak self] item, _ in
                guard let self, self.loadToken == request else { return }
                if item.status == .readyToPlay {
                    self.isVideoLoaded = true
                    self.durationObservation = item.observe(\.duration, options: [.new]) { [weak self] _, change in
                        guard let self, self.loadToken == request else { return }
                        if let newValue = change.newValue, newValue.seconds > 0 {
                            self.duration = newValue.seconds
                        }
                    }
                    if item.duration.seconds > 0 {
                        self.duration = item.duration.seconds
                    }
                } else if item.status == .failed {
                    print("PlaybackEngine: Player item failed: \(item.error?.localizedDescription ?? "unknown")")
                }
            }

            // The presentation size is 0×0 until the first video frame is
            // decoded, then becomes the true display size (PAR/aperture/transform
            // applied). `.initial` picks up a value that is already known; `.new`
            // catches the later update. Publishing it lets the overlay + DeckLink
            // re-fit to the picture actually shown.
            self.presentationSizeObservation = playerItem.observe(\.presentationSize, options: [.new, .initial]) { [weak self] item, _ in
                let size = item.presentationSize
                guard size.width > 0, size.height > 0 else { return }
                DispatchQueue.main.async {
                    guard let self, self.loadToken == request else { return }
                    self.displaySize = size
                }
            }

            // The end of THIS item, and of no other: a re-read swaps the item
            // while the old one may still be reporting.
            self.loadToken = request
            self.endedAt = nil
            self.seekTarget = nil
            if let observer = self.endObserver { NotificationCenter.default.removeObserver(observer) }
            let token = self.loadToken
            self.endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main) { [weak self] _ in
                    self?.itemDidPlayToEnd(token: token)
                }

            self.audioTapInstalled = false
            self.player.replaceCurrentItem(with: playerItem)
            // The item's clock is what the routed output follows.
            self.monitorOutput?.setTimebase(playerItem.timebase)

            // Re-attach the DeckLink video tap to the new item if one is active.
            if self.videoFrameSink != nil { self.attachVideoOutput() }

            // Not a file: nothing to probe, and no channels.
            guard let url else {
                self.audioChannelCount = 0
                self.audioLayoutDescription = nil
                return true
            }
            let probe = self.audioTrackProbe
            self.audioProbeTask = Task { [weak self] in
                if let info = await probe(url) {
                    await MainActor.run {
                        // The probe of an item since replaced or unloaded: a
                        // silent mount straight after a sound kept the
                        // sound's six channels.
                        guard let self, self.loadToken == request else { return }
                        self.audioChannelCount = info.channels
                        self.audioLayoutDescription = info.layout
                        self.scheduleApplyAudioMix()
                    }
                }
            }
            return true
        }
    }

    /// Empties the transport: no item, nothing to play or hear, the clock at
    /// zero. For a host whose next media cannot be loaded (nothing to play, a
    /// missing key), so the previous media is not left playable under it.
    /// Additive: nothing in the engine calls it, and `load(url:)` works after
    /// it as after any other item.
    public func unload() {
        pause()
        stopReverseShuttle()
        statusObservation?.invalidate()
        statusObservation = nil
        durationObservation?.invalidate()
        durationObservation = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        presentationSizeObservation?.invalidate()
        presentationSizeObservation = nil
        // An end or a seek still reported by the item going away is not ours,
        // and a load still reading its file must not mount after this.
        loadRequest &+= 1
        loadToken = loadRequest
        endedAt = nil
        seekTarget = nil
        if let observer = endObserver { NotificationCenter.default.removeObserver(observer) }
        endObserver = nil
        audioTapInstalled = false
        player.replaceCurrentItem(with: nil)
        monitorOutput?.setTimebase(nil)
        isVideoLoaded = false
        displaySize = .zero
        duration = 0
        rate = 1.0
        updateTime(time: 0)
    }

    /// Schedules an audio-mix rebuild to happen once playback is idle. Rebuilds
    /// are coalesced and deferred so they never block a play/pause/shuttle command.
    /// Every reason the item might need a processing tap, in one place — the
    /// deferral logic and the builder must agree, or a tap is promised and
    /// never installed.
    private var audioTapRequired: Bool {
        guard audioChannelCount > 0 else { return false }
        return (downmixToStereo && audioChannelCount > 2)
            || audioTapSink != nil
            || audioMeterSink != nil
            || audioProgramSink != nil
            || monitorOutput != nil
            || localAudioDelayMilliseconds > 0
    }

    private func scheduleApplyAudioMix() {
        pendingAudioMixRebuild = true
        // A tap that is newly NEEDED cannot wait for the next pause. Turning on
        // an SDI output mid-screening used to install nothing at all: the sink
        // was set, the rebuild was deferred, and nothing ever called it back —
        // so the card carried no sound until the operator happened to stop the
        // film, and both "Embed Audio" and the A/V offset appeared to do
        // nothing because there was no embedded audio to act on.
        //
        // Rebuilding during playback can hitch. That is a fair price at the
        // moment someone asks for the output, and it is not paid for changes
        // that only affect local monitoring — those still wait for a pause.
        if direction != .paused, audioTapRequired, !audioTapInstalled {
            pendingAudioMixRebuild = false
            applyAudioMix()
            return
        }
        guard direction == .paused else { return }
        // Coalesce multiple property changes into one rebuild at the end of the
        // current runloop turn.
        DispatchQueue.main.async { [weak self] in
            self?.applyAudioMixIfIdle()
        }
    }

    private func applyAudioMixIfIdle() {
        guard pendingAudioMixRebuild, direction == .paused else { return }
        pendingAudioMixRebuild = false
        applyAudioMix()
    }

    private func applyAudioMix() {
        guard let item = player.currentItem else {
            pendingAudioMixRebuild = true
            return
        }
        // Fold to stereo for monitoring only when multichannel + downmix is on.
        let foldForMonitoring = downmixToStereo && audioChannelCount > 2
        let needsTap = audioTapRequired
        guard needsTap, audioChannelCount > 0 else {
            item.audioMix = nil
            audioTapInstalled = false
            return
        }
        guard let assetTrack = item.asset.tracks(withMediaType: .audio).first else {
            item.audioMix = nil
            audioTapInstalled = false
            return
        }

        let params = AVMutableAudioMixInputParameters(track: assetTrack)
        // Sized for the item's real channel count: a 5.1 room monitors six
        // channels, and delaying only the two a stereo fold would produce is
        // how you end up with the surrounds running early.
        if localAudioDelay?.channelCount != audioChannelCount {
            localAudioDelay = AudioDelayLine(channelCount: audioChannelCount)
        }
        localAudioDelay?.delayMilliseconds = localAudioDelayMilliseconds
        localAudioDelay?.reset()
        let context = DownmixTapContext(channelCount: audioChannelCount,
                                        foldInPlace: foldForMonitoring,
                                        sink: audioTapSink,
                                        meterSink: audioMeterSink,
                                        programSink: audioProgramSink,
                                        delay: localAudioDelay,
                                        routed: monitorOutput)
        monitorOutput?.setTimebase(item.timebase)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(context).toOpaque()),
            init: { tap, clientInfo, tapStorageOut in
                tapStorageOut.pointee = clientInfo
            },
            finalize: { tap in
                Unmanaged<DownmixTapContext>.fromOpaque(
                    MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                Unmanaged<DownmixTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue().sampleRate = format.pointee.mSampleRate
            },
            unprepare: nil,
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                var range = CMTimeRange.invalid
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap, numberFrames, bufferListInOut, flagsOut, &range, numberFramesOut)
                guard status == noErr else { return }
                let context = Unmanaged<DownmixTapContext>.fromOpaque(
                    MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                context.process(bufferList: bufferListInOut, frameCount: Int(numberFramesOut.pointee),
                                timeRange: range)
            }
        )

        var tap: MTAudioProcessingTap?
        let err = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                             kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        guard err == noErr, let tap else {
            print("PlaybackEngine: downmix tap creation failed (\(err))")
            return
        }
        params.audioTapProcessor = tap

        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        item.audioMix = mix
        audioTapInstalled = true
    }

    // MARK: - Video frame tap

    /// Starts delivering decoded BGRA frames to `sink` at roughly `fps`. Safe to
    /// call repeatedly; replaces any prior sink. Frames are IOSurface-backed so
    /// they can be wrapped zero-copy by the DeckLink bridge. The timer runs on a
    /// dedicated high-priority queue (not the main queue) so the per-frame pull
    /// never contends with the UI runloop.
    public func installVideoFrameSink(fps: Double, _ sink: @escaping (CVPixelBuffer, CMTime) -> Void) {
        removeVideoFrameSink()
        videoFrameSink = sink
        attachVideoOutput()
        let interval = fps > 0 ? 1.0 / fps : 1.0 / 30.0
        let timer = DispatchSource.makeTimerSource(queue: videoTapQueue)
        timer.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.pumpVideoFrame() }
        timer.resume()
        videoTapTimer = timer
    }

    public func removeVideoFrameSink() {
        videoTapTimer?.cancel()
        videoTapTimer = nil
        if let vo = videoOutput, let item = player.currentItem {
            item.remove(vo)
        }
        videoOutput = nil
        videoFrameSink = nil
    }

    private func attachVideoOutput() {
        guard videoFrameSink != nil, let item = player.currentItem else { return }
        if let existing = videoOutput { item.remove(existing) }
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        let out = AVPlayerItemVideoOutput(pixelBufferAttributes: attrs)
        item.add(out)
        videoOutput = out
    }

    private func pumpVideoFrame() {
        guard let out = videoOutput, let sink = videoFrameSink else { return }
        let itemTime = out.itemTime(forHostTime: CACurrentMediaTime())
        guard out.hasNewPixelBuffer(forItemTime: itemTime),
              let pb = out.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) else { return }
        sink(pb, itemTime)
    }

    /// The operator's Play. At the end it starts again from the start (see
    /// below); a host resuming by itself uses `resume()`, which never does.
    public func play() {
        stopReverseShuttle()
        guard player.currentItem?.status != .failed else { return }
        // Play at the end starts again from the start, as a deck or an NLE
        // does: the item has nothing left to play from there, and a rate set
        // on it would stop again at once. At the end means the item played
        // to it and nothing has moved the playhead since (`endedAt`, cleared
        // by every seek, scrub, step and reverse), or the playhead is on the
        // last frame. Both from the engine's own position — the player's lags
        // a seek still in flight — and a seek in flight counts as where it
        // is going.
        let ended = endedAt != nil
        endedAt = nil
        if ended || Self.isOnLastFrame(seekTarget ?? currentTime, duration: duration,
                                      frameRate: frameRate.value) {
            seek(to: 0)
        }
        startForward()
    }

    /// Plays on from where the transport is, for a host resuming by itself —
    /// after a load, at the end of a wait for sound, after a sound re-read —
    /// never the operator's Play. It never jumps: on the last frame, or where
    /// the item ended, there is nothing to play on into, and it stays paused.
    public func resume() {
        stopReverseShuttle()
        guard player.currentItem?.status != .failed else { return }
        guard endedAt == nil,
              !Self.isOnLastFrame(seekTarget ?? currentTime, duration: duration,
                                  frameRate: frameRate.value)
        else {
            if direction != .paused { pause() }
            return
        }
        startForward()
    }

    private func startForward() {
        // Running, the transport clock is the right one for both picture and
        // overlay; a value left over from the last parked position would pin
        // the overlay to a frame the playhead has left.
        clearPresentedPicture()
        direction = .forward
        rate = 1.0
        logLatency("play → set rate")
        player.rate = 1.0
        onPlaybackStarted?()
    }

    public func pause() {
        stopReverseShuttle()
        // The picture already matches the playhead at the moment of a pause,
        // so fall back to the transport clock until the next jump reports a
        // freshly presented frame.
        clearPresentedPicture()
        direction = .paused
        rate = 0.0
        player.rate = 0.0
        player.pause()
        applyAudioMixIfIdle()
        onPlaybackStopped?()
    }

    public func togglePlayPause() {
        logLatency("togglePlayPause")
        if direction == .paused {
            play()
        } else if direction == .forward && rate == 1.0 {
            pause()
        } else {
            play()
        }
    }

    public func shuttleReverse() {
        logLatency("shuttleReverse")
        // Stop native forward motion first if we were shuttling forward.
        guard player.rate <= 0 || direction == .paused else {
            if direction == .forward && rate > 1.0 {
                rate -= 1.0
                player.rate = rate
            } else {
                pause()
            }
            return
        }

        switch direction {
        case .paused, .forward:
            direction = .reverse
            rate = -1.0
            startReverseShuttle()
        case .reverse:
            rate = max(rate - 1.0, -4.0)
            startReverseShuttle()
        default:
            direction = .reverse
            rate = -1.0
            startReverseShuttle()
        }
    }

    public func shuttleForward() {
        logLatency("shuttleForward")
        stopReverseShuttle()
        switch direction {
        case .paused:
            play()
        case .reverse where rate == -1.0:
            pause()
        case .reverse:
            rate += 1.0
            if rate >= 0 {
                play()
            } else {
                player.rate = rate
            }
        case .forward:
            if rate < 4.0 {
                rate += 1.0
                player.rate = rate
            }
        default:
            play()
        }
    }

    // MARK: - Discrete reverse shuttle

    private var isReverseStepInFlight = false

    /// Native AVPlayer negative-rate playback stalls on long-GOP media. We
    /// emulate reverse shuttle by stepping backward frame-by-frame on a timer.
    /// This keeps the J-key command responsive regardless of codec.
    ///
    /// Except when there is no picture in the item at all. A DCP plays against
    /// its extracted WAV, and the picture is a follower that shows whatever
    /// frame this clock is on — so stepping the clock back a second at a time
    /// IS the picture jumping a second at a time, five times a second. PCM has
    /// no GOP to stall on; the player runs it backwards on its own clock, and
    /// the follower gets a time that moves smoothly at the rate asked for.
    private func startReverseShuttle() {
        endedAt = nil
        stopReverseShuttle()
        guard rate < 0 else { return }

        if reverseShuttleMode(for: rate) == .native {
            // Running, the transport clock is right for picture and overlay
            // alike — the same reason `play()` drops the parked picture time.
            clearPresentedPicture()
            let wasMoving = player.rate != 0
            player.rate = rate
            if !wasMoving { onPlaybackStarted?() }
            return
        }
        // The stepper seeks a parked player. One still running backwards on
        // its own would be fighting every seek.
        if player.rate < 0 { player.rate = 0 }

        // Reverse shuttle speed: each J press doubles the effective speed.
        // -1× ≈ 1 s per step, -2× ≈ 2 s per step, -4× ≈ 4 s per step.
        // The timer fires every 0.2 s so the motion feels continuous and fast.
        let multiplier = abs(rate)             // 1.0, 2.0, or 4.0
        let step = 1.0 * Double(multiplier)    // seconds to step back each tick
        let interval = 0.2

        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.reverseStep(by: step)
        }
        RunLoop.main.add(timer, forMode: .common)
        reverseShuttleTimer = timer
        reverseStep(by: step) // immediate first step
    }

    private func stopReverseShuttle() {
        reverseShuttleTimer?.invalidate()
        reverseShuttleTimer = nil
        isReverseStepInFlight = false
    }

    /// How a reverse shuttle is produced.
    public enum ReverseShuttleMode: Equatable, Sendable {
        /// The player runs backwards on its own clock.
        case native
        /// A timer seeks a parked player backwards in steps.
        case stepped

        /// Native only where it is known to be safe: an item that is sound
        /// alone, all of it linear PCM, which the player says it can run
        /// backwards — and, past 1×, run backwards fast. Anything carrying
        /// picture, or compressed sound, keeps the stepper it has always had.
        public static func choose(isLinearPCMAudioOnly: Bool,
                                  canPlayReverse: Bool,
                                  canPlayFastReverse: Bool,
                                  rate: Float) -> ReverseShuttleMode {
            guard rate < 0, isLinearPCMAudioOnly, canPlayReverse else { return .stepped }
            if rate < -1, !canPlayFastReverse { return .stepped }
            return .native
        }
    }

    private func reverseShuttleMode(for rate: Float) -> ReverseShuttleMode {
        guard let item = player.currentItem, item.status == .readyToPlay else { return .stepped }
        return ReverseShuttleMode.choose(isLinearPCMAudioOnly: isLinearPCMAudioOnly,
                                         canPlayReverse: item.canPlayReverse,
                                         canPlayFastReverse: item.canPlayFastReverse,
                                         rate: rate)
    }

    /// True for an asset with no track but sound, every one of them LPCM.
    static func isLinearPCMAudioOnly(_ asset: AVAsset) async -> Bool {
        guard let tracks = try? await asset.load(.tracks), !tracks.isEmpty else { return false }
        for track in tracks {
            guard track.mediaType == .audio,
                  let formats = try? await track.load(.formatDescriptions),
                  !formats.isEmpty,
                  formats.allSatisfy({ $0.mediaSubType == .linearPCM }) else { return false }
        }
        return true
    }

    /// A player running backwards stops by itself at the start of the media
    /// (or on a stall), and says so only through its rate. Without this the
    /// engine would go on reporting a reverse shuttle over a parked transport:
    /// a pause button where the play button belongs, and a first press of L
    /// spent leaving a state nothing is in.
    private func setupReverseEndObserver() {
        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.reverseDidStopIfNeeded() }
        }
    }

    private func reverseDidStopIfNeeded() {
        // Not while the stepper is driving (the player is parked by design),
        // and not mid-scrub (parked on purpose, with the rate to restore held
        // in `rateBeforeScrub`).
        guard direction == .reverse, reverseShuttleTimer == nil,
              rateBeforeScrub == nil, player.rate == 0 else { return }
        // Publish where it stopped: the periodic observer's last sample can be
        // a thirtieth of a second short of the start.
        let stoppedAt = player.currentTime().seconds
        if stoppedAt.isFinite { updateTime(time: stoppedAt) }
        pause()
    }

    /// The current item played to its end (`AVPlayerItemDidPlayToEndTime`,
    /// for the item loaded under `token`). AVPlayer has stopped by itself —
    /// `actionAtItemEnd` is `.pause` — and says so only through its rate, so
    /// without this the engine went on reporting forward play: the pause
    /// symbol on a stopped transport, a first Play spent pausing, and a seek
    /// that left the picture still under that pause symbol.
    ///
    /// The notification, not the rate: a rate of 0 is also a stall, an item
    /// being swapped, a seek, the wait for sound — all of which must go on
    /// playing. This is posted only when the item really reached its end.
    func itemDidPlayToEnd(token: Int) {
        guard token == loadToken else { return }
        // Not mid-scrub: the drag owns the transport and restores it.
        guard rateBeforeScrub == nil else { return }
        // Running backwards, the player posts the same notification at the
        // START of the item. That stop is `reverseDidStopIfNeeded`'s, as it
        // always was; this one is for the end reached going forward.
        guard direction != .reverse, direction != .reverseFast, player.rate >= 0 else { return }
        let stoppedAt = player.currentTime().seconds
        // …and it can arrive after the reverse observer has already parked
        // the transport there, the direction then telling nothing. The end
        // reached going forward is at the end.
        guard !stoppedAt.isFinite || duration <= 0
                || Self.isOnLastFrame(stoppedAt, duration: duration, frameRate: frameRate.value)
        else { return }
        endedAt = stoppedAt.isFinite ? stoppedAt : duration
        if direction != .paused { pause() }
        updateTime(time: endedAt ?? duration)
    }

    /// Whether `position` is on the last frame or past it: at or after the
    /// start of the last frame, with a thousandth of a second for rounding.
    static func isOnLastFrame(_ position: Double, duration: Double, frameRate: Double) -> Bool {
        guard position.isFinite, duration > 0, frameRate > 0 else { return false }
        return position >= duration - 1 / frameRate - 0.001
    }

    private func reverseStep(by step: Double) {
        endedAt = nil
        guard !isReverseStepInFlight else { return }
        let newTime = max(currentTime - step, 0)
        guard newTime != currentTime else {
            pause()
            return
        }
        isReverseStepInFlight = true
        // Use the project frame rate as the timescale, but allow a small tolerance
        // so AVPlayer can satisfy the seek quickly without decoding every frame.
        let timescale = Int32(frameRate.value.rounded())
        let target = CMTime(seconds: newTime, preferredTimescale: timescale > 0 ? timescale : 600)
        let tolerance = CMTime(seconds: 0.5 / frameRate.value, preferredTimescale: timescale > 0 ? timescale : 600)
        player.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            self?.isReverseStepInFlight = false
            self?.updateTime(time: newTime)
        }
    }

    public func seek(to time: Double) {
        // Never seek (or display) before the start of the media. Callers map
        // absolute cue timecodes into player time by subtracting the video's
        // timebase offset, which can land before 0 for a cue that precedes the
        // video window.
        let clamped = max(0, time)
        // The playhead has been put somewhere: Play plays from here. Where it
        // is going is kept until it lands, for Play pressed before then.
        endedAt = nil
        seekTarget = clamped
        let timescale = Int32(frameRate.value.rounded())
        let cmTime = CMTime(seconds: clamped, preferredTimescale: timescale > 0 ? timescale : 600)
        // A seek on an item since replaced or unloaded reports a time that is
        // no longer the transport's.
        let token = loadToken
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            guard let self, self.loadToken == token else { return }
            if self.seekTarget == clamped { self.seekTarget = nil }
            self.updateTime(time: clamped)
        }
    }

    public func seek(to timecode: Timecode) {
        seek(to: timecode.seconds)
    }

    // MARK: - Scrubbing (interactive progress bar)

    private var rateBeforeScrub: Float?
    private var chaseTime: CMTime = .invalid
    private var isSeekInFlight = false

    /// Call once when a drag begins. Pauses playback, remembering the rate.
    public func beginScrubbing() {
        guard rateBeforeScrub == nil else { return }   // idempotent
        rateBeforeScrub = player.rate
        player.rate = 0
    }

    /// Call for every drag update (and for a plain click). Coalesces seeks.
    public func scrub(to time: Double) {
        endedAt = nil
        let t = max(0, min(time, duration))
        updateTime(time: t)                            // immediate UI feedback
        let timescale = Int32(frameRate.value.rounded())
        chaseTime = CMTime(seconds: t, preferredTimescale: timescale > 0 ? timescale : 600)
        seekToChaseTimeIfNeeded()
    }

    /// Call once when the drag ends. Restores the pre-scrub rate.
    public func endScrubbing() {
        guard let r = rateBeforeScrub else { return }  // no-op without begin
        rateBeforeScrub = nil
        if r != 0 {
            player.rate = r
            rate = r
            direction = r > 0 ? .forward : .reverse
        }
    }

    private func seekToChaseTimeIfNeeded() {
        guard !isSeekInFlight, chaseTime.isValid else { return }
        isSeekInFlight = true
        let target = chaseTime
        chaseTime = .invalid
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                self?.isSeekInFlight = false
                self?.seekToChaseTimeIfNeeded()        // chase the newest drag position
            }
        }
    }

    public func stepForward() {
        let frameDuration = 1.0 / frameRate.value
        let newTime = min(currentTime + frameDuration, duration)
        seek(to: newTime)
    }

    public func stepBackward() {
        let frameDuration = 1.0 / frameRate.value
        let newTime = max(currentTime - frameDuration, 0)
        seek(to: newTime)
    }

    private func setupTimeObserver() {
        let timescale = Int32(600)
        // 30 Hz, not 60: this observer fires on the MAIN queue and each tick
        // drives a SwiftUI re-render of everything bound to currentTime
        // (timeline playhead, waveform, overlays). At 60 Hz that congests the
        // main thread enough to stall the timecode readout's own updates
        // (measured 130–450 ms delivery gaps). 30 Hz halves the churn; the
        // picture (GPU) and the timecode field (its own live-clock timer) read
        // the clock directly, so neither loses smoothness.
        let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: timescale)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            // No item (unloaded): nothing to report, whatever time the player
            // gives — it can report the old item's once more as it goes.
            guard let self, time.seconds.isFinite, self.player.currentItem != nil else { return }
            self.updateTime(time: time.seconds)
        }
    }

    private func updateTime(time: Double) {
        currentTime = time
        updateTimecodeDisplay()
    }

    /// The time a timecode READOUT shows: the end of the media as its last
    /// frame. A player that played to the end (or a seek, scrub or step to
    /// it) stands at `duration`, the END of the last frame: shown as is it
    /// reads one frame past the last, the duration itself, while the picture
    /// shows the last frame. Any earlier time is left exactly as it is —
    /// within the last frame's own span it already names that frame.
    ///
    /// Display only. `currentTime` keeps the time itself: an out point marked
    /// at the end is the duration (ends are exclusive), and subtitle lookup
    /// and anything frame-accurate read it unchanged.
    public static func displayedTime(_ time: Double, duration: Double, frameRate: Double) -> Double {
        guard duration > 0, frameRate > 0, time.isFinite, time >= duration else { return time }
        return max(0, duration - 1 / frameRate)
    }

    private func updateTimecodeDisplay() {
        // Primary display: composition time — continuous from the first
        // reel's zero, consistent with the cue table and the export's
        // per-reel slicing. Reel-local time is auxiliary (see
        // `reelLocalTimecodeString`).
        currentTimecode = Timecode.fromSeconds(
            Self.displayedTime(currentTime, duration: duration, frameRate: frameRate.value)
                + timecodeOrigin.seconds,
            frameRate: frameRate)
    }

    /// Auxiliary reel-local timecode for a multi-reel DCP (each reel starts
    /// at its own zero), e.g. "R2 00:00:00:14". nil for non-multi-reel
    /// projects. Informational only — the primary display and the cue model
    /// are composition-time.
    public var reelLocalTimecodeString: String? {
        Self.reelLocalTimecodeString(for: Self.displayedTime(currentTime, duration: duration,
                                                             frameRate: frameRate.value),
                                     reelBoundaries: reelBoundaries,
                                     frameRate: frameRate)
    }

    /// Which reel the playhead is in, for anything that colours by reel
    /// identity. nil for non-multi-reel projects.
    public var currentReelIndex: Int? {
        guard !reelBoundaries.isEmpty else { return nil }
        return reelBoundaries.lastIndex(where: { currentTime >= $0.start - 1e-6 }) ?? 0
    }

    /// The auxiliary reel-local label for a player-time position — pure and
    /// static so the mapping is unit-testable without a player.
    /// Public so a readout outside this module can derive the same badge from
    /// a clock it read itself — see `SmoothTimecodeLabel`, which reads the live
    /// player rather than the published value.
    public static func reelLocalTimecodeString(for seconds: Double,
                                               reelBoundaries: [(start: Double, end: Double)],
                                               frameRate: FrameRate) -> String? {
        guard !reelBoundaries.isEmpty else { return nil }
        let idx = reelBoundaries.lastIndex(where: { seconds >= $0.start - 1e-6 }) ?? 0
        let reel = reelBoundaries[idx]
        let tc = Timecode.fromSeconds(max(0, seconds - reel.start), frameRate: frameRate)
        return "R\(idx + 1) \(tc.smpteString)"
    }

    public static func probeVideoSize(url: URL) async -> CGSize {
        do {
            let result = try await VideoProbe.shared.probe(url: url)
            if let size = result.videoTrackInfo?.displaySize, size.width > 0, size.height > 0 {
                return size
            }
            if let size = result.resolution, size.width > 0, size.height > 0 {
                return CGSize(width: size.width, height: size.height)
            }
        } catch {
            print("PlaybackEngine: Failed to probe video size: \(error)")
        }
        return CGSize(width: 1920, height: 1080)
    }
}

/// Holds precomputed BS.775 coefficients for the tap's C callbacks.
/// The tap delivers non-interleaved Float32 (one mBuffer per channel) for
/// multichannel PCM; we fold every channel into channels 0/1 and copy the
/// result back to ALL buffers so downstream channel routing stays valid.
/// Interleaved Float32 (one buffer, mNumberChannels > 1) is handled too.
/// `internal` (not private) so AlphaSubVideoTests can reach it via @testable.
final class DownmixTapContext {
    let coefficients: [(left: Double, right: Double)]
    /// Write the folded stereo back into the source buffers (monitoring path).
    let foldInPlace: Bool
    /// Optional stereo capture (DeckLink). Called with interleaved L/R float.
    let sink: ((UnsafePointer<Float>, Int, Int) -> Void)?
    /// Per-channel peaks, PRE-fold. See PlaybackEngine.audioMeterSink.
    let meterSink: ((UnsafePointer<Float>, Int, Int) -> Void)?
    /// Every channel's SAMPLES, PRE-fold and interleaved. The meter sink
    /// carries peaks, which is all a meter needs and nothing an SDI embedder
    /// can use. See PlaybackEngine.audioProgramSink.
    let programSink: ((UnsafePointer<Float>, Int, Int) -> Void)?
    /// Reused interleaved-stereo scratch for the sink; grown as needed.
    private var scratch: [Float] = []
    /// Reused per-channel peak scratch for the meter. Preallocated at init:
    /// this is filled on the audio render thread, where an allocation is a
    /// dropout.
    private var meterPeaks: [Float] = []
    /// Reused interleaved scratch for the program sink, for the layout that
    /// arrives one buffer per channel. Grown off the real-time path.
    private var programScratch: [Float] = []
    /// Holds the Mac's own output back to meet an SDI picture. Applied LAST, so
    /// the SDI capture above leaves undelayed — the card has its own trim, and
    /// delaying both would move the two apart again.
    let delay: AudioDelayLine?
    /// The multichannel output, when the sound is routed rather than played
    /// by AVPlayer. Handed every channel with its media position.
    let routed: MultichannelMonitorOutput?
    /// The tap's processing rate, from `prepare`.
    var sampleRate: Double = 0
    /// Reused channel-pointer array, so the real-time path builds no array.
    private var channelPointers: [UnsafeMutablePointer<Float>] = []

    init(channelCount: Int,
         foldInPlace: Bool = true,
         sink: ((UnsafePointer<Float>, Int, Int) -> Void)? = nil,
         meterSink: ((UnsafePointer<Float>, Int, Int) -> Void)? = nil,
         programSink: ((UnsafePointer<Float>, Int, Int) -> Void)? = nil,
         delay: AudioDelayLine? = nil,
         routed: MultichannelMonitorOutput? = nil) {
        coefficients = DownmixMatrix.coefficients(channelCount: channelCount)
        self.routed = routed
        self.foldInPlace = foldInPlace
        self.sink = sink
        self.meterSink = meterSink
        self.programSink = programSink
        self.delay = delay
        channelPointers.reserveCapacity(max(1, channelCount))
        meterPeaks = [Float](repeating: 0, count: max(1, channelCount))
    }

    /// Largest absolute sample per channel, before anything else touches the
    /// buffer. Called first in both layouts: metering the folded signal would
    /// show a 5.1 mix as two identical bars, and metering after the delay line
    /// would report a level the operator has not heard yet.
    private func forwardMeter(nonInterleaved channels: [UnsafeMutablePointer<Float>],
                              frameCount: Int) {
        guard let meterSink, !channels.isEmpty else { return }
        let lanes = min(channels.count, meterPeaks.count)
        for ch in 0..<lanes {
            var peak: Float = 0
            let buf = channels[ch]
            for frame in 0..<frameCount {
                let a = abs(buf[frame])
                if a > peak { peak = a }
            }
            meterPeaks[ch] = peak
        }
        meterPeaks.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress { meterSink(base, lanes, frameCount) }
        }
    }

    private func forwardMeter(interleaved data: UnsafeMutablePointer<Float>,
                              channelCount nCh: Int, frameCount: Int) {
        guard let meterSink else { return }
        let lanes = min(nCh, meterPeaks.count)
        for ch in 0..<lanes { meterPeaks[ch] = 0 }
        for frame in 0..<frameCount {
            let base = frame * nCh
            for ch in 0..<lanes {
                let a = abs(data[base + ch])
                if a > meterPeaks[ch] { meterPeaks[ch] = a }
            }
        }
        meterPeaks.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress { meterSink(base, lanes, frameCount) }
        }
    }

    /// Hands every channel's samples on, interleaved, before the fold reaches
    /// them. The fold is IN PLACE, so a consumer that wanted the discrete
    /// channels and read them afterwards would find six copies of the stereo
    /// mix — the same trap that made the meters show two bars on a 5.1
    /// package.
    private func forwardProgram(nonInterleaved channels: [UnsafeMutablePointer<Float>],
                                frameCount: Int) {
        guard programSink != nil || routed != nil, !channels.isEmpty else { return }
        let nCh = channels.count
        let needed = frameCount * nCh
        if programScratch.count < needed {
            programScratch = [Float](repeating: 0, count: needed)
        }
        programScratch.withUnsafeMutableBufferPointer { out in
            guard let base = out.baseAddress else { return }
            for frame in 0..<frameCount {
                let row = frame * nCh
                for ch in 0..<nCh { base[row + ch] = channels[ch][frame] }
            }
            programSink?(base, nCh, frameCount)
        }
    }

    /// Hands the channels to the routed output; true when it will play them,
    /// in which case AVPlayer's own copy must be silenced.
    private func route(_ interleaved: UnsafePointer<Float>, channels: Int, frameCount: Int,
                       timeRange: CMTimeRange) -> Bool {
        guard let routed, sampleRate > 0, timeRange.start.isNumeric else { return false }
        let start = Int64((timeRange.start.seconds * sampleRate).rounded())
        return routed.accept(interleaved, channels: channels, frames: frameCount,
                             startSample: start, sampleRate: sampleRate)
    }

    private func forwardProgram(interleaved data: UnsafeMutablePointer<Float>,
                                channelCount nCh: Int, frameCount: Int) {
        // Already the layout the sink wants, and still untouched by the fold.
        programSink?(data, nCh, frameCount)
    }

    func process(bufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: Int,
                 timeRange: CMTimeRange = .invalid) {
        let abl = UnsafeMutableAudioBufferListPointer(bufferList)
        guard frameCount > 0 else { return }
        let capturing = sink != nil
        if capturing, scratch.count < frameCount * 2 {
            scratch = [Float](repeating: 0, count: frameCount * 2)
        }

        if abl.count == 1, Int(abl[0].mNumberChannels) > 1 {
            if let data = abl[0].mData?.assumingMemoryBound(to: Float.self), routed != nil {
                let nCh = Int(abl[0].mNumberChannels)
                forwardMeter(interleaved: data, channelCount: nCh, frameCount: frameCount)
                forwardProgram(interleaved: data, channelCount: nCh, frameCount: frameCount)
                if route(data, channels: nCh, frameCount: frameCount, timeRange: timeRange) {
                    data.update(repeating: 0, count: frameCount * nCh)
                    return
                }
                // Not routing (shuttle, a rate the output was not opened at):
                // AVPlayer plays as before. Meter and program already went.
                processInterleaved(buffer: abl[0], frameCount: frameCount, forwarded: true)
                forwardScratch(frameCount)
                return
            }
            processInterleaved(buffer: abl[0], frameCount: frameCount)
            forwardScratch(frameCount)
            return
        }

        // Non-interleaved: one buffer per channel, mNumberChannels == 1.
        guard abl.count == coefficients.count else { return }
        let channels: [UnsafeMutablePointer<Float>] = abl.compactMap {
            $0.mData?.assumingMemoryBound(to: Float.self)
        }
        guard channels.count == abl.count else { return }

        forwardMeter(nonInterleaved: channels, frameCount: frameCount)
        forwardProgram(nonInterleaved: channels, frameCount: frameCount)

        if routed != nil {
            let routedNow = programScratch.withUnsafeBufferPointer { buffer -> Bool in
                guard let base = buffer.baseAddress else { return false }
                return route(base, channels: channels.count, frameCount: frameCount, timeRange: timeRange)
            }
            if routedNow {
                for buffer in channels { buffer.update(repeating: 0, count: frameCount) }
                return
            }
        }

        // With neither a fold nor a capture to do, the tap exists only to hold
        // the sound back (or to meter it) — so skip the matrix entirely rather
        // than compute a downmix nobody asked for on the real-time thread.
        guard capturing || foldInPlace else {
            delay?.process(channels, frameCount: frameCount, stride: 1)
            return
        }

        for frame in 0..<frameCount {
            var lo: Double = 0, ro: Double = 0
            for (ch, c) in coefficients.enumerated() {
                let s = Double(channels[ch][frame])
                lo += s * c.left
                ro += s * c.right
            }
            let l = Float(max(-1, min(1, lo)))
            let r = Float(max(-1, min(1, ro)))
            if capturing { scratch[frame * 2] = l; scratch[frame * 2 + 1] = r }
            if foldInPlace {
                for (ch, buf) in channels.enumerated() {
                    buf[frame] = (ch % 2 == 0) ? l : r   // even taps→L, odd→R
                }
            }
        }
        forwardScratch(frameCount)
        delay?.process(channels, frameCount: frameCount, stride: 1)
    }

    /// Interleaved layout: a single buffer holding frames of `nCh` samples.
    private func processInterleaved(buffer: AudioBuffer, frameCount: Int, forwarded: Bool = false) {
        let nCh = Int(buffer.mNumberChannels)
        guard nCh == coefficients.count,
              let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
        let capturing = sink != nil

        // Interleaved: one pointer per channel into the same buffer, each
        // walking with a stride of the channel count.
        func applyDelay() {
            guard let delay, delay.isActive else { return }
            channelPointers.removeAll(keepingCapacity: true)
            for ch in 0..<nCh { channelPointers.append(data + ch) }
            delay.process(channelPointers, frameCount: frameCount, stride: nCh)
        }

        if !forwarded {
            forwardMeter(interleaved: data, channelCount: nCh, frameCount: frameCount)
            forwardProgram(interleaved: data, channelCount: nCh, frameCount: frameCount)
        }

        guard capturing || foldInPlace else {
            applyDelay()
            return
        }

        for frame in 0..<frameCount {
            let base = frame * nCh
            var lo: Double = 0, ro: Double = 0
            for (ch, c) in coefficients.enumerated() {
                let s = Double(data[base + ch])
                lo += s * c.left
                ro += s * c.right
            }
            let l = Float(max(-1, min(1, lo)))
            let r = Float(max(-1, min(1, ro)))
            if capturing { scratch[frame * 2] = l; scratch[frame * 2 + 1] = r }
            if foldInPlace {
                for ch in 0..<nCh {
                    data[base + ch] = (ch % 2 == 0) ? l : r   // even slots→L, odd→R
                }
            }
        }
        applyDelay()
    }

    private func forwardScratch(_ frameCount: Int) {
        guard let sink else { return }
        scratch.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress { sink(base, frameCount, 2) }
        }
    }
}