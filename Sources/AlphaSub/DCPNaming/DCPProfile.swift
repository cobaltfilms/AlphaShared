import Foundation

// MARK: - What kind of DCP are we making?
//
// Three answers a lab actually gives, and the first question worth asking:
//
//   InterOp        the pre-SMPTE schema. Still what many older projectors and
//                  some festival circuits want.
//   SMPTE 429      SMPTE ST 429-2 proper, without the Bv2.1 constraint set.
//   SMPTE Bv2.1    SMPTE plus SMPTE RDD 52:2020, which is what "Bv2.1" means
//                  in a delivery spec.
//
// WHY THIS IS NOT A THIRD CASE ON `DCPStandard`.
//
// `DCPStandard` is the *schema*: InterOp and SMPTE are genuinely different XML
// vocabularies and MXF wrappings, and roughly 180 places in this codebase
// branch on it. Bv2.1 is not a third schema — RDD 52 is a thin constraint
// profile layered on SMPTE. Adding `.smpteBv21` to `DCPStandard` would make
// every existing `standard == .smpte` test false for a Bv2.1 package, so each
// one would silently take the InterOp branch and write InterOp XML for a
// SMPTE project. That failure is quiet, it is in the written package rather
// than on screen, and it would be found by a lab rather than by us.
//
// So the profile is a separate axis, and `standard` is derived from it. Every
// existing branch stays correct by construction.

public enum DCPProfile: String, Codable, Sendable, CaseIterable {
    case interop
    /// Plain SMPTE: the ST 429 suite without RDD 52.
    ///
    /// The raw value stays `smpte422` because it is written into every saved
    /// project; renaming it would make existing documents fail to decode. Only
    /// the label the operator reads was wrong — there is no SMPTE 429 in
    /// digital cinema, the standard is ST 429-2, and the comment above this
    /// enum said so while the UI said otherwise.
    case smpte422
    case smpteBv21

    /// The underlying schema. This is what the reader and writer branch on.
    public var standard: DCPStandard {
        switch self {
        case .interop:               return .interop
        case .smpte422, .smpteBv21:  return .smpte
        }
    }

    /// Name the standards by their numbers. "SMPTE 429" is not a standard —
    /// the schema is ST 429-2 — and "Bv2.1" is the application profile that
    /// RDD 52 defines, not a SMPTE standard of its own. A validation report
    /// cites RDD 52:2020 §10.3.1, so the UI has to name the same document.
    public var displayName: String {
        switch self {
        case .interop:    return "InterOp"
        case .smpte422:   return "SMPTE ST 429-2"
        case .smpteBv21:  return "SMPTE RDD 52 (Bv2.1)"
        }
    }

    /// One line, for the picker that asks this at project start.
    public var summary: String {
        switch self {
        case .interop:
            return "Pre-SMPTE schema. Widest compatibility with older projectors."
        case .smpte422:
            return "SMPTE ST 429-2, without the RDD 52 constraint set."
        case .smpteBv21:
            return "ST 429-2 plus RDD 52:2020. What most modern delivery specs mean by Bv2.1."
        }
    }

    /// Whether composition markers are part of this profile.
    ///
    /// Only Bv2.1 authors a marker track here. RDD 52 §8.5 is what makes
    /// markers mean something — it requires FFEC and FFMC on a feature — and
    /// carrying a marker lane into InterOp, which has no marker asset at all,
    /// would offer an edit that cannot be written.
    ///
    /// (Strictly, ST 429-7 permits a marker asset in any SMPTE composition;
    /// confining it to Bv2.1 is a deliberate product decision, not a
    /// limitation of the format.)
    public var allowsMarkers: Bool { self == .smpteBv21 }

    /// Whether the Bv2.1 conformance rules are enforced rather than ignored.
    public var enforcesBv21: Bool { self == .smpteBv21 }

    /// Best guess for a package we opened rather than created.
    ///
    /// A SMPTE package is read as plain 422 unless it carries the Bv2.1
    /// ExtensionMetadata triple (RDD 52 §8.6.3). Guessing Bv2.1 would make us
    /// enforce constraints the package never claimed and fill the findings
    /// strip with violations of a spec it was never built to.
    public static func detected(standard: DCPStandard, declaresBv21: Bool) -> DCPProfile {
        switch standard {
        case .interop: return .interop
        case .smpte:   return declaresBv21 ? .smpteBv21 : .smpte422
        }
    }
}
