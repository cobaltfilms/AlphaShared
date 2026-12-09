import SwiftUI

// Playback statistics, shared by both applications.
//
// The counters themselves are kept where the frames are — the DCP display loop,
// the DeckLink controllers — because those are the only places that know a
// frame was shown or thrown away. What lives here is the arithmetic that turns
// two readings of those counters into rates, and the panel that shows them.
// That arithmetic is where the mistakes are (a rate is a difference over a
// difference, and both can be zero), so it is a pure function with tests rather
// than something computed in a SwiftUI body.
//
// Sampling is the caller's job, ~2 Hz. Nothing here may be called from an audio
// thread or a display queue: it allocates.

/// One reading of the monotonic counters. Every field is a running total since
/// playback started, not a rate — deltas are taken here so a caller can never
/// report a rate over the wrong interval.
public struct PlaybackStatsSample: Equatable, Sendable {
    /// Frames actually put on screen. Nil when the picture path does not count
    /// them — AVFoundation paces itself and reports no such total — which the
    /// panel shows as "—". A zero would read as a stall.
    public var presentedFrames: Int?
    /// Frames decoded too late to be shown, or thrown away because the pipeline
    /// was still busy with the previous one.
    public var droppedFrames: Int
    /// Frames handed to the video card. Nil when nothing is being output.
    public var outputFrames: Int?
    /// Frames the card was not given because a compose was still in flight, or
    /// because it refused them.
    public var outputDroppedFrames: Int
    /// Frames sitting in the card's hardware queue right now — an instantaneous
    /// depth, not a total. Nil when nothing is being output.
    public var bufferedFrames: Int?
    /// The rate the material runs at, for the "× realtime" comparison.
    public var expectedFPS: Double

    public init(presentedFrames: Int? = nil,
                droppedFrames: Int = 0,
                outputFrames: Int? = nil,
                outputDroppedFrames: Int = 0,
                bufferedFrames: Int? = nil,
                expectedFPS: Double = 0) {
        self.presentedFrames = presentedFrames
        self.droppedFrames = droppedFrames
        self.outputFrames = outputFrames
        self.outputDroppedFrames = outputDroppedFrames
        self.bufferedFrames = bufferedFrames
        self.expectedFPS = expectedFPS
    }
}

/// The statistics panel's own publisher.
///
/// These update twice a second for as long as the panel is on. Published from
/// the app model — where every menu, pane and inspector observes it — that
/// cadence rebuilt the whole UI at 2 Hz: an open SwiftUI menu is torn down and
/// re-expanded on each rebuild, so the Video Output submenu flickered and could
/// not be clicked while the panel was showing. Same rule as the playback
/// engine: high-frequency state gets its own object, and only the view that
/// draws it observes that object.
@MainActor
public final class PlaybackStatsBox: ObservableObject {
    @Published public var stats = PlaybackStats()
    public init() {}
}

/// What the panel shows: rates over the last sampling interval, plus the totals
/// that a rate hides.
public struct PlaybackStats: Equatable, Sendable {
    /// Frames per second actually reaching the screen. Nil until two samples
    /// exist — a rate needs an interval, and inventing one from a single
    /// reading is how a stalled player comes to report full speed.
    public var pictureFPS: Double?
    /// `pictureFPS` as a fraction of the material's rate: 1.0 is realtime.
    public var speed: Double?
    /// Frames per second reaching the card.
    public var outputFPS: Double?
    public var droppedTotal: Int
    public var droppedRecently: Int
    public var outputDroppedTotal: Int
    public var outputDroppedRecently: Int
    public var bufferedFrames: Int?
    public var expectedFPS: Double

    public init(pictureFPS: Double? = nil, speed: Double? = nil, outputFPS: Double? = nil,
                droppedTotal: Int = 0, droppedRecently: Int = 0,
                outputDroppedTotal: Int = 0, outputDroppedRecently: Int = 0,
                bufferedFrames: Int? = nil, expectedFPS: Double = 0) {
        self.pictureFPS = pictureFPS
        self.speed = speed
        self.outputFPS = outputFPS
        self.droppedTotal = droppedTotal
        self.droppedRecently = droppedRecently
        self.outputDroppedTotal = outputDroppedTotal
        self.outputDroppedRecently = outputDroppedRecently
        self.bufferedFrames = bufferedFrames
        self.expectedFPS = expectedFPS
    }

    /// True when the picture is not keeping up with the material — the state
    /// worth colouring, since everything else in the panel is context for it.
    public var isBehind: Bool {
        guard let speed, expectedFPS > 0 else { return false }
        return speed < 0.95
    }
}

/// Turns successive counter readings into rates.
///
/// Not thread-safe and not meant to be: the sampling timer runs on the main
/// actor, and everything it reads is either an atomic counter or a plain load.
public final class PlaybackStatsMeter {
    /// Recent readings, oldest first, reaching back about `window`.
    private var history: [(sample: PlaybackStatsSample, time: TimeInterval)] = []

    /// How far back a rate is measured. Over half a second a steady 24 fps
    /// read as 23.9 then 24.1: twelve frames each time, divided by a UI timer
    /// that fires a couple of milliseconds early or late (2026-12-09). Over two
    /// seconds the same jitter is a quarter as large, and the panel says 24.0.
    public let window: TimeInterval

    public init(window: TimeInterval = 2) { self.window = window }

    /// Forget the history, so the next sample starts a fresh interval. Call
    /// when playback restarts or the source changes — otherwise the first
    /// reading after the gap is divided by however long the gap was.
    public func reset() { history = [] }

