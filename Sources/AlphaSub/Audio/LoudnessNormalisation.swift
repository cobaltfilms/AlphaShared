import Foundation

// MARK: - Normalising to the norm
//
// Measuring is the easy half. The half that goes wrong in the field is
// applying the answer: a film measured at 79 Leq(m) against an 85 target needs
// +6 dB, and if it already peaks at −2 dBFS that gain clips it. A tool that
// reports the gain without saying so has handed the operator a distorted
// deliverable and a passing loudness number on the same screen.
//
// So a plan is not a number. It is the gain, what the gain does to the peak,
// and whether that is safe.

/// What normalising to a target would take, and what it would cost.
public struct NormalisationPlan: Sendable, Equatable {

    /// What the programme measures now, on `scale`.
    public let measured: Double
    /// What it is being normalised to.
    public let target: Double
    /// Gain to apply, in dB. Positive raises.
    public let gainDB: Double

    /// Highest sample peak across the measured channels now, in dBFS.
    public let currentPeakDBFS: Double
    /// Where that peak lands after `gainDB`.
    public let resultingPeakDBFS: Double

    /// True when applying `gainDB` would push a sample past full scale.
    public var clips: Bool { resultingPeakDBFS > 0 }

    /// dB by which the peak would exceed full scale; 0 when it would not.
    public var overshootDB: Double { max(0, resultingPeakDBFS) }

    /// The largest gain that does NOT clip. Below `gainDB` exactly when the
    /// plan clips, so an operator can see what they can safely take.
    public var maximumSafeGainDB: Double { -currentPeakDBFS }

    public init(measured: Double, target: Double, currentPeakDBFS: Double) {
        self.measured = measured
        self.target = target
        self.gainDB = target - measured
        self.currentPeakDBFS = currentPeakDBFS
        self.resultingPeakDBFS = currentPeakDBFS + (target - measured)
    }

    /// Linear multiplier for `gainDB`, to scale samples by.
    public var linearGain: Double { pow(10, gainDB / 20) }
}

public enum LoudnessNormalisation {

    /// Cinema Leq(m) targets that actually appear in delivery specs.
    ///
    /// These are the common ones, not a complete list, and they are ceilings
    /// argued over per territory and per chain — a distributor's own spec
    /// always wins over anything hard-coded here.
    public enum CinemaTarget {
        /// The widespread trailer ceiling (and the one most often enforced).
        public static let trailer = 82.0
        /// Typical feature ceiling where one is imposed at all.
        public static let feature = 85.0
    }

    /// Plan a move to a Leq(m) target.
    ///
    /// - Parameter peakDBFS: the loudest sample in the programme, as dBFS.
    ///   Sample peak, not true peak — normalising to a sample peak leaves a
    ///   little inter-sample headroom unaccounted for, so a spec that names a
    ///   true-peak ceiling needs that measured separately.
    public static func plan(measuredLeqM: Double,
                            target: Double,
                            peakDBFS: Double) -> NormalisationPlan {
        NormalisationPlan(measured: measuredLeqM, target: target, currentPeakDBFS: peakDBFS)
    }

    /// Plan a move to a LUFS target (R128 and streaming specs).
    public static func plan(measuredLUFS: Double,
                            targetLUFS: Double,
                            peakDBFS: Double) -> NormalisationPlan {
        NormalisationPlan(measured: measuredLUFS, target: targetLUFS, currentPeakDBFS: peakDBFS)
    }

    /// Apply `gainDB` to interleaved samples, in place.
    ///
    /// Nothing is clamped. A caller that has been told the plan clips and
    /// proceeds anyway gets the overs it asked for, in full, where a meter can
    /// still see them — silently limiting here would hide the very thing
    /// `NormalisationPlan.clips` exists to surface.
    public static func applyGain(_ gainDB: Double, to samples: inout [Float]) {
        let g = Float(pow(10, gainDB / 20))
        guard g != 1 else { return }
        for i in samples.indices { samples[i] *= g }
    }
}
