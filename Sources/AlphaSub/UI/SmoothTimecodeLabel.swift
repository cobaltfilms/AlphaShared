import SwiftUI
import AppKit
import Combine
import AlphaSubCore
import AlphaSubVideo

// MARK: - A timecode readout that does not judder during playback
//
// The picture runs on its own clock, off the main thread. The timecode does
// not: bound to the engine's `@Published currentTimecode`, it arrives through
// SwiftUI's diffing, and under main-thread load AVPlayer's periodic observer
// coalesces — so the readout skips several frames and then catches up while the
// picture beside it stays perfectly smooth. AlphaSUB hit this in July 2026 and
// fixed it by reading the LIVE player clock on a private timer and touching
// main only to set a string; this is that fix, in the shared layer, so AlphaDCP
// gets it too.
//
// An NSTextField rather than SwiftUI `Text`: setting `stringValue` is a
// property write on one view, while a `Text` bound to published state re-runs
// the enclosing body and everything SwiftUI decides depends on it — 24 to 60
// times a second, which is the load being escaped.

/// Read-only SMPTE readout that follows the transport smoothly.
///
/// While the transport is stopped the value comes from the engine's published
/// timecode (so a seek, a scrub or a frame step lands exactly). While it is
/// playing, the timer is the sole driver — a published value and a live value
/// fighting each other jitters worse than either alone.
public struct SmoothTimecodeLabel: NSViewRepresentable {
    /// The transport to follow.
    public let engine: PlaybackEngine
    /// Shown when there is nothing loaded. Dashes rather than 00:00:00:00: a
    /// resting transport showing a real-looking timecode invites the reading
    /// that the position means something.
    public let placeholder: String
    public let font: NSFont
    public let color: NSColor
    /// Reel-local rather than composition timecode, for the badge beside it.
    public let reelLocal: Bool

    public init(engine: PlaybackEngine,
                placeholder: String = "--:--:--:--",
                font: NSFont = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
                color: NSColor = .labelColor,
                reelLocal: Bool = false) {
        self.engine = engine
        self.placeholder = placeholder
        self.font = font
        self.color = color
        self.reelLocal = reelLocal
    }

    public func makeNSView(context: Context) -> SmoothTimecodeNSLabel {
        let label = SmoothTimecodeNSLabel(labelWithString: placeholder)
        label.font = font
        label.textColor = color
        label.placeholder = placeholder
        label.reelLocal = reelLocal
        label.attach(to: engine)
        return label
    }

    public func updateNSView(_ nsView: SmoothTimecodeNSLabel, context: Context) {
        // Appearance only. The VALUE never flows through here: an update that
        // re-set the string would put the readout back on SwiftUI's cadence,
        // which is the whole thing being avoided.
        nsView.font = font
        nsView.textColor = color
        nsView.placeholder = placeholder
        nsView.reelLocal = reelLocal
        nsView.attach(to: engine)
    }
}

public final class SmoothTimecodeNSLabel: NSTextField {
    fileprivate var placeholder = "--:--:--:--"
    fileprivate var reelLocal = false

    private weak var engine: PlaybackEngine?
    private var cancellables = Set<AnyCancellable>()
    private var ticker: DispatchSourceTimer?
    private var lastString = ""

    deinit { ticker?.cancel() }

    /// Point the label at a transport. Idempotent — the view representable
    /// calls it on every update, and re-subscribing on each SwiftUI pass would
    /// be its own leak.
    fileprivate func attach(to engine: PlaybackEngine) {
        guard self.engine !== engine else { return }
        self.engine = engine
        cancellables.removeAll()

        // Stopped: the published value, which is authoritative for seeks and
        // frame steps.
        engine.$currentTimecode
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak engine] _ in
                // Whether the PLAYER is running — not `engine.rate`, which is
                // the shuttle speed and starts at 1.0. Until something had
                // played and paused once it was never 0, so every seek on a
                // freshly opened composition left the readout at 00:00:00:00.
                guard let self, let engine,
                      (engine.playerView?.rate ?? 0) == 0 else { return }
                self.show(self.text(for: engine))
            }
            .store(in: &cancellables)

        engine.$isVideoLoaded
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak engine] _ in
                guard let self, let engine else { return }
                self.show(self.text(for: engine))
            }
            .store(in: &cancellables)

        // Playing: the live clock, read off-main at frame-ish rate. The only
        // main-thread work is the string assignment, which interleaves with
        // SwiftUI's rather than queuing behind it.
        ticker?.cancel()
        let timer = DispatchSource.makeTimerSource(
            queue: DispatchQueue(label: "com.alphasub.timecode.label", qos: .userInitiated))
        timer.schedule(deadline: .now(), repeating: 1.0 / 60.0, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self, weak engine] in
            guard let self, let engine,
                  let player = engine.playerView, player.rate != 0 else { return }
            let seconds = player.currentTime().seconds
            guard seconds.isFinite else { return }
            let string = Self.text(seconds: seconds, engine: engine, reelLocal: self.reelLocal)
                ?? self.placeholder
            DispatchQueue.main.async { self.show(string) }
        }
        timer.resume()
        ticker = timer

        show(text(for: engine))
    }

    private func show(_ string: String) {
        guard string != lastString else { return }
        lastString = string
        stringValue = string
    }

    private func text(for engine: PlaybackEngine) -> String {
        guard engine.isVideoLoaded else { return placeholder }
        return Self.text(seconds: engine.currentTime, engine: engine, reelLocal: reelLocal)
            ?? placeholder
    }

    /// The same two derivations the engine publishes, evaluated on whichever
    /// thread is asking. Kept beside each other so the live path and the
    /// published path can never format the same instant differently.
    private static func text(seconds: Double, engine: PlaybackEngine,
                             reelLocal: Bool) -> String? {
        // The end of the media reads as its last frame, as the engine's own
        // readout does (`PlaybackEngine.displayedTime`).
        let seconds = PlaybackEngine.displayedTime(seconds, duration: engine.duration,
                                                   frameRate: engine.frameRate.value)
        if reelLocal {
            return PlaybackEngine.reelLocalTimecodeString(
                for: seconds,
                reelBoundaries: engine.reelBoundaries,
                frameRate: engine.frameRate)
        }
        return Timecode.fromSeconds(seconds + engine.timecodeOrigin.seconds,
                                    frameRate: engine.frameRate).smpteString
    }
}
