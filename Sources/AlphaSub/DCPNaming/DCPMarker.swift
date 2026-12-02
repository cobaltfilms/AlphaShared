import Foundation

// MARK: - Composition markers (SMPTE ST 429-7)
//
// Lives in DCPNaming rather than AlphaDCPKit because three layers need the
// same definition and none of them can see the Kit: the writer emits
// `MainMarkers`, the reader parses it back, and the Kit holds the project
// state. Two of those with private copies of the label registry is how a
// package comes back from a round-trip with markers subtly renamed.
//
// See research/07-dcp-markers-and-contentkind.md for the verified CPL XML
// structure and provenance.
//
// A marker track is expressed as a `MainMarkers` asset on a reel. Structurally
// it extends ST 429-7's `GenericAssetType`, NOT `TrackFileAssetType` — so it has
// no Hash, no KeyId and no underlying file, and therefore needs no PKL or
// ASSETMAP entry. It is pure CPL XML, like the ST 429-16 metadata asset.

/// A marker label from the ST 429-7 registry.
///
/// RDD 52 constrains only four of these (see `isRequiredForFeature` and
/// `recommendedForAllCompositions`); the rest are legal but unconstrained. The
/// validator must therefore *offer* the whole set while *enforcing* only the
/// RDD 52 rules — flagging a package for omitting FFTC or LFOI would fail
/// perfectly conformant DCPs.
public enum DCPMarkerLabel: String, Codable, Sendable, CaseIterable, Equatable {
    case ffoc = "FFOC"   // First Frame of Composition
    case lfoc = "LFOC"   // Last  Frame of Composition
    case fftc = "FFTC"   // First Frame of Title Credits
    case lftc = "LFTC"   // Last  Frame of Title Credits
    case ffoi = "FFOI"   // First Frame of Intermission
    case lfoi = "LFOI"   // Last  Frame of Intermission
    case ffec = "FFEC"   // First Frame of End Credits
    case lfec = "LFEC"   // Last  Frame of End Credits
    case ffob = "FFOB"   // First Frame of Ratings Band
    case lfob = "LFOB"   // Last  Frame of Ratings Band
    case ffmc = "FFMC"   // First Frame of Moving Credits
    case lfmc = "LFMC"   // Last  Frame of Moving Credits

    public var displayName: String {
        switch self {
        case .ffoc: return String(localized: "First Frame of Composition")
        case .lfoc: return String(localized: "Last Frame of Composition")
        case .fftc: return String(localized: "First Frame of Title Credits")
        case .lftc: return String(localized: "Last Frame of Title Credits")
        case .ffoi: return String(localized: "First Frame of Intermission")
        case .lfoi: return String(localized: "Last Frame of Intermission")
        case .ffec: return String(localized: "First Frame of End Credits")
        case .lfec: return String(localized: "Last Frame of End Credits")
        case .ffob: return String(localized: "First Frame of Ratings Band")
        case .lfob: return String(localized: "Last Frame of Ratings Band")
        case .ffmc: return String(localized: "First Frame of Moving Credits")
        case .lfmc: return String(localized: "Last Frame of Moving Credits")
        }
    }

    /// Marks the first frame of its span rather than the last.
    public var isFirstFrame: Bool {
        rawValue.hasPrefix("FF")
    }

    /// The matching open/close label, where the registry defines a pair.
    public var counterpart: DCPMarkerLabel? {
        switch self {
        case .ffoc: return .lfoc;  case .lfoc: return .ffoc
        case .fftc: return .lftc;  case .lftc: return .fftc
        case .ffoi: return .lfoi;  case .lfoi: return .ffoi
        case .ffec: return .lfec;  case .lfec: return .ffec
        case .ffob: return .lfob;  case .lfob: return .ffob
        case .ffmc: return .lfmc;  case .lfmc: return .ffmc
        }
    }

    /// RDD 52 §8.5: both **shall** be present when `ContentKind == "feature"`.
    public static let requiredForFeature: [DCPMarkerLabel] = [.ffec, .ffmc]

    /// RDD 52 §8.5: **should** be present on every CPL. `FFOC` should be 1 and
    /// `LFOC` should be the last reel's `Duration` − 1.
    public static let recommendedForAllCompositions: [DCPMarkerLabel] = [.ffoc, .lfoc]
}

/// One marker: a label at an offset, optionally annotated.
///
/// `offsetEditUnits` is **reel-relative**, in that reel's edit units. Note this
/// is a structural inference rather than a quotable rule — the XSD constrains
/// `Offset` only to a non-negative integer, and ClairMeta parses markers without
/// interpreting them. It follows from each reel carrying its own `MainMarkers`
/// asset with its own EditRate/EntryPoint/Duration, and matches how this
/// codebase already models reel-local time. **Confirm against a known-good
/// third-party package before shipping.**
public struct DCPMarker: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var label: DCPMarkerLabel
    public var offsetEditUnits: Int
    public var annotation: String?

    public init(id: UUID = UUID(),
                label: DCPMarkerLabel,
                offsetEditUnits: Int,
                annotation: String? = nil) {
        self.id = id
        self.label = label
        self.offsetEditUnits = offsetEditUnits
        self.annotation = annotation
    }
}

/// The `MainMarkers` asset for one reel of one composition.
public struct DCPMarkerSet: Codable, Sendable, Equatable {
    public var compositionID: UUID
    public var reelIndex: Int
    public var markers: [DCPMarker]
    /// Optional CPL `AnnotationText` for the marker asset itself.
    public var annotation: String?

    public init(compositionID: UUID,
                reelIndex: Int,
                markers: [DCPMarker] = [],
                annotation: String? = nil) {
        self.compositionID = compositionID
        self.reelIndex = reelIndex
        self.markers = markers
        self.annotation = annotation
    }

    /// Markers in playback order. The CPL does not require sorting, but emitting
    /// them ordered makes packages diffable against reference output — which is
    /// how DCP problems actually get diagnosed.
    public var ordered: [DCPMarker] {
        markers.sorted {
            $0.offsetEditUnits == $1.offsetEditUnits
                ? $0.label.rawValue < $1.label.rawValue
                : $0.offsetEditUnits < $1.offsetEditUnits
        }
    }

    public func first(_ label: DCPMarkerLabel) -> DCPMarker? {
        markers.first { $0.label == label }
    }
}
