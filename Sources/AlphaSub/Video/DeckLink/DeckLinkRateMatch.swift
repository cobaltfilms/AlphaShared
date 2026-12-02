import Foundation
import CoreGraphics

/// Whether a chosen DeckLink output mode runs at the same cadence as the source
/// being played into it.
///
/// This is the rule behind the "DeckLink lag" of 2026-08-11: a 25 fps DCP sent
/// to a card running another mode is not late and is not badly buffered — the
/// card simply consumes frames at a rate the source does not supply, so the
/// hardware queue drains (or backs up) steadily until the picture visibly
/// trails. Nothing in the pipeline resamples, so *any* difference is a fault,
/// including a clean integer multiple: pushing 25 decoded frames a second into
/// a 50p mode starves it exactly as surely as 24 into 25.
///
/// Pure value math, no SDK handle — so the decision is testable without
/// hardware, which is the whole reason it lives here rather than in the two
/// app-side controllers that consume it.
public enum DeckLinkRateMatch {

    /// Frame rates are equal within this many fps.
    ///
    /// Tight enough to keep 23.976 (24000/1001 = 23.976023…) distinct from 24
    /// and 29.97 from 30 — the two mismatches most likely to be waved through —
    /// while absorbing the rounding of a rate the SDK reports as a Double.
    public static let tolerance = 0.01

    /// True when a mode's cadence can carry the source without drift.
    public static func matches(modeFPS: Double, sourceFPS: Double) -> Bool {
        guard modeFPS > 0, sourceFPS > 0 else { return false }
        return abs(modeFPS - sourceFPS) <= tolerance
    }

    /// A cadence disagreement worth telling the operator about.
    public struct Mismatch: Equatable, Sendable {
        /// The rate the material actually runs at (a DCP's edit rate, a track's
        /// frame rate).
        public let sourceFPS: Double
        /// The rate the selected output mode runs at.
        public let outputFPS: Double
        /// True when the device offers no mode at the source's rate at all, so
        /// the operator cannot fix this by choosing differently.
        public let noExactModeAvailable: Bool

        public init(sourceFPS: Double, outputFPS: Double, noExactModeAvailable: Bool) {
            self.sourceFPS = sourceFPS
            self.outputFPS = outputFPS
            self.noExactModeAvailable = noExactModeAvailable
        }
    }

    /// Compares the selected mode against the source rate.
    ///
    /// Returns nil when the two agree, when either is unknown, or when there is
    /// no mode selected — an absent selection is a different failure, reported
    /// elsewhere, and stacking two messages on it helps nobody.
    public static func mismatch(mode: DeckLinkOutputMode?,
                                sourceFPS: Double?,
                                available modes: [DeckLinkOutputMode] = []) -> Mismatch? {
        guard let mode, let sourceFPS, sourceFPS > 0, mode.fps > 0 else { return nil }
        guard !matches(modeFPS: mode.fps, sourceFPS: sourceFPS) else { return nil }
        return Mismatch(sourceFPS: sourceFPS,
                        outputFPS: mode.fps,
                        noExactModeAvailable: !modes.contains {
                            matches(modeFPS: $0.fps, sourceFPS: sourceFPS)
                        })
    }

    /// The modes that run at the source's rate, in the order the device
    /// reported them.
    public static func exactMatches(in modes: [DeckLinkOutputMode],
                                    sourceFPS: Double) -> [DeckLinkOutputMode] {
        modes.filter { matches(modeFPS: $0.fps, sourceFPS: sourceFPS) }
    }

    /// Pre-picks the mode to select when the user has no stored choice.
    ///
    /// Rate first, and rate absolutely: a mode at the source's cadence always
    /// beats a closer raster at the wrong one, because the raster is scaled and
    /// the cadence is not. Among modes at the right rate, the one whose raster
    /// is nearest the source wins, progressive breaking a tie. When no mode runs
    /// at the source's rate this still returns the nearest one — the operator
    /// needs something selected in order to be told what is wrong with it —
    /// and `mismatch(mode:sourceFPS:available:)` is what says so.
    public static func preferredMode(from modes: [DeckLinkOutputMode],
                                     sourceFPS: Double?,
                                     sourceSize: CGSize? = nil) -> DeckLinkOutputMode? {
        guard !modes.isEmpty else { return nil }
        guard let sourceFPS, sourceFPS > 0 else { return modes.first }

        let exact = exactMatches(in: modes, sourceFPS: sourceFPS)
        let candidates = exact.isEmpty ? modes : exact

        func score(_ m: DeckLinkOutputMode) -> Double {
            var s = 0.0
            if exact.isEmpty {
                // Nothing runs at the right rate; rate distance dominates, so the
                // warning at least sits next to the least-wrong option.
                s += abs(m.fps - sourceFPS) * 1_000_000
            }
            if let size = sourceSize, size.width > 0, size.height > 0 {
                let dw = Double(m.width) - size.width
                let dh = Double(m.height) - size.height
                s += dw * dw + dh * dh
            }
            if m.interlaced { s += 0.5 }
            return s
        }
        return candidates.min { score($0) < score($1) }
    }

    /// "25" / "23.98" — a rate as an operator writes it, for the message that
    /// names both.
    public static func format(fps: Double) -> String {
        fps.rounded() == fps ? String(format: "%.0f", fps) : String(format: "%.2f", fps)
    }
}