    /// Folds a reading into the meter and returns what to display.
    ///
    /// `time` is any monotonic seconds value. Counters that go backwards (a new
    /// source, a reset the caller forgot) restart the interval rather than
    /// producing a negative rate.
    public func update(_ sample: PlaybackStatsSample, at time: TimeInterval) -> PlaybackStats {
        // Keep one reading at or beyond the window's start, so the window is
        // spanned in full once there is enough history.
        while history.count > 1, time - history[1].time >= window { history.removeFirst() }
        defer { history.append((sample, time)) }
        let previous = history.last

        var stats = PlaybackStats(droppedTotal: sample.droppedFrames,
                                  outputDroppedTotal: sample.outputDroppedFrames,
                                  bufferedFrames: sample.bufferedFrames,
                                  expectedFPS: sample.expectedFPS)

        guard let previous else { return stats }
        let elapsed = time - previous.time
        guard elapsed > 0 else { return stats }

        // A pair of counters only yields a rate if both readings exist; a path
        // that starts or stops counting mid-interval has no interval.
        let presented = delta(sample.presentedFrames, previous.sample.presentedFrames)
        let output = delta(sample.outputFrames, previous.sample.outputFrames)
        let dropped = sample.droppedFrames - previous.sample.droppedFrames
        let outputDropped = sample.outputDroppedFrames - previous.sample.outputDroppedFrames
        guard (presented ?? 0) >= 0, (output ?? 0) >= 0, dropped >= 0, outputDropped >= 0 else {
            // A counter went backwards: the source was replaced. Report totals,
            // no rates, and let the next interval be the first real one.
            history = []
            return stats
        }

        if let pictureFPS = rate(\.presentedFrames, now: sample, at: time) {
            stats.pictureFPS = pictureFPS
            if sample.expectedFPS > 0 { stats.speed = pictureFPS / sample.expectedFPS }
        }
        stats.outputFPS = rate(\.outputFrames, now: sample, at: time)
        stats.droppedRecently = dropped
        stats.outputDroppedRecently = outputDropped
        return stats
    }

    /// A counter's rate from the oldest reading in the window back to which it
    /// was counted without a gap: a path that starts counting mid-window is
    /// measured from its first reading, not divided by time it was not there.
    private func rate(_ counter: KeyPath<PlaybackStatsSample, Int?>,
                      now sample: PlaybackStatsSample, at time: TimeInterval) -> Double? {
        guard let current = sample[keyPath: counter] else { return nil }
        var from: (count: Int, time: TimeInterval)?
        for entry in history.reversed() {
            guard let count = entry.sample[keyPath: counter] else { break }
            from = (count, entry.time)
        }
        guard let from, time > from.time else { return nil }
        return Double(current - from.count) / (time - from.time)
    }

    private func delta(_ now: Int?, _ before: Int?) -> Int? {
        guard let now, let before else { return nil }
        return now - before
    }
}

/// The panel itself: a small dark slab in the corner of the picture.
///
/// Deliberately drawn over the image and deliberately optional — in a mastering
/// tool the picture is the document, so this is only ever there because someone
/// asked for it.
public struct PlaybackStatsOverlay: View {
    private let stats: PlaybackStats
    private let outputActive: Bool
    private let note: String?

    /// - Parameters:
    ///   - outputActive: whether frames are going to a card. The output rows are
    ///     hidden rather than zeroed when they aren't — a zero reads as a fault.
    ///   - note: one free line for whatever the host knows and this does not,
    ///     e.g. how a package's frame index was built.
    public init(stats: PlaybackStats, outputActive: Bool, note: String? = nil) {
        self.stats = stats
        self.outputActive = outputActive
        self.note = note
    }

    private func fps(_ value: Double?) -> String {
        guard let value else { return "\u{2014}" }
        return String(format: "%.1f", value)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            row(String(localized: "Picture"),
                "\(fps(stats.pictureFPS)) fps",
                warn: stats.isBehind)
            if let speed = stats.speed {
                row(String(localized: "Speed"), String(format: "%.2f\u{00D7}", speed),
                    warn: stats.isBehind)
            }
            row(String(localized: "Dropped"),
                stats.droppedRecently > 0
                    ? "\(stats.droppedTotal) (+\(stats.droppedRecently))"
                    : "\(stats.droppedTotal)",
                warn: stats.droppedRecently > 0)
            if outputActive {
                Divider().overlay(.white.opacity(0.25))
                row(String(localized: "SDI"), "\(fps(stats.outputFPS)) fps", warn: false)
                row(String(localized: "SDI dropped"),
                    stats.outputDroppedRecently > 0
                        ? "\(stats.outputDroppedTotal) (+\(stats.outputDroppedRecently))"
                        : "\(stats.outputDroppedTotal)",
                    warn: stats.outputDroppedRecently > 0)
                if let buffered = stats.bufferedFrames {
                    // The number that would have named the 2026-08-11 lag on
                    // sight: a queue that drifts steadily toward zero (or piles
                    // up) is a cadence disagreement, not a slow decoder.
                    row(String(localized: "Buffered"), "\(buffered)", warn: buffered == 0)
                }
            }
            if let note, !note.isEmpty {
                Divider().overlay(.white.opacity(0.25))
                Text(note)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .font(.system(size: 11, weight: .regular, design: .monospaced))
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
        .foregroundStyle(.white)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func row(_ label: String, _ value: String, warn: Bool) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .foregroundStyle(.white.opacity(0.65))
            Spacer(minLength: 8)
            Text(value)
                .foregroundStyle(warn ? .orange : .white)
        }
        .frame(minWidth: 132, alignment: .leading)
    }
}
