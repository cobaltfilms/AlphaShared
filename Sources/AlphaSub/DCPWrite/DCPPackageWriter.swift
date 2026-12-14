import Foundation
import CryptoKit
import AlphaSubCore
import AlphaSubDCPRead
import AlphaSubDCPNaming
import AlphaSubFormats

// MARK: - InterOp DCP package writer
//
// Assembles a complete InterOp DCP folder: per-reel subtitle XML (via the
// existing DCPInterOpExporter, fonts subsetted to the 640 KB cap) plus the
// four metadata documents — CPL, PKL (base64-SHA-1 hashes), ASSETMAP and
// VOLINDEX. XML is generated as deterministic ordered strings: the schemas
// are sequence-ordered and servers reject reordered elements.
//
// Two shapes:
//  • OV  — subtitle-only composition (no picture/sound entries).
//  • VF  — references the imported OV's picture/sound assets by UUID in the
//          CPL; only the new subtitle assets ship in ASSETMAP/PKL.
//
// SMPTE packages need MXF-wrapped subtitles (asdcplib) — phase 5.

public enum DCPPackageWriter {

    public struct ReelSubtitles {
        /// Reel-local subtitle track (times rebased to reel start), which is
        /// also how it ships: a timed-text document — SMPTE or InterOp — is
        /// timed on its own reel, so no composition offset is ever added.
        /// Ignored when `passthroughMXF` is set or `isAbsent` is true.
        public var track: Track
        /// Cue count warnings from reel splitting (crossing-boundary splits).
        public var warnings: [String]
        /// The font to embed with THIS track, when it has one of its own.
        ///
        /// A package with two languages needs two fonts: the request's single
        /// `fontData` was written into every subtitle asset, so a Dutch reel
        /// shipped carrying the English delivery's subset and a projector had
        /// no glyph for ë, ï, ç or Ë. Nil falls back to the request's font.
        public var fontData: Data?
        /// When set, this reel's subtitle is an existing SMPTE subtitle MXF on
        /// disk, REWRAPPED into a fresh container at export (new asset
        /// identity, UTC IssueDate, reel-correct ReelNumber; the document and
        /// its fonts travel untouched) rather than generated from `track`.
        /// A verbatim copy under the source's own identity remains as the
        /// fallback when the file cannot be unwrapped.
        public var passthroughMXF: URL?
        /// The referenced MXF's internal asset UUID (from asdcp-info). Only
        /// the verbatim fallback needs it: the CPL `<Id>` must match the
        /// shipped file, and a mismatch fails QC.
        public var passthroughAssetUUID: UUID?
        /// The referenced MXF's duration in edit units.
        public var passthroughDuration: Int?
        /// True for a reel that carries no subtitle at all — the CPL emits its
        /// picture/sound but no MainSubtitle. (Distinct from an *empty* subtitle,
        /// which is a real zero-cue asset generated from an empty `track`.)
        public var isAbsent: Bool

        public init(track: Track, warnings: [String] = [], fontData: Data? = nil) {
            self.track = track
            self.warnings = warnings
            self.fontData = fontData
            self.passthroughMXF = nil
            self.passthroughAssetUUID = nil
            self.passthroughDuration = nil
            self.isAbsent = false
        }

        /// A reel with no subtitle asset.
        public static func absent() -> ReelSubtitles {
            var r = ReelSubtitles(track: Track(name: "", language: .init("")))
            r.isAbsent = true
            return r
        }

        /// A reel whose subtitle is an existing MXF, rewrapped at export.
        public static func passthrough(mxf: URL, assetUUID: UUID?, duration: Int,
                                       language: String? = nil) -> ReelSubtitles {
            var r = ReelSubtitles(track: Track(name: "",
                                               language: .init(language ?? "")))
            r.passthroughMXF = mxf
            r.passthroughAssetUUID = assetUUID
            r.passthroughDuration = duration
            return r
        }
    }

    /// How the source DCP's picture/sound travel in the new package.
    public enum MediaMode: String, Sendable {
        /// CPL references the OV assets by UUID; MXFs stay in the OV (VF).
        case reference
        /// Bit-exact copy of the source MXFs into this package (APFS clones
        /// the bytes instantly on the same volume; hashes reused from the
        /// source PKL). Produces a self-contained OV.
        case copy
        /// Re-wrap the essence into fresh MXF containers with new UUIDs
        /// (byte-identical frames, new metadata) — the classic "new package
        /// identity" delivery. Slower: every frame is read and rewritten.
        case rewrap
    }

    /// SMPTE ST 429-16 CPL metadata (the CompositionMetadataAsset). Optional;
    /// present clears EasyDCP's "Composition doesn't contain metadata"
    /// warning and populates the metadata inspector. Fields left nil are
    /// omitted from the XML.
    public struct CompositionMetadata: Sendable {
        public var fullContentTitle: String
        public var releaseTerritory: String?      // ISDCF territory, e.g. "BE"
        public var versionNumber: Int
        public var versionStatus: String          // final | temp | pre
        public var chain: String?                 // e.g. "theatre"
        public var distributor: String?
        public var facility: String?
        public var luminanceFootLamberts: Double  // theatrical reference = 14
        public var mainSoundConfig: String?       // "51/L,R,C,LFE,Ls,Rs"
        /// MainSoundSampleRate, in Hz. nil writes 48000 — what a DCP sound
        /// track file is. It used to be written as 48000 whatever the
        /// composition stated, so a 96 kHz package came back out of a re-export
        /// or an in-place update declaring the wrong rate.
        public var mainSoundSampleRateHz: Int?
        /// Languages for MainSubtitleLanguageList beyond the subtitle track's
        /// own, which always comes first (ST 429-16 §5.4.2.14: the first item
        /// is the main subtitle language). A bilingual print lists two.
        public var additionalSubtitleLanguages: [String] = []
        /// MainPictureStoredArea — the coded raster.
        public var pictureWidth: Int?
        public var pictureHeight: Int?
        /// MainPictureActiveArea — the rectangle a projector maps.
        ///
        /// Separate from the stored area because they are separate elements
        /// and a package may legitimately state a smaller active window inside
        /// a larger raster. They used to be one pair, written into both
        /// elements: a source declaring 2048×858 stored and 1998×858 active
        /// came back out claiming its active area was the full raster, and the
        /// value an imported CPL stated was silently replaced by re-export.
        /// nil falls back to the stored area, which is what a DCI master
        /// normally declares and what every package we wrote before this said.
        public var activePictureWidth: Int?
        public var activePictureHeight: Int?

        public init(fullContentTitle: String,
                    releaseTerritory: String? = nil,
                    versionNumber: Int = 1,
                    versionStatus: String = "final",
                    chain: String? = "theatre",
                    distributor: String? = nil,
                    facility: String? = nil,
                    luminanceFootLamberts: Double = 14,
                    mainSoundConfig: String? = nil,
                    pictureWidth: Int? = nil,
                    pictureHeight: Int? = nil,
                    activePictureWidth: Int? = nil,
                    activePictureHeight: Int? = nil,
                    mainSoundSampleRateHz: Int? = nil) {
            self.mainSoundSampleRateHz = mainSoundSampleRateHz
            self.fullContentTitle = fullContentTitle
            self.releaseTerritory = releaseTerritory
            self.versionNumber = versionNumber
            self.versionStatus = versionStatus
            self.chain = chain
            self.distributor = distributor
            self.facility = facility
            self.luminanceFootLamberts = luminanceFootLamberts
            self.mainSoundConfig = mainSoundConfig
            self.pictureWidth = pictureWidth
            self.pictureHeight = pictureHeight
            self.activePictureWidth = activePictureWidth
            self.activePictureHeight = activePictureHeight
        }

        /// ST 429-16 `ReleaseTerritory` for an ISDCF naming territory field.
        ///
        /// ISDCF writes "INT" for an international release; ST 429-16 wants a
        /// territory, and RFC 5646 spells "the world" as the UN M.49 region
        /// code 001 — which is what an easyDCP-authored package that passes
        /// validation carries. Mapping INT to nil (what we did) omitted the
        /// element entirely and drew the 429-16 "shall be … but is not set"
        /// recommendation on every international delivery.
        ///
        /// The same registry table as `cplReleaseTerritory(isdcfName:)`, so
        /// whatever reaches the CPL through the writer is the CPL spelling:
        /// `UK` → `GB` as well as `INT` → `001`. Before 2026-12 only INT was
        /// mapped, and `UK`, `NAM`, `LAS`, `ANT`, `CS`, `CUW` passed through —
        /// none of them a valid RFC 5646 region, so the only outputs that
        /// change are ones no validator accepted. Everything else (a CPL tag
        /// such as `GB` or `001`, free text) passes through as written.
        public static func releaseTerritory(isdcf territory: String?) -> String? {
            cplReleaseTerritory(isdcfName: territory)
        }

        /// The ISDCF territory registry's pairs whose two spellings differ —
        /// `ISDCFNameBuilder.territoryPairs`, the one copy of the table.
        public static var isdcfTerritoryPairs: [(name: String, cpl: String)] {
            ISDCFNameBuilder.territoryPairs
        }

        /// CPL `ReleaseTerritory` for the territory code of a DCNC name:
        /// `INT` → `001`, `UK` → `GB` (and the other registry pairs in
        /// `isdcfTerritoryPairs`); any other code is returned as written.
        /// Case-insensitive on input; nil for nil, empty or blank.
        public static func cplReleaseTerritory(isdcfName territory: String?) -> String? {
            let trimmed = territory?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !trimmed.isEmpty else { return nil }
            let key = trimmed.uppercased()
            return isdcfTerritoryPairs.first { $0.name == key }?.cpl ?? trimmed
        }

        /// The DCNC name's territory code for a CPL `ReleaseTerritory`: `001`
        /// → `INT`, `GB` → `UK` (and the other registry pairs); any other tag
        /// is returned as written. Case-insensitive on input; nil for nil,
        /// empty or blank. The inverse of `cplReleaseTerritory(isdcfName:)`.
        public static func isdcfNameTerritory(cplReleaseTerritory territory: String?) -> String? {
            let trimmed = territory?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !trimmed.isEmpty else { return nil }
            let key = trimmed.uppercased()
            return isdcfTerritoryPairs.first { $0.cpl == key }?.name ?? trimmed
        }

        /// SMPTE MCA-style config string for a channel count.
        /// Both directions live in `DCPSoundConfiguration`, in the read
        /// layer, so the writer that states this element and the validator
        /// that checks it against the essence cannot derive it differently.
        public static func soundConfig(channels: Int) -> String? {
            DCPSoundConfiguration.string(channels: channels)
        }

        /// How many channels a `MainSoundConfiguration` describes.
        public static func channelCount(soundConfig: String?) -> Int? {
            DCPSoundConfiguration.channelCount(soundConfig)
        }
    }

    /// One subtitle version going into the package: its per-reel tracks and
    /// the ISDCF/CPL name of the composition carrying it. A package can hold
    /// several versions (FR, NL…) — one CPL each, sharing media and ASSETMAP.
    public struct SubtitleVersion {
        public var cplName: String
        public var reels: [ReelSubtitles]
        /// A picture+sound-only CPL (no subtitle asset), e.g. the "XX"
        /// no-subtitles version alongside the subtitled ones. Requires a
        /// source composition to supply the picture/sound; `reels` is ignored.
        public var isSubtitleFree: Bool
        /// What this CPL states about itself, when it differs from the
        /// request's. ContentKind, ContentVersion, the RatingList and the
        /// ST 429-16 metadata asset all belong to ONE composition playlist; a
        /// package of several used to stamp the first one's on all of them.
        /// nil falls back to the request's value.
        public var contentKind: String?
        public var contentVersionLabel: String?
        public var metadata: CompositionMetadata?
        public var ratings: [ContentRating]?
        public init(cplName: String, reels: [ReelSubtitles], isSubtitleFree: Bool = false) {
            self.cplName = cplName
            self.reels = reels
            self.isSubtitleFree = isSubtitleFree
        }
    }

    /// One `<Rating>` of the CPL's RatingList (ST 429-7): the agency's URI and
    /// the rating it gave.
    public struct ContentRating: Sendable, Equatable {
        public var agency: String
        public var rating: String
        public init(agency: String, rating: String) {
            self.agency = agency
            self.rating = rating
        }
    }

    public struct Request {
        public var packageName: String            // package folder name
        public var contentKind: String
        public var issuer: String
        /// Authoring standard: InterOp (bare XML subs) or SMPTE (MXF-wrapped).
        public var standard: DCPStandard
        /// Imported OV to reference or copy. nil ⇒ subtitle-only OV.
        public var sourceComposition: DCPComposition?
        public var mediaMode: MediaMode
        /// One CPL per version; all share media/ASSETMAP/PKL.
        public var versions: [SubtitleVersion]
        public var fontData: Data?
        public var frameRate: FrameRate
        /// Generate a silent 429-3 sound MXF per reel (channel count, e.g.
        /// 6 = 5.1) when the composition has no source sound.
        public var silentAudioChannels: Int?

        /// Routed WAV sources to write as the composition's sound, one entry
        /// per container channel in container order.
        ///
        /// Takes precedence over `silentAudioChannels`: a project that names
        /// real sources asked for those sources, and shipping silence under a
        /// CPL that describes the routing is the CPL-versus-essence mismatch
        /// this writer exists to avoid. Slots with no source are still silent —
        /// that is what RDD 52 §10.3.1 asks of the ones the mix does not use.
        ///
        /// The reels of a composition are consecutive spans of one continuous
        /// mix, so each reel's MXF is written from the cumulative sample
        /// offset of the reels before it.
        public var routedAudio: [SMPTEMXFWriter.RoutedChannel]?
        /// SMPTE 429-16 CPL metadata (ignored for InterOp).
        public var metadata: CompositionMetadata?
        /// When set, every CPL and PKL is XML-dsig signed with this chain.
        public var signer: DCPSigner?
        /// Encrypt the essence AlphaSub generates (SMPTE only) with AES-128
        /// (429-6). Implies signing. Content keys are returned in Result for
        /// KDM generation.
        public var encrypt: Bool

        /// Content keys of the SOURCE package, keyed by CPL KeyId, as 32-hex
        /// strings — what an already-encrypted OV needs before its essence can
        /// be rewrapped.
        ///
        /// Rewrapping reads every frame, and an encrypted track file read with
        /// no key yields the ciphertext triplet rather than the essence. The
        /// symptom was "MXF writing failed: ReadFrame: The given buffer is too
        /// small" on the first encrypted asset — most visibly on a package
        /// where one reel had been replaced with plaintext essence and the rest
        /// had not, so part of the rewrap succeeded first.
        ///
        /// Empty is correct for a plaintext source; an encrypted one without
        /// its keys is refused by name rather than half-written.
        public var sourceContentKeys: [UUID: String] = [:]

        /// The CPL's RatingList. It was written empty whatever the project
        /// held, so the ratings typed into the metadata editor reached no
        /// package — and updating a delivered one in place erased those it had.
        public var ratings: [ContentRating] = []

        /// ContentVersion/Id to write, verbatim (`urn:uuid:…`). nil mints one.
        /// Set when a CPL is rewritten in place: the content has not changed
        /// version, and a new Id told every TMS that it had.
        public var contentVersionID: String?

        /// The CompositionMetadataAsset's Id (ST 429-16) to write, verbatim
        /// (`urn:uuid:…`). nil mints one. Set, like `contentVersionID`, when a
        /// CPL is rewritten in place: the asset is the one the package already
        /// had, and a fresh Id on every update said it was another.
        public var compositionMetadataAssetID: String?

        /// Asked between steps, per frame of a rewrap and per chunk of a hash.
        /// When it answers true the write stops with `CancellationError`.
        ///
        /// Without it a cancelled export could only be DISOWNED: the writer
        /// ran to the end, the package landed on the drive, and the progress
        /// bar kept filling for an export the operator had already stopped.
        public var isCancelled: (@Sendable () -> Bool)?

        /// Width of the sound container to write, when it must differ from
        /// the source's. RDD 52 §10.3.1 Table 3 fixes a Bv2.1 sound track file
        /// at 16 channels with the unused slots silent, so a 5.1 source is
        /// re-laid rather than copied. Nil keeps the source's own width.
        public var soundChannelContainer: Int?

        /// ST 377-4 MCA configuration for the sound essence we write, e.g.
        /// "51(L,R,C,LFE,Ls,Rs),HI". Derived from the project's audio routing,
        /// never hand-written.
        ///
        /// Nil means "write sound exactly as earlier versions did": no MCA
        /// labels and no Configuration 4 claim. The two travel together —
        /// RDD 52 §10.3.1 asks for Configuration 4, which *means* the layout
        /// is described by MCA labels, so claiming it without them is what
        /// made easyDCP report "MCA Framework Labeling is required".
        public var mcaConfig: String?

        /// The ST 429-2 channel assignment the sound track file should declare
        /// when it is not being MCA-labelled.
        ///
        /// Nil means "keep what the source declared, and fall back to what the
        /// channel count implies". That fallback exists because a DCP sound
        /// track file may not be unlabelled at all: the rewrap used to blank
        /// the assignment whenever `mcaConfig` was nil, so every non-Bv2.1
        /// package built from a Resolve source shipped a file easyDCP rejects
        /// with "Audio Channel Format (Not Labeled) not supported by
        /// specification".
        ///
        /// Set it explicitly when the layout is known and the count is
        /// ambiguous — eight channels are 7.1 DS or 7.1 SDDS, and only the
        /// operator knows which.
        public var soundChannelConfig: DCPChannelAssignmentConfig?

        /// A font that covers everything, used only when the chosen font cannot
        /// draw a track's text.
        ///
        /// A package whose subtitles are blank on screen is worse than one in
        /// the wrong typeface, and easyDCP fails the first outright. Nil keeps
        /// the old behaviour: write the chosen font and warn.
        public var fallbackFontData: Data?

        /// Where the encrypted export leaves its key file. Beside the package
        /// by default, which is what every version so far did.
        public var keyDestinations = DCPKeyBundle.DigestDestinations.default

        /// Told, before any essence is written, which chosen key destinations
        /// failed the check while another passed — the export goes on, since
        /// the keys still have somewhere to go, but an operator who wanted a
        /// copy there can stop it now (`isCancelled` is asked right after)
        /// rather than learn it hours later. The same failures are in the
        /// result's warnings. Not called when every destination passed, nor
        /// when none did (that throws).
        public var keyDestinationProblems: (@Sendable ([DCPKeyBundle.KeyFileReport.Failure]) -> Void)?

        /// CPL `ContentVersion/LabelText`, when the composition names one.
        ///
        /// Nil writes the CPL's own name, which is what every package this
        /// wrote before carried. The field exists because a CPL may state a
        /// version label distinct from its title — easyDCP writes
        /// "<title> <issue date>" — and because an imported package's label
        /// should survive a re-export instead of being quietly replaced.
        ///
        /// `AnnotationText` is deliberately NOT here: ST 429-7 leaves it free
        /// text, but ClairMeta fails a CPL whose AnnotationText differs from
        /// its ContentTitleText and easyDCP writes them identical, so it is
        /// derived rather than offered.
        public var contentVersionLabel: String?

        /// The constraint profile. `DCPStandard` only distinguishes InterOp
        /// from SMPTE; Bv2.1 is a profile layered on SMPTE, and it is what
        /// decides whether the RDD 52 §8.6.3 declaration is written.
        ///
        /// Optional so every existing caller keeps producing exactly what it
        /// produced before — a package only claims Bv2.1 when someone says so.
        public var profile: DCPProfile?

        /// Composition markers, one set per reel, indexed by reel position.
        ///
        /// Absent reels simply get no `MainMarkers` asset, which is legal —
        /// the element is `minOccurs="0"`. Markers are written only for SMPTE:
        /// InterOp's CPL schema defines its own marker scope URI and no
        /// InterOp package we have ever shipped carried markers, so emitting
        /// them there would be inventing a delivery rather than producing one.
        public var markers: [Int: DCPMarkerSet] = [:]

        /// Layout choices the export dialog collected for this run.
        ///
        /// Everything here is optional and defaults to "leave it alone": a
        /// field the dialog did not set keeps whatever the track's own
        /// `dcp_*` metadata says, which is what every package written before
        /// this existed relied on. That is deliberate — the exporters read
        /// metadata verbatim, and silently substituting a UI default for an
        /// absent key changes the emitted XML (see `DCPSubtitleStyle`'s
        /// header and the byte-identity gate).
        public var subtitleLayout = SubtitleLayout()

        /// Per-export subtitle layout: the DLP Layout block of the export
        /// dialog, carried to the writer without giving it a view dependency.
        public struct SubtitleLayout: Equatable, Sendable {
            /// Vertical position as a percentage, in the exporter's own
            /// convention. The dialog shows it measured up from the bottom
            /// (matching how a DLP XML reads) and converts at its boundary.
            public var vPosition: Double?
            public var lineHeight: Double?
            /// Extra exporter options — `dcp_text_direction`,
            /// `dcp_bilingual_lang`, the schema year. Kept as strings because
            /// that is `ExportOptions.extra`'s contract.
            public var extra: [String: String]

            public init(vPosition: Double? = nil,
                        lineHeight: Double? = nil,
                        extra: [String: String] = [:]) {
                self.vPosition = vPosition
                self.lineHeight = lineHeight
                self.extra = extra
            }

            /// Fold into an exporter's options. Applied *before* the writer
            /// sets the asset identifiers, so a stray UI key can never
            /// overwrite the resource id, font URN or reel number — those are
            /// structural, and a package whose XML disagrees with its CPL is
            /// unplayable rather than merely mislaid.
            func apply(to options: inout ExportOptions) {
                if let vPosition { options.vPosition = vPosition }
                if let lineHeight { options.lineHeight = lineHeight }
                for (key, value) in extra { options.extra[key] = value }
            }
        }

        public init(packageName: String, contentKind: String = "feature",
                    issuer: String = "AlphaSub",
                    standard: DCPStandard = .interop,
                    sourceComposition: DCPComposition? = nil,
                    mediaMode: MediaMode = .reference,
                    versions: [SubtitleVersion], fontData: Data? = nil,
                    frameRate: FrameRate,
                    silentAudioChannels: Int? = nil,
                    metadata: CompositionMetadata? = nil,
                    signer: DCPSigner? = nil,
                    encrypt: Bool = false) {
            self.packageName = packageName
            self.contentKind = contentKind
            self.issuer = issuer
            self.standard = standard
            self.sourceComposition = sourceComposition
            self.mediaMode = mediaMode
            self.versions = versions
            self.fontData = fontData
            self.frameRate = frameRate
            self.silentAudioChannels = silentAudioChannels
            self.metadata = metadata
            self.signer = signer
            self.encrypt = encrypt
        }

        /// Single-version convenience (the common case).
        public init(packageName: String, contentKind: String = "feature",
                    issuer: String = "AlphaSub",
                    sourceComposition: DCPComposition? = nil,
                    mediaMode: MediaMode = .reference,
                    reels: [ReelSubtitles], fontData: Data? = nil,
                    frameRate: FrameRate) {
            self.init(packageName: packageName, contentKind: contentKind,
                      issuer: issuer, sourceComposition: sourceComposition,
                      mediaMode: mediaMode,
                      versions: [SubtitleVersion(cplName: packageName, reels: reels)],
                      fontData: fontData, frameRate: frameRate)
        }
    }

    public struct Result {
        public var packageURL: URL
        public var warnings: [String]
        /// (KeyId, hex key) for every encrypted asset — feeds KDM generation.
        public var contentKeys: [(keyID: UUID, keyHex: String)]
        /// Where an encrypted export's key file went: `savedTo` lists the
        /// destinations holding the keys, `failures` the chosen ones that did
        /// not take them. nil when nothing was encrypted. A description only:
        /// nothing reached from a finished export can take its keys away.
        public let keyFileReport: DCPKeyBundle.KeyFileReport?

        public init(packageURL: URL, warnings: [String],
                    contentKeys: [(keyID: UUID, keyHex: String)] = [],
                    keyFileReport: DCPKeyBundle.KeyFileReport? = nil) {
            self.packageURL = packageURL
            self.warnings = warnings
            self.contentKeys = contentKeys
            self.keyFileReport = keyFileReport
        }
    }

    public enum WriteError: LocalizedError {
        case noReels
        case reelCountMismatch
        case encryptionRequiresRewrap
        /// A routed source did not reach the writer. Silence is what a missing
        /// source would otherwise become, so this fails the export instead.
        case routedSourceUnprepared(String)
        /// An encrypted source asset reached the rewrap without its content
        /// key. Reported by reel and kind, because the fault is almost always
        /// one asset of a package the operator believes is fully open.
        case sourceKeyMissing(reel: Int, kind: String)

        /// A loaded content key the package needs is not a key (not 32
        /// hexadecimal digits). The value is never part of the message.
        case sourceKeyMalformed(reel: Int, kind: String)

        public var errorDescription: String? {
            switch self {
            case .sourceKeyMalformed(let reel, let kind):
                let reelText = "\(reel)"
                return String(localized: "The content key loaded for reel \(reelText)'s \(kind) is not a valid key (32 hexadecimal digits), so the package's key file could not carry it. Load the Original Version's keys again (or its KDM) and export again. Nothing was written.")
            case .noReels:
                return String(localized: "Nothing to write — the composition has no reels.")
            case .reelCountMismatch:
                return String(localized: "The subtitle reels don't match the source DCP's reel count.")
            case .encryptionRequiresRewrap:
                return String(localized: "An encrypted DCP must rewrap its media: copied or referenced MXFs stay bit-identical to the source and cannot be encrypted. Choose Original Version with Rewrap MXF.")
            case .routedSourceUnprepared(let name):
                return String(localized: "The routed audio source “\(name)” was not prepared for writing, so the package would have shipped silence in its place.")
            case .sourceKeyMissing(let reel, let kind):
                // The reel number as a STRING: an Int interpolation becomes
                // %lld in the catalog key, and a key authored as %@ would never
                // match — the sentence would ship English in every language.
                let reelText = "\(reel)"
                return String(localized: "Reel \(reelText)'s \(kind) is encrypted and its content key isn't loaded, so it can't be rewrapped. Open the package with its keys (or its KDM) first, or export with Copy / Reference media instead.")
            }
        }
    }

    /// Metadata namespaces + file naming per standard.
    struct StandardProfile {
        let nsCPL: String
        let nsPKL: String
        let nsAM: String
        let nsVL: String
        let assetMapName: String
        let volIndexName: String
        let subtitleMIME: String
        let cplMIME: String

        static let interop = StandardProfile(
            nsCPL: "http://www.digicine.com/PROTO-ASDCP-CPL-20040511#",
            nsPKL: "http://www.digicine.com/PROTO-ASDCP-PKL-20040311#",
            nsAM: "http://www.digicine.com/PROTO-ASDCP-AM-20040311#",
            nsVL: "http://www.digicine.com/PROTO-ASDCP-VL-20040311#",
            assetMapName: "ASSETMAP",
            volIndexName: "VOLINDEX",
            subtitleMIME: "text/xml;asdcpKind=Subtitle",
            cplMIME: "text/xml;asdcpKind=CPL")

        static let smpte = StandardProfile(
            nsCPL: "http://www.smpte-ra.org/schemas/429-7/2006/CPL",
            nsPKL: "http://www.smpte-ra.org/schemas/429-8/2007/PKL",
            nsAM: "http://www.smpte-ra.org/schemas/429-9/2007/AM",
            nsVL: "http://www.smpte-ra.org/schemas/429-9/2007/AM",
            assetMapName: "ASSETMAP.xml",
            volIndexName: "VOLINDEX.xml",
            subtitleMIME: "application/mxf",
            cplMIME: "text/xml")

        static func profile(for standard: DCPStandard) -> StandardProfile {
            standard == .interop ? .interop : .smpte
        }
    }

    /// A file shipping in the package: small documents carry their bytes;
    /// multi-GB MXFs reference their source path (cloned into place, hash
    /// reused from the source PKL or streamed once).
    struct PackagedFile {
        var uuid: UUID
        var filename: String
        var data: Data?
        var sourceURL: URL?
        var knownHash: String?
        var mimeType: String
        var annotation: String

        var size: Int {
            if let data { return data.count }
            if let sourceURL,
               let s = try? FileManager.default.attributesOfItem(atPath: sourceURL.path)[.size] as? Int {
                return s
            }
            return 0
        }

        func hashB64() throws -> String {
            if let knownHash { return knownHash }
            if let data { return Data(Insecure.SHA1.hash(data: data)).base64EncodedString() }
            guard let sourceURL else { return "" }
            // Streaming SHA-1 for large MXFs without a source-PKL hash.
            let handle = try FileHandle(forReadingFrom: sourceURL)
            defer { try? handle.close() }
            var hasher = Insecure.SHA1()
            while let chunk = try autoreleasepool(invoking: {
                try handle.read(upToCount: 8 * 1024 * 1024)
            }), !chunk.isEmpty {
                try DCPPackageWriter.throwIfCancelled()
                hasher.update(data: chunk)
            }
            return Data(hasher.finalize()).base64EncodedString()
        }
    }

    // MARK: Entry

    // MARK: Cancellation
    //
    // The hashing helpers are static and far from the request, and they run on
    // the thread `write` was called on — so the request's question is parked
    // in that thread's dictionary for the length of the call rather than
    // threaded through every signature between here and a SHA-1 loop.

    private static let cancellationKey = "be.cobaltfilms.alphasub.DCPPackageWriter.isCancelled"

    private final class CancellationBox {
        let isCancelled: @Sendable () -> Bool
        init(_ isCancelled: @escaping @Sendable () -> Bool) { self.isCancelled = isCancelled }
    }

    /// Throws `CancellationError` when the write running on this thread has
    /// been cancelled. A no-op outside `write`, and for a request that cannot
    /// be cancelled.
    static func throwIfCancelled() throws {
        if let box = Thread.current.threadDictionary[cancellationKey] as? CancellationBox,
           box.isCancelled() {
            throw CancellationError()
        }
    }

    public static func write(_ request: Request, into directory: URL,
                             progress: ((String, Double) -> Void)? = nil) throws -> Result {
        let dictionary = Thread.current.threadDictionary
        let previous = dictionary[cancellationKey]
        dictionary[cancellationKey] = request.isCancelled.map(CancellationBox.init)
        defer { dictionary[cancellationKey] = previous }
        try throwIfCancelled()
        return try performWrite(request, into: directory, progress: progress)
    }

    private static func performWrite(_ request: Request, into directory: URL,
                                     progress: ((String, Double) -> Void)? = nil) throws -> Result {
        // At least one subtitle-carrying version is required.
        guard request.versions.contains(where: { !$0.isSubtitleFree && !$0.reels.isEmpty }) else {
            throw WriteError.noReels
        }
        if let src = request.sourceComposition {
            // Subtitle-free versions derive their reels from the source, so
            // they are exempt from the per-version reel-count check.
            for version in request.versions
            where !version.isSubtitleFree && src.reels.count != version.reels.count {
                throw WriteError.reelCountMismatch
            }
            // Encryption covers the essence THIS PACKAGE WRITES.
            //
            // Copy mode ships the source picture and sound inside the package,
            // byte for byte: calling the result encrypted would be a lie about
            // the essence an operator can read straight off the drive. That is
            // still refused.
            //
            // A Version File writes no media at all — its picture and sound
            // live in the OV it references — so what it can encrypt is exactly
            // what it authors: its subtitle track files, and any sound it
            // generates. Refusing that (the old `!= .rewrap` test) made an
            // encrypted subtitle VF impossible to produce, which is an ordinary
            // delivery. The referenced assets keep whatever state the OV gave
            // them, and `warnAboutReferencedEssence` says so.
            if request.encrypt && request.mediaMode == .copy {
                throw WriteError.encryptionRequiresRewrap
            }
        }

        let packageURL = directory.appendingPathComponent(request.packageName, isDirectory: true)
        let packageFolderExisted = FileManager.default.fileExists(atPath: packageURL.path)
        try FileManager.default.createDirectory(at: packageURL, withIntermediateDirectories: true)
        // Encryption is SMPTE-only and requires a signer (unsigned encrypted
        // DCPs are rejected). Silently no-op for InterOp.
        let encrypting = request.encrypt && request.standard == .smpte

        // Before any essence: the keys this export will make must have
        // somewhere to go, and the keys it inherits must be keys. Either
        // failing after hours of encoding would leave an encrypted package
        // no one can unlock.
        var keyDestinationFailures: [DCPKeyBundle.KeyFileReport.Failure] = []
        if encrypting {
            do {
                try Self.checkSourceKeys(request)
                keyDestinationFailures = try DCPKeyBundle.checkDestinations(
                    besides: packageURL, destinations: request.keyDestinations)
                if !keyDestinationFailures.isEmpty, let tell = request.keyDestinationProblems {
                    tell(keyDestinationFailures)
                    try throwIfCancelled()
                }
            } catch {
                if !packageFolderExisted,
                   (try? FileManager.default.contentsOfDirectory(atPath: packageURL.path))?.isEmpty == true {
                    try? FileManager.default.removeItem(at: packageURL)
                }
                if case DCPKeyBundle.KeyFileError.notSaved(let reasons, _) = error,
                   !packageFolderExisted, FileManager.default.fileExists(atPath: packageURL.path) {
                    // The empty folder could not be removed: say so.
                    throw DCPKeyBundle.KeyFileError.notSaved(reasons: reasons,
                                                             left: .unfinishedPackage(packageURL))
                }
                throw error
            }
        }

        var warnings = request.versions.flatMap { $0.reels.flatMap(\.warnings) }
        // A cue running past the end of its reel is an error at QC, and the
        // writer is the one place every export path passes through — the
        // planner reports it BEFORE the write (which is where it is useful),
        // this is the net under the paths that build their own Request.
        warnings += subtitleOverruns(in: request).map(\.message)
        var files: [PackagedFile] = []
        var seenFontFilenames = Set<String>()
        var contentKeys: [(keyID: UUID, keyHex: String)] = []

        // Temp workspace for SMPTE MXF wrapping.
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-dcpwrite-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let profile = StandardProfile.profile(for: request.standard)

        // 1. Per-version, per-reel subtitle assets. InterOp ships the bare
        //    CineCanvas XML + font files; SMPTE wraps the 428-7 XML and the
        //    font inside a 429-5 MXF via the asdcplib bridge.
        var versionSubtitleRefs: [[DCPAssetRef?]] = []
        var encryptedKeyByAsset: [UUID: UUID] = [:]   // asset uuid → keyID
        // 430-1 key type per keyID: MDIK image / MDAK audio / MDSK subtitle.
        var keyTypeByKeyID: [UUID: String] = [:]
        var hashByAsset: [UUID: String] = [:]         // asset uuid → SHA-1 b64
        for (versionIndex, version) in request.versions.enumerated() {
            // A subtitle-free ("XX") CPL: no subtitle assets, one nil slot per
            // source reel so the CPL still emits its picture/sound reels.
            if version.isSubtitleFree {
                // Its picture/sound come from the (rewrapped, possibly
                // encrypted) source media — nothing to generate here.
                let count = request.sourceComposition?.reels.count ?? 1
                versionSubtitleRefs.append(Array(repeating: nil, count: count))
                continue
            }
            var refs: [DCPAssetRef?] = []
            for (index, reelSubs) in version.reels.enumerated() {
                // A reel with no subtitle: emit a nil slot so the CPL still
                // carries this reel's picture/sound but no MainSubtitle.
                if reelSubs.isAbsent {
                    refs.append(nil)
                    continue
                }
                // An existing subtitle MXF the user pointed at is REWRAPPED
                // into a fresh container: new track-file and resource UUIDs,
                // IssueDate refreshed to UTC, ReelNumber set to its reel.
                // The document itself (cues, layout, fonts) travels
                // untouched. A corrected VF re-exported from the same source
                // then carries new asset identities — ingesting it beside the
                // original cannot collide with ids a server already has.
                // Only SMPTE packages carry MXF-wrapped subtitles — for
                // InterOp we can't unwrap it back to bare XML, so skip with a
                // warning. When the source cannot be unwrapped (encrypted
                // without its content key, resources that don't pair with the
                // document's references), the file ships verbatim under its
                // own identity, as before.
                if let mxf = reelSubs.passthroughMXF {
                    if request.standard == .interop {
                        warnings.append(String(localized: "Reel \(index + 1): a referenced subtitle MXF can only ship in a SMPTE package — it was skipped. Export as SMPTE, or assign a project track."))
                        refs.append(nil)
                        continue
                    }
                    let duration = reelSubs.passthroughDuration
                        ?? reelDurationEditUnits(request: request, version: version, reelIndex: index)
                    let annotation = subtitleAssetAnnotation(for: reelSubs.track.language)

                    // A supplier's asset travels with its own document AND its
                    // own font, so it can be checked on its own terms — and it
                    // has to be: a subset font that cannot draw the reel's text
                    // is otherwise only found at the lab, after the master.
                    let reelText = "\(index + 1)"
                    switch DCPSubtitleAssetAudit.audit(
                        mxf: mxf,
                        candidateKeys: request.sourceContentKeys.values.compactMap(Self.keyBytes)) {
                    case .checked(let finding?):
                        warnings.append(String(localized: "Reel \(reelText): \(finding.message) This asset was supplied that way — it needs a font that covers its text before it can be delivered."))
                    case .checked(nil):
                        break
                    case .noFont:
                        warnings.append(String(localized: "Reel \(reelText): this subtitle asset embeds no font, so a player has nothing to draw its subtitles with."))
                    case .unreadable:
                        warnings.append(String(localized: "Reel \(reelText): this subtitle asset is encrypted with a key that isn't loaded, so its font could not be checked against its text."))
                    }

                    if let rewrapped = try Self.rewrapTimedTextSubtitle(
                        mxf: mxf, reelIndex: index, versionIndex: versionIndex,
                        duration: duration, annotation: annotation, request: request,
                        encrypting: encrypting, scratch: scratch,
                        contentKeys: &contentKeys, keyTypeByKeyID: &keyTypeByKeyID) {
                        hashByAsset[rewrapped.ref.uuid] = rewrapped.hashB64
                        files.append(rewrapped.file)
                        if let keyID = rewrapped.keyID { encryptedKeyByAsset[rewrapped.ref.uuid] = keyID }
                        refs.append(rewrapped.ref)
                        continue
                    }

                    warnings.append(String(localized: "Reel \(index + 1): the referenced subtitle MXF could not be rewrapped (encrypted, or its resources don't pair with the document) — it ships verbatim under its original asset id."))
                    guard let assetUUID = reelSubs.passthroughAssetUUID else {
                        warnings.append(String(localized: "Reel \(index + 1): the referenced subtitle MXF has no readable asset UUID and was skipped."))
                        refs.append(nil)
                        continue
                    }
                    let name = "\(assetUUID.uuidString.lowercased())_sub.mxf"
                    let subHash = try Self.fileHashB64(mxf)
                    hashByAsset[assetUUID] = subHash
                    files.append(PackagedFile(uuid: assetUUID, filename: name,
                                              data: nil, sourceURL: mxf, knownHash: subHash,
                                              mimeType: profile.subtitleMIME,
                                              annotation: annotation))
                    var subRef = DCPAssetRef(
                        uuid: assetUUID, kind: .subtitle,
                        editRateNum: Int(request.frameRate.value.rounded()), editRateDen: 1,
                        intrinsicDuration: duration, entryPoint: 0, duration: duration,
                        language: reelSubs.track.language.rawValue.isEmpty
                            ? nil : reelSubs.track.language.rawValue,
                        annotation: annotation)
                    subRef.hashB64 = subHash
                    refs.append(subRef)
                    continue
                }
                let subtitleUUID = UUID()
                let editRate = Int(request.frameRate.value.rounded())
                let reelDuration = reelDurationEditUnits(request: request,
                                                         version: version, reelIndex: index)
                // REEL-RELATIVE, both standards. A 428-7 document describes
                // ONE reel: `StartTime` is the reel's own zero and TimeIn
                // counts from there, so reel 2's cues restart at 00:00:00:00
                // exactly like reel 1's. Every path feeding this writer hands
                // over reel-local tracks, so they are written through.
                //
                // This briefly added the reel's composition offset here, on a
                // misreading of a reference package whose reel 1 was 20 s long
                // — short enough that composition-absolute and reel-relative
                // look alike. Measured against the same package cue by cue,
                // every reel-2 cue we wrote was exactly one reel-1 duration
                // late, and the tail ran past the reel (ClairMeta's "subtitle
                // exceeds reel duration"). See SMPTEReelRelativeTimeTests.
                let exportTrack = Self.rebasedForExport(reelSubs.track)
                // Which font actually goes in — and whether it can draw this
                // track. A supplier's font is often a subset of Arial cut for
                // one language; handed another language's text it renders
                // nothing, and easyDCP fails the package with "one or more
                // characters required by the timed text are missing in the
                // Font file". That is a fault to catch here, not at the lab.
                let (chosenFont, fontWarnings) = Self.fontForTrack(
                    exportTrack, reel: reelSubs, request: request, reelIndex: index)
                warnings.append(contentsOf: fontWarnings)
                let lang = reelSubs.track.language.rawValue
                // Human-readable asset label ("Dutch_Subtitles") so players show
                // meaningful metadata rather than the UUID filename.
                let annotation = subtitleAssetAnnotation(for: reelSubs.track.language)

                if request.standard == .interop {
                    var opts = ExportOptions()
                    opts.sourceFrameRate = request.frameRate
                    opts.fontData = chosenFont
                    request.subtitleLayout.apply(to: &opts)
                    // CineCanvas: the XML's SubtitleID must equal the CPL asset
                    // Id, and ReelNumber must be the reel's 1-based position.
                    opts.extra["dcp_resource_id"] = subtitleUUID.uuidString.lowercased()
                    opts.extra["dcp_reel_number"] = "\(index + 1)"
                    let export = try DCPInterOpExporter.exportToFiles([exportTrack], options: opts)
                    // Each subtitle in a folder named after its asset id, with
                    // its font beside it — the libdcp/easyDCP layout, and what
                    // ClairMeta's "Subtitle UUID coherence" expects. The
                    // LoadFont URI stays a bare filename, relative to the XML.
                    let folder = subtitleUUID.uuidString.lowercased()
                    for (fileIndex, file) in export.files.enumerated() {
                        if fileIndex == 0 {
                            let name = "\(folder)/\(folder)_sub.xml"
                            files.append(PackagedFile(uuid: subtitleUUID, filename: name, data: file.data,
                                                      mimeType: profile.subtitleMIME,
                                                      annotation: annotation))
                        } else if !seenFontFilenames.contains("\(folder)/\(file.filename)") {
                            // Font asset — the XML's LoadFont URI is its filename.
                            seenFontFilenames.insert("\(folder)/\(file.filename)")
                            files.append(PackagedFile(uuid: UUID(), filename: "\(folder)/\(file.filename)",
                                                      data: file.data,
                                                      mimeType: "application/ttf",
                                                      annotation: "Subtitle font"))
                        }
                    }
                } else {
                    // SMPTE: 428-7 XML with a font URN we control, wrapped
                    // (with the font) into one 429-5 MXF.
                    let fontUUID = UUID()
                    // The timed-text document's ResourceID — the XML's <Id>
                    // and the MXF descriptor's ResourceID, per ST 429-5.
                    // Deliberately DISTINCT from the MXF track-file id
                    // (subtitleUUID): identical values trip ClairMeta's
                    // "Dolby server prior to 2.8.18" warning.
                    let resourceUUID = UUID()
                    var opts = ExportOptions()
                    opts.sourceFrameRate = request.frameRate
                    opts.fontData = chosenFont
                    request.subtitleLayout.apply(to: &opts)
                    opts.extra["dcp_font_urn"] = "urn:uuid:\(fontUUID.uuidString.lowercased())"
                    opts.extra["dcp_resource_id"] = resourceUUID.uuidString.lowercased()
                    opts.extra["dcp_reel_number"] = "\(index + 1)"
                    let export = try DCPSMPTEExporter.exportToFiles([exportTrack], options: opts)
                    guard let xml = export.files.first?.data else {
                        throw WriteError.noReels
                    }
                    // The MXF descriptor's NamespaceName MUST match the XML's
                    // actual root namespace — a mismatch (e.g. declaring 2010
                    // for a 2014 document) makes strict readers report "no
                    // subtitle document for track file".
                    let xmlNamespace = subtitleRootNamespace(xml)
                        ?? "http://www.smpte-ra.org/schemas/428-7/2014/DCST"
                    var fonts: [SMPTEMXFWriter.FontResource] = []
                    if export.files.count > 1, let fontFile = export.files.dropFirst().first {
                        let fontURL = scratch.appendingPathComponent("font-\(fontUUID.uuidString).otf")
                        try fontFile.data.write(to: fontURL)
                        fonts.append(SMPTEMXFWriter.FontResource(uuid: fontUUID, fileURL: fontURL))
                    } else {
                        // No font embedded → the XML's LoadFont would be an
                        // orphan reference. Strip LoadFont/Font wrappers is
                        // complex; instead warn so the caller supplies a font.
                        warnings.append(String(localized: "SMPTE subtitles reel \(index + 1): no font embedded — some players won't render. Load a subtitle font before exporting."))
                    }
                    let mxfURL = scratch.appendingPathComponent("sub_v\(versionIndex + 1)_r\(index + 1).mxf")
                    var subCrypto: SMPTEMXFWriter.Crypto? = nil
                    if encrypting {
                        let c = SMPTEMXFWriter.Crypto.random()
                        subCrypto = c
                        contentKeys.append((c.keyID, c.keyHex))
                        keyTypeByKeyID[c.keyID] = "MDSK"
                    }
                    try SMPTEMXFWriter.writeTimedText(
                        xml: xml,
                        assetUUID: subtitleUUID,
                        resourceUUID: resourceUUID,
                        editRateNum: editRate,
                        containerDuration: reelDuration,
                        namespaceName: xmlNamespace,
                        languageTag: lang.isEmpty ? "en" : lang,
                        fonts: fonts,
                        crypto: subCrypto,
                        to: mxfURL)
                    let name = "\(subtitleUUID.uuidString.lowercased())_sub.mxf"
                    // Hash the written (encrypted) MXF once; the CPL requires a
                    // Hash for encrypted assets, and the PKL reuses it.
                    let subHash = try Self.fileHashB64(mxfURL)
                    hashByAsset[subtitleUUID] = subHash
                    files.append(PackagedFile(uuid: subtitleUUID, filename: name,
                                              data: nil, sourceURL: mxfURL, knownHash: subHash,
                                              mimeType: profile.subtitleMIME,
                                              annotation: annotation))
                    if let c = subCrypto { encryptedKeyByAsset[subtitleUUID] = c.keyID }
                }

                var subRef = DCPAssetRef(
                    uuid: subtitleUUID, kind: .subtitle,
                    editRateNum: editRate, editRateDen: 1,
                    intrinsicDuration: reelDuration, entryPoint: 0, duration: reelDuration,
                    // `lang` is the track's own language — already given to the
                    // MXF descriptor above as its languageTag. The CPL says it too.
                    language: lang.isEmpty ? nil : lang,
                    annotation: annotation)
                subRef.keyID = encryptedKeyByAsset[subtitleUUID]
                subRef.hashB64 = hashByAsset[subtitleUUID]
                refs.append(subRef)
            }
            versionSubtitleRefs.append(refs)
        }

        // 1a. Silent sound track: one 429-3 MXF per reel when requested and
        //     the composition brings no sound of its own.
        var silentSoundRefs: [DCPAssetRef] = []
        // RDD 52 §8.6.4: the CPL mirrors the MAIN sound track file's MCA
        // sub-descriptors. Captured from the first sound MXF we write —
        // the layout is constant across a composition (§10.3.1), so reel 1's
        // labelling describes the whole thing.
        var mcaSubDescriptorXML: String? = nil
        // Routed sources win over "add a silent track": a project that names
        // real audio asked for that audio, and it used to get silence.
        let routed = request.routedAudio
        let generatedChannels = routed.map { $0.count } ?? request.silentAudioChannels
        if generatedChannels != nil,
           request.sourceComposition == nil || request.sourceComposition?.reels.first?.sound == nil {
            // A generated track obeys the same container rule as a rewrapped
            // one. RDD 52 §10.3.1 Table 3 is a fixed 16-slot map, so a
            // 6-channel MXF cannot conform however it is labelled — and it
            // would contradict the 16-channel sound files sitting in the very
            // same package. The invariant lives here rather than at the caller
            // because there are two callers and they disagreed.
            //
            // A routed list is already container-width (its builder walks the
            // profile's slots), so this only ever widens generated silence.
            var channels = generatedChannels!
            if let container = request.soundChannelContainer {
                channels = max(channels, container)
            }
            let reelCount = request.sourceComposition?.reels.count
                ?? request.versions.first(where: { !$0.reels.isEmpty })?.reels.count ?? 1

            // Non-conforming sources are conformed once, here, before the
            // writer sees them — 44.1 kHz and float stems are normal deliverables
            // and refusing them outright would be refusing the job.
            var writablePath: [String: String] = [:]
            if let routed {
                let sources = routed.compactMap(\.sourcePath)
                if !sources.isEmpty {
                    writablePath = try RoutedSourcePrep.prepare(sources: sources, scratch: scratch)
                }
            }

            // Reel n starts where reels 1…n−1 ended: one continuous mix cut
            // into consecutive spans, not n copies of the same opening.
            var sourceOffsetFrames = 0
            for index in 0..<reelCount {
                let duration = reelDurationEditUnits(request: request,
                                                     version: request.versions[0], reelIndex: index)
                let soundUUID = UUID()
                let label = routed == nil ? "silence" : "sound"
                let mxfURL = scratch.appendingPathComponent("\(label)_r\(index + 1).mxf")
                var sndCrypto: SMPTEMXFWriter.Crypto? = nil
                if encrypting {
                    let c = SMPTEMXFWriter.Crypto.random()
                    sndCrypto = c
                    contentKeys.append((c.keyID, c.keyHex))
                    encryptedKeyByAsset[soundUUID] = c.keyID
                    keyTypeByKeyID[c.keyID] = "MDAK"
                }
                let editRateNum = Int(request.frameRate.value.rounded())
                let channelConfig = request.soundChannelConfig
                    ?? DCPChannelAssignmentConfig.forChannelCount(channels)
                let writtenMCA: String?
                if let routed {
                    // Resolve each source to the file that will actually be
                    // read. A missing entry throws rather than falling back to
                    // nil: nil means SILENCE here, and silently substituting
                    // silence for a named source is the exact defect this
                    // writer exists to end.
                    var resolved: [SMPTEMXFWriter.RoutedChannel] = []
                    resolved.reserveCapacity(routed.count)
                    for channel in routed {
                        guard let path = channel.sourcePath else {
                            resolved.append(channel)
                            continue
                        }
                        guard let writable = writablePath[path] else {
                            throw WriteError.routedSourceUnprepared(
                                URL(fileURLWithPath: path).lastPathComponent)
                        }
                        resolved.append(SMPTEMXFWriter.RoutedChannel(
                            sourcePath: writable, channelInFile: channel.channelInFile))
                    }
                    writtenMCA = try SMPTEMXFWriter.writeRoutedSound(
                        channels: resolved,
                        editRateNum: editRateNum,
                        durationFrames: duration,
                        sourceOffsetFrames: sourceOffsetFrames,
                        interOpLabels: request.standard == .interop,
                        assetUUID: soundUUID,
                        crypto: sndCrypto,
                        mcaConfig: request.mcaConfig,
                        channelConfig: channelConfig,
                        to: mxfURL)
                } else {
                    writtenMCA = try SMPTEMXFWriter.writeSilence(
                        channels: channels,
                        editRateNum: editRateNum,
                        durationFrames: duration,
                        interOpLabels: request.standard == .interop,
                        assetUUID: soundUUID,
                        crypto: sndCrypto,
                        mcaConfig: request.mcaConfig,
                        channelConfig: channelConfig,
                        to: mxfURL)
                }
                sourceOffsetFrames += duration
                if mcaSubDescriptorXML == nil { mcaSubDescriptorXML = writtenMCA }
                let name = "\(soundUUID.uuidString.lowercased())_audio.mxf"
                let sndHash = try Self.fileHashB64(mxfURL)
                let annotation = routed == nil
                    ? "Silence \(channels)ch" : "Routed \(channels)ch"
                files.append(PackagedFile(uuid: soundUUID, filename: name,
                                          data: nil, sourceURL: mxfURL, knownHash: sndHash,
                                          mimeType: request.standard == .interop
                                            ? "application/x-smpte-mxf;asdcpKind=Sound"
                                            : "application/mxf",
                                          annotation: "\(annotation) reel \(index + 1)"))
                var sndRef = DCPAssetRef(
                    uuid: soundUUID, kind: .sound,
                    editRateNum: editRateNum, editRateDen: 1,
                    intrinsicDuration: duration, entryPoint: 0, duration: duration,
                    annotation: annotation)
                sndRef.keyID = encryptedKeyByAsset[soundUUID]
                sndRef.hashB64 = sndHash
                silentSoundRefs.append(sndRef)
            }
        }

        // 1b. Copy mode: the source picture/sound MXFs ship bit-exact (APFS
        //     clones — no byte duplication). Rewrap mode: every frame is
        //     rewritten into a fresh container with a NEW asset UUID; the
        //     CPLs must then reference the new identities.
        var rewrappedRefs: [UUID: DCPAssetRef] = [:]   // source uuid → new ref
        if request.mediaMode != .reference, let src = request.sourceComposition {
            for (reelIndex, reel) in src.reels.enumerated() {
                for asset in [reel.picture, reel.sound].compactMap({ $0 }) {
                    try throwIfCancelled()
                    guard let path = asset.filePath else {
                        warnings.append(String(localized: "Asset \(asset.uuid.uuidString) has no file on disk — skipped."))
                        continue
                    }
                    let sourceURL = URL(fileURLWithPath: path)
                    let mime = asset.kind == .picture
                        ? (request.standard == .interop ? "application/x-smpte-mxf;asdcpKind=Picture" : "application/mxf")
                        : (request.standard == .interop ? "application/x-smpte-mxf;asdcpKind=Sound" : "application/mxf")

                    if request.mediaMode == .copy {
                        let filename = asset.packagePath.map {
                            URL(fileURLWithPath: $0).lastPathComponent
                        } ?? sourceURL.lastPathComponent
                        // The PKL needs every shipped file's hash. A ref read
                        // from its package has it; one placed from the Bin does
                        // not, and the PKL beside the MXF usually does. Only
                        // when neither has it is the file read whole — and
                        // that read reports, because on a network share it
                        // takes minutes and used to look like a hung export.
                        var hash = asset.hashB64
                            ?? DCPPackageReader.siblingPackingListHash(forAsset: asset.uuid, file: sourceURL)
                        if hash == nil {
                            let suffix = asset.kind == .picture ? "video" : "audio"
                            let label = String(localized: "Hashing \(suffix) reel \(reelIndex + 1)")
                            progress?(label, 0)
                            hash = try Self.fileHashB64(sourceURL) { progress?(label, $0) }
                        }
                        files.append(PackagedFile(
                            uuid: asset.uuid, filename: filename,
                            data: nil, sourceURL: sourceURL, knownHash: hash,
                            mimeType: mime, annotation: filename))
                    } else {
                        let newUUID = UUID()
                        let suffix = asset.kind == .picture ? "video" : "audio"
                        let filename = "\(newUUID.uuidString.lowercased())_\(suffix).mxf"
                        let destURL = packageURL.appendingPathComponent(filename)
                        let label = asset.kind == .picture
                            ? String(localized: "Rewrapping picture reel \(reelIndex + 1)")
                            : String(localized: "Rewrapping sound reel \(reelIndex + 1)")
                        // Encrypting: the rewrite pass is where the picture and
                        // sound essence gets AES-encrypted, one key per asset.
                        var mediaCrypto: SMPTEMXFWriter.Crypto? = nil
                        if encrypting {
                            let c = SMPTEMXFWriter.Crypto.random()
                            mediaCrypto = c
                            contentKeys.append((c.keyID, c.keyHex))
                            encryptedKeyByAsset[newUUID] = c.keyID
                            keyTypeByKeyID[c.keyID] = asset.kind == .picture ? "MDIK" : "MDAK"
                        }
                        // Sound only: labelling picture is meaningless. A
                        // Bv2.1 sound file additionally has to be re-laid into
                        // the wider container — RDD 52 §10.3.1 Table 3 fixes it
                        // at 16 slots, and no amount of labelling makes a
                        // 6-channel container conformant.
                        let soundMCA = asset.kind == .sound ? request.mcaConfig : nil
                        let widen = asset.kind == .sound ? request.soundChannelContainer : nil
                        // The key this asset is ALREADY encrypted with, if any.
                        // Independent of `mediaCrypto`, which is the key it is
                        // about to be re-encrypted with: a re-keyed package
                        // needs both, and a decrypt-on-rewrap needs only this.
                        let sourceKeyHex = asset.keyID.flatMap { request.sourceContentKeys[$0] }
                        // Rewrapping an encrypted source into a package that
                        // is NOT being encrypted decrypts it. That is a legal
                        // thing to want and a serious thing to do by accident,
                        // so it is said out loud rather than discovered when a
                        // plaintext feature is already on a drive.
                        if sourceKeyHex != nil, mediaCrypto == nil {
                            warnings.append(String(localized: "Reel \(reelIndex + 1)'s \(asset.kind == .picture ? "picture" : "sound") was encrypted in the source and this package is not encrypted, so the rewrapped essence is in the clear."))
                        }
                        if asset.keyID != nil, sourceKeyHex == nil {
                            throw WriteError.sourceKeyMissing(
                                reel: reelIndex + 1,
                                kind: asset.kind == .picture
                                    ? String(localized: "picture") : String(localized: "sound"))
                        }
                        let rewrapMCA: String?
                        if let widen {
                            rewrapMCA = try SMPTEMXFWriter.relayChannels(
                                source: sourceURL, to: destURL,
                                newAssetUUID: newUUID,
                                targetChannels: widen,
                                interOpLabels: request.standard == .interop,
                                crypto: mediaCrypto,
                                sourceKeyHex: sourceKeyHex,
                                mcaConfig: soundMCA) { frame, total in
                                    progress?(label, total > 0 ? Double(frame) / Double(total) : 0)
                                    return !(request.isCancelled?() ?? false)
                                }
                        } else {
                            rewrapMCA = try SMPTEMXFWriter.rewrap(
                                source: sourceURL, to: destURL,
                                newAssetUUID: newUUID,
                                interOpLabels: request.standard == .interop,
                                crypto: mediaCrypto,
                                sourceKeyHex: sourceKeyHex,
                                mcaConfig: soundMCA,
                                channelConfig: asset.kind == .sound
                                    ? request.soundChannelConfig : nil) { frame, total in
                                    progress?(label, total > 0 ? Double(frame) / Double(total) : 0)
                                    return !(request.isCancelled?() ?? false)
                                }
                        }
                        if asset.kind == .sound, mcaSubDescriptorXML == nil {
                            mcaSubDescriptorXML = rewrapMCA
                        }
                        var newRef = asset
                        newRef.uuid = newUUID
                        newRef.filePath = destURL.path
                        newRef.packagePath = filename
                        newRef.annotation = filename   // not the source's name
                        newRef.keyID = mediaCrypto?.keyID
                        // Hash now: the CPL requires a Hash on encrypted assets
                        // and the PKL reuses it (one streaming pass).
                        let hashLabel = String(localized: "Hashing \(suffix) reel \(reelIndex + 1)")
                        progress?(hashLabel, 0)
                        let hash = try Self.fileHashB64(destURL) { progress?(hashLabel, $0) }
                        newRef.hashB64 = hash
                        rewrappedRefs[asset.uuid] = newRef
                        files.append(PackagedFile(
                            uuid: newUUID, filename: filename,
                            data: nil, sourceURL: destURL, knownHash: hash,
                            mimeType: mime, annotation: filename))
                    }
                }
            }
        }

        // 1c. Reference (VF) and copy: nothing above wrote a sound MXF, so
        //     nothing captured its labelling — and RDD 52 §8.6.4 asks the CPL
        //     to mirror the track file whether or not THIS package authored it.
        //     A VF referencing a fully labelled OV sound track was shipping a
        //     CPL that claimed none, which easyDCP fails outright.
        if mcaSubDescriptorXML == nil, request.standard == .smpte,
           let sound = request.sourceComposition?.reels.first?.sound,
           let path = sound.filePath {
            do {
                mcaSubDescriptorXML = try SMPTEMXFWriter.readMCASubDescriptors(
                    URL(fileURLWithPath: path))
            } catch {
                // A mirror we could not read is worth saying out loud — the
                // package is still valid for every other test, and guessing the
                // labelling would be worse than admitting we did not read it.
                warnings.append(String(localized: "Could not read the sound track file's MCA labelling — the CPL ships without the RDD 52 §8.6.4 mirror: \(error.localizedDescription)"))
            }
        }

        // Rewrap: CPLs reference the NEW asset identities.
        let effectiveSource: DCPComposition? = {
            guard var src = request.sourceComposition, !rewrappedRefs.isEmpty else {
                return request.sourceComposition
            }
            for i in src.reels.indices {
                if let pic = src.reels[i].picture, let new = rewrappedRefs[pic.uuid] {
                    src.reels[i].picture = new
                }
                if let snd = src.reels[i].sound, let new = rewrappedRefs[snd.uuid] {
                    src.reels[i].sound = new
                }
            }
            return src
        }()
        var effectiveRequest = request
        effectiveRequest.sourceComposition = effectiveSource

        // 2. One CPL per subtitle version, all sharing the media assets.
        // Key-bundle rows: (cplID, assetID, keyID) so KDMs can be issued
        // per-CPL later. keyHex is looked up from `contentKeys`.
        var keyHexByKeyID = Dictionary(contentKeys.map { ($0.keyID, $0.keyHex) },
                                       uniquingKeysWith: { a, _ in a })
        // A Version File's CPL references the OV's encrypted picture and sound,
        // so a KDM for that CPL has to carry their keys too — and they were
        // never generated here. They come from the source package, via the keys
        // the operator has loaded. Without this the VF's key bundle described
        // only its own subtitles and the KDM issued from it unlocked a package
        // whose picture stayed dark.
        for (keyID, hex) in request.sourceContentKeys where keyHexByKeyID[keyID] == nil {
            keyHexByKeyID[keyID] = hex
        }
        var bundleKeys: [DCPKeyBundle.Key] = []
        for (versionIndex, version) in request.versions.enumerated() {
            let cplUUID = UUID()
            let firstReelDuration = reelDurationEditUnits(
                request: request, version: version, reelIndex: 0)
            // Generated here, not inside buildCPL, so the key digest can name
            // the reel each content key belongs to — a .dcpdig is structured
            // Composition → Reel → asset, and a reel id invented deep inside
            // the CPL builder is one nothing else can ever see.
            let reelUUIDs = (0..<versionSubtitleRefs[versionIndex].count).map { _ in UUID() }
            // This CPL's own identity, where the version states one.
            var versionRequest = effectiveRequest
            if let kind = version.contentKind { versionRequest.contentKind = kind }
            if let label = version.contentVersionLabel { versionRequest.contentVersionLabel = label }
            if let metadata = version.metadata { versionRequest.metadata = metadata }
            if let ratings = version.ratings { versionRequest.ratings = ratings }
            let cpl = buildCPL(request: versionRequest, cplName: version.cplName,
                               cplUUID: cplUUID,
                               subtitleRefs: versionSubtitleRefs[versionIndex],
                               silentSoundRefs: silentSoundRefs,
                               subtitleLanguage: version.reels.first(where: {
                                   !$0.track.language.rawValue.isEmpty
                               })?.track.language.rawValue,
                               firstReelDuration: firstReelDuration,
                               mcaSubDescriptorXML: mcaSubDescriptorXML,
                               reelUUIDs: reelUUIDs)
            var cplData = Data(cpl.utf8)
            if let signer = request.signer {
                cplData = signedXML(cplData, signer: signer, scratch: scratch)
            }
            files.append(PackagedFile(uuid: cplUUID, filename: "\(cplUUID.uuidString.lowercased())_CPL.xml",
                                      data: cplData,
                                      mimeType: profile.cplMIME,
                                      annotation: version.cplName))

            // Record this CPL's encrypted assets for the key bundle — its own
            // subtitle track plus the shared media (every CPL references the
            // same rewrapped picture/sound, so each KDM must carry those keys).
            if encrypting {
                // Walked reel by reel rather than flattened, so each key is
                // recorded against the reel it is actually on. The flat version
                // was fine for issuing a KDM — which only needs (cpl, asset,
                // key) — but a digest has to reconstruct the reel list, and
                // there is no way back to it once the refs are in one pile.
                for (reelIndex, reelUUID) in reelUUIDs.enumerated() {
                    var refs: [DCPAssetRef] = []
                    if let source = effectiveSource, source.reels.indices.contains(reelIndex) {
                        let reel = source.reels[reelIndex]
                        refs += [reel.picture, reel.sound].compactMap { $0 }
                    }
                    if silentSoundRefs.indices.contains(reelIndex) {
                        refs.append(silentSoundRefs[reelIndex])
                    }
                    if let subtitle = versionSubtitleRefs[versionIndex][reelIndex] {
                        refs.append(subtitle)
                    }
                    for ref in refs {
                        guard let keyID = ref.keyID, let hex = keyHexByKeyID[keyID] else { continue }
                        // A key this export generated knows its own type; one
                        // inherited from the source is typed by the asset it
                        // belongs to, which is the same derivation the reader
                        // uses (MDIK picture / MDAK sound / MDSK subtitle).
                        let derivedType: String
                        switch ref.kind {
                        case .picture: derivedType = "MDIK"
                        case .sound: derivedType = "MDAK"
                        case .subtitle: derivedType = "MDSK"
                        }
                        bundleKeys.append(DCPKeyBundle.Key(
                            keyType: keyTypeByKeyID[keyID] ?? derivedType,
                            keyID: keyID, keyHex: hex, cplID: cplUUID, assetID: ref.uuid,
                            reelID: reelUUID,
                            annotationText: ref.annotation,
                            cplName: version.cplName))
                    }
                }
            }
        }

        // The keys are secured HERE, the moment they are all known and before
        // the CPL, PKL and ASSETMAP make the package something a server can
        // ingest. A throw now leaves essence no one can unlock but never a
        // finished package without keys; a failure after this point (or a
        // cancel) undoes this export's key files beside the package and in
        // the key folder — see `KeyFileUndo.rollBack()`. The undo never
        // leaves this function: the result carries only the report.
        var keyFileReport: DCPKeyBundle.KeyFileReport?
        var keyFileUndo: DCPKeyBundle.KeyFileUndo?
        if encrypting && !bundleKeys.isEmpty {
            let bundle = DCPKeyBundle(
                packageName: request.packageName,
                contentTitle: request.metadata?.fullContentTitle ?? request.packageName,
                createdISO8601: isoDate(),
                keys: bundleKeys,
                isInterop: request.standard == .interop)
            do {
                (keyFileReport, keyFileUndo) = try bundle.secureUndoably(
                    besides: packageURL, destinations: request.keyDestinations)
            } catch {
                var reasons = [error.localizedDescription]
                if case DCPKeyBundle.KeyFileError.notSaved(let r, _) = error { reasons = r }
                let hasContent = !((try? FileManager.default
                    .contentsOfDirectory(atPath: packageURL.path))?.isEmpty ?? true)
                // An empty folder this export created is removed, so "nothing
                // was written" is true. One holding essence — or one that
                // cannot be removed, which is what an unwritable parent means —
                // is left and named.
                if !hasContent, !packageFolderExisted {
                    try? FileManager.default.removeItem(at: packageURL)
                }
                let remains = hasContent || !packageFolderExisted
                    && FileManager.default.fileExists(atPath: packageURL.path)
                throw DCPKeyBundle.KeyFileError.notSaved(
                    reasons: reasons,
                    left: remains ? .unfinishedPackage(packageURL) : .nothing)
            }
        }

        do {
            // 3. PKL (hashes every shipped file).
            try throwIfCancelled()
            let pklUUID = UUID()
            // effectiveRequest, not request: after a rewrap the composition's refs
            // are the NEW asset ids, and the GroupId rule compares CPL-referenced
            // ids against the shipped ones. Handed the pre-rewrap request it would
            // find every id "missing" and stamp a rewrapped OV as a VF.
            let pkl = buildPKL(request: effectiveRequest, pklUUID: pklUUID, files: files)
            var pklData = Data(pkl.utf8)
            if let signer = request.signer {
                pklData = signedXML(pklData, signer: signer, scratch: scratch)
            }
            let pklFile = PackagedFile(uuid: pklUUID, filename: "\(pklUUID.uuidString.lowercased())_PKL.xml",
                                       data: pklData,
                                       mimeType: request.standard == .interop
                                         ? "text/xml;asdcpKind=PKL" : "text/xml",
                                       annotation: request.packageName)

            // 4. ASSETMAP + VOLINDEX. The ASSETMAP is what makes the folder
            //    a package a server will ingest, so it is written LAST,
            //    atomically, and nothing that can throw follows it: when
            //    anything before it fails (VOLINDEX included), there is no
            //    ASSETMAP and the keys are rolled back.
            let assetMap = buildAssetMap(request: request, files: files, pkl: pklFile)
            let volIndex = """
            <?xml version="1.0" encoding="UTF-8" standalone="no"?>
            <VolumeIndex xmlns="\(profile.nsVL)">
              <Index>1</Index>
            </VolumeIndex>
            """

            // 5. Write everything (documents from memory, MXFs cloned/copied).
            //    A copy across volumes is the long part of a "Copy MXF" export,
            //    so it reports by bytes, over every file it has to copy.
            let copies = (files + [pklFile]).filter { $0.data == nil && $0.sourceURL != nil }
            let copyTotal = max(1, copies.reduce(Int64(0)) { $0 + Int64($1.size) })
            var copiedSoFar: Int64 = 0
            for file in files + [pklFile] {
                try throwIfCancelled()
                let dest = packageURL.appendingPathComponent(file.filename)
                // InterOp subtitles live in a folder of their own.
                if file.filename.contains("/") {
                    try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(),
                                                            withIntermediateDirectories: true)
                }
                if let data = file.data {
                    try data.write(to: dest)
                } else if let source = file.sourceURL, source != dest {
                    if FileManager.default.fileExists(atPath: dest.path) {
                        try FileManager.default.removeItem(at: dest)
                    }
                    let size = Int64(file.size)
                    let base = copiedSoFar
                    let label = String(localized: "Copying \(file.filename)")
                    progress?(label, Double(base) / Double(copyTotal))
                    try ProgressCopy.copy(source, to: dest, progress: { fraction in
                        progress?(label, Double(base + Int64(Double(size) * fraction)) / Double(copyTotal))
                    }, isCancelled: { request.isCancelled?() ?? false })
                    copiedSoFar += size
                }
            }
            // Trailing newline: some validators (easyDCP) warn when the XML doesn't
            // end with LF/CRLF. Harmless for parsers; keeps QC clean.
            func withTrailingNewline(_ s: String) -> Data {
                Data((s.hasSuffix("\n") ? s : s + "\n").utf8)
            }
            try withTrailingNewline(volIndex).write(to: packageURL.appendingPathComponent(profile.volIndexName))
            try throwIfCancelled()
            try withTrailingNewline(assetMap).write(to: packageURL.appendingPathComponent(profile.assetMapName),
                                                    options: .atomic)
        } catch {
            if let leftovers = keyFileUndo?.rollBack(), !leftovers.isEmpty {
                throw DCPKeyBundle.KeyFileError.undoIncomplete(underlying: error, leftovers: leftovers)
            }
            throw error
        }
        keyFileUndo = nil   // spent: the package is finished, its keys stay

        if request.sourceComposition == nil {
            warnings.append(String(localized: "Subtitle-only OV: the CPL has no picture/sound. Import the source DCP to build a self-contained OV (Copy MXF) or a Version File."))
        }
        // What "encrypted" covers, when the answer is not "everything". A VF
        // encrypts what it authors; its picture and sound are the OV's and stay
        // exactly as the OV left them — which is the right behaviour and the
        // wrong assumption to let someone make silently.
        if encrypting, request.mediaMode == .reference, let source = request.sourceComposition {
            let referenced = source.reels.flatMap { [$0.picture, $0.sound].compactMap { $0 } }
            let plaintext = referenced.filter { $0.keyID == nil }
            if !plaintext.isEmpty {
                warnings.append(String(localized: "This Version File encrypts the essence it writes. Its picture and sound come from the Original Version and are not encrypted there, so they stay in the clear."))
            } else if referenced.contains(where: { request.sourceContentKeys[$0.keyID!] == nil }) {
                warnings.append(String(localized: "The Original Version's picture or sound is encrypted with keys that aren't loaded, so they are missing from this package's key file — a KDM issued from it will not unlock them. Load the OV's keys and export again."))
            }
        }
        if encrypting && request.signer == nil {
            warnings.append(String(localized: "Encrypted DCP was not signed — most servers reject unsigned encrypted packages. Enable signing."))
        }

        // Content-key failsafe, secured above: say where the keys went, and
        // which chosen destination did not take them.
        if let keyFileReport {
            warnings.append(String(localized: "Encrypted: content keys saved to \(keyFileReport.written.map { $0.lastPathComponent }.joined(separator: ", ")). Keep the .dcpdig file safe — it is required to issue KDMs and cannot be recovered."))
            for failure in keyFileReport.failures where !keyDestinationFailures.contains(where: {
                $0.destination == failure.destination
            }) {
                let destination = failure.destination.displayName
                let reason = failure.reason
                warnings.append(String(localized: "The content-key file could not be saved \(destination) (\(reason)). The copies listed above hold the keys."))
            }
        }
        // The destinations the check before encoding found unusable (and told
        // `keyDestinationProblems` about) stay in the result's warnings too.
        for failure in keyDestinationFailures {
            let destination = failure.destination.displayName
            let reason = failure.reason
            warnings.append(String(localized: "The content-key file could not be saved \(destination) (\(reason)). The copies listed above hold the keys."))
        }
        return Result(packageURL: packageURL, warnings: warnings, contentKeys: contentKeys,
                      keyFileReport: keyFileReport)
    }

    /// Every loaded key that an encrypted export will put in its key file —
    /// the source picture and sound keys — has to be a key, or the key file
    /// is refused after the essence is written. Checked before anything is.
    static func checkSourceKeys(_ request: Request) throws {
        guard let source = request.sourceComposition else { return }
        for (index, reel) in source.reels.enumerated() {
            for ref in [reel.picture, reel.sound].compactMap({ $0 }) {
                guard let keyID = ref.keyID, let hex = request.sourceContentKeys[keyID] else { continue }
                guard DCPKeyBundle.isAESKeyHex(hex) else {
                    throw WriteError.sourceKeyMalformed(reel: index + 1,
                                                        kind: ref.kind == .picture ? "picture" : "sound")
                }
            }
        }
    }

    /// Human-readable subtitle asset annotation, e.g. "Dutch_Subtitles".
    /// Falls back to the raw tag when no English name is known.
    static func subtitleAssetAnnotation(for language: LanguageCode) -> String {
        let raw = language.rawValue
        let primary = String(raw.split(separator: "-").first ?? Substring(raw))
        let human = Locale(identifier: "en").localizedString(forLanguageCode: primary)?
            .capitalized ?? primary.uppercased()
        return "\(human)_Subtitles"
    }

    /// The root `xmlns` of a 428-7 subtitle document, so the MXF descriptor's
    /// NamespaceName matches it exactly.
    private static func subtitleRootNamespace(_ xml: Data) -> String? {
        guard let doc = try? UntrustedXML.document(data: xml),
              let root = doc.rootElement() else { return nil }
        return root.uri ?? root.namespace(forPrefix: "")?.stringValue
    }

    /// Signs an XML blob (CPL/PKL) via the bridge (writes to scratch, signs,
    /// reads back). Returns the signed bytes, or the original on failure.
    /// The signing entry point the in-place updater uses: it rewrites a CPL and
    /// a PKL that must carry the same signature this writer would have produced.
    static func signedXMLData(_ data: Data, signer: DCPSigner, scratch: URL) -> Data {
        signedXML(data, signer: signer, scratch: scratch)
    }

    /// An InterOp CPL or PKL — the digicine.com PROTO-ASDCP namespaces. Read
    /// off the document rather than passed in, so the in-place updater, which
    /// re-signs packages it did not write, picks the same algorithm.
    static func isInterOpDocument(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(2048), as: UTF8.self)
        return head.contains("http://www.digicine.com/PROTO-ASDCP-")
    }

    private static func signedXML(_ data: Data, signer: DCPSigner, scratch: URL) -> Data {
        let tmp = scratch.appendingPathComponent("sign-\(UUID().uuidString).xml")
        do {
            try data.write(to: tmp)
            try signer.sign(xml: tmp, interop: isInterOpDocument(data))
            return try Data(contentsOf: tmp)
        } catch {
            return data
        }
    }

    // MARK: Reel timing

    /// The track with any source-declared timecode base removed: cues moved
    /// down by `timecodeOffset`, the offset cleared.
    ///
    /// A 428-7 document describes one reel, whose timeline starts at
    /// 00:00:00:00: the reel's <StartTime> is written as zero and TimeIn
    /// carries the cue's reel-local position. No composition offset is added
    /// anywhere — reel 2's cues restart at zero just like reel 1's.
    ///
    /// The rebase applies ONLY to tracks imported from a 428-7 document:
    /// there, `timecodeOffset` is the base the source reel declared in its
    /// own <StartTime> — theatrical reels commonly count from 01:00:00:00,
    /// and the importer keeps the cues on that base so the timeline can
    /// subtract it. Dropping the offset without moving such cues ships every
    /// cue an hour late — past the reel's duration, which is precisely the
    /// "Subtitle exceed track duration" QC failure. On any other track the
    /// same field is a resync/timebase-shift artifact: the cue times are
    /// already the editor's absolute timecodes and must be emitted as-is
    /// (the offset still never leaks into the export).
    /// Internal rather than private: the export planner rebases with the same
    /// function, so the pre-flight overrun check measures the very cue times
    /// the package will carry.
    public static func rebasedForExport(_ track: Track) -> Track {
        guard track.formatOrigin == "dcp_smpte",
              let offset = track.timecodeOffset, offset.totalFrames > 0 else {
            var clean = track
            clean.timecodeOffset = nil
            return clean
        }
        var rebased = track
        rebased.subtitles = track.subtitles.map { cue in
            var c = cue
            let fr = cue.startTime.frameRate
            let shift = Int64((offset.seconds * fr.value).rounded())
            c.startTime = Timecode(totalFrames: cue.startTime.totalFrames - shift,
                                   frameRate: fr)
            c.endTime = Timecode(totalFrames: cue.endTime.totalFrames - shift,
                                 frameRate: fr)
            return c
        }
        rebased.timecodeOffset = nil
        return rebased
    }

    /// 32 hex digits → 16 bytes. Content keys travel as hex through the writer.
    static func keyBytes(_ hex: String) -> Data? {
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count == 32 else { return nil }
        var out = Data(capacity: 16)
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            guard let byte = UInt8(clean[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        return out
    }

    /// The font to embed with one track, and what to say about the choice.
    ///
    /// Order: the track's own font, then the request's, then the fallback. The
    /// first that can draw every character wins — a package should carry the
    /// typeface it was designed with, and only a package that would render
    /// blank is worth changing the typeface for.
    static func fontForTrack(_ track: Track,
                             reel: ReelSubtitles,
                             request: Request,
                             reelIndex: Int) -> (Data?, [String]) {
        var candidates: [(name: String, data: Data)] = []
        if let own = reel.fontData { candidates.append((String(localized: "this track's font"), own)) }
        if let requested = request.fontData { candidates.append((String(localized: "the chosen font"), requested)) }
        if let fallback = request.fallbackFontData {
            candidates.append((String(localized: "a system font"), fallback))
        }
        guard let pick = DCPFontCoverage.firstCovering(track: track, candidates: candidates) else {
            return (request.fontData, [])
        }
        var warnings: [String] = []
        if let gap = pick.gap {
            let reelText = "\(reelIndex + 1)"
            if DCPFontCoverage.gap(for: track, fontData: pick.choice.data) == nil {
                warnings.append(String(localized: "Reel \(reelText): the font that came with this subtitle can't draw \(gap.missing.map { "'\($0)'" }.joined(separator: ", ")) — \(pick.choice.name) was embedded instead so the text renders."))
            } else {
                warnings.append(String(localized: "Reel \(reelText): \(gap.message) No available font covers this text — supply one that does before delivering."))
            }
        }
        return (pick.choice.data, warnings)
    }

    /// Subtitles that run past the end of their reel, measured against the
    /// very durations this writer puts in the CPL.
    ///
    /// Public so the export planner can say it before the package is written
    /// rather than after a QC pass — and so both ask the same question of the
    /// same numbers.
    public static func subtitleOverruns(in request: Request) -> [SubtitleReelFit.Overrun] {
        SubtitleReelFit.overruns(
            versions: request.versions,
            editRate: Int(request.frameRate.value.rounded())) { version, reelIndex in
                reelDurationEditUnits(request: request, version: version, reelIndex: reelIndex)
            }
    }

    private static func reelDurationEditUnits(request: Request,
                                              version: SubtitleVersion, reelIndex: Int) -> Int {
        if let src = request.sourceComposition {
            return src.reels[reelIndex].durationEditUnits
        }
        // Subtitle-only OV: last cue end (+2 s tail), single reel. A
        // subtitle-free ("XX") version carries no reels at all — its
        // reel-less CPL is media-free by definition, duration 0.
        guard version.reels.indices.contains(reelIndex) else { return 0 }
        let track = version.reels[reelIndex].track
        let lastEnd = track.subtitles.map { $0.endTime.seconds }.max() ?? 0
        return Int(((lastEnd + 2) * request.frameRate.value).rounded())
    }

    // MARK: CPL

    /// Public because the in-place updater rebuilds a package's own CPL with
    /// it: the CPL written back has to be the one a full export would have
    /// produced from the same project, and two builders would differ.
    public static func buildCPL(request: Request, cplName: String, cplUUID: UUID,
                                 subtitleRefs: [DCPAssetRef?],
                                 silentSoundRefs: [DCPAssetRef] = [],
                                 subtitleLanguage: String? = nil,
                                 firstReelDuration: Int = 0,
                                 mcaSubDescriptorXML: String? = nil,
                                 reelUUIDs: [UUID] = []) -> String {
        /// The reel's id, supplied by the caller so the key digest can say
        /// which reel each content key belongs to. Generated here only when a
        /// caller passes none, which keeps every existing call site valid.
        func reelUUID(at index: Int, in supplied: [UUID]) -> UUID {
            supplied.indices.contains(index) ? supplied[index] : UUID()
        }

        var reelsXML = ""
        for (index, subtitleRef) in subtitleRefs.enumerated() {
            var assets = ""
            // MainMarkers FIRST. The ST 429-7 AssetList is an xs:sequence, so
            // its order is normative and servers reject a reordered one —
            // markers precede MainPicture. This is the one thing about the
            // element that is easy to get wrong and impossible to see in a
            // diff of the XML you meant to write.
            assets += mainMarkersAsset(request: request, reelIndex: index)
            if let src = request.sourceComposition {
                let reel = src.reels[index]
                // Copy and rewrap ship media hashed at write time. Reference
                // (VF) cannot re-hash the OV's files, but an imported
                // composition carries the source CPL's hashes — and RDD 52
                // §8.4 wants a Hash on every referenced track file — so emit
                // whatever the refs carry. The extras helpers no-op on a nil
                // hash, so a reference whose OV hash is unknown stays legal.
                if let pic = reel.picture {
                    assets += assetXML("MainPicture", ref: pic,
                                       extra: keyIdOnly(pic)
                                        + pictureExtras(pic, includeHash: true,
                                                        metadata: request.metadata,
                                                        interop: request.standard == .interop))
                }
                if let snd = reel.sound {
                    assets += assetXML("MainSound", ref: snd,
                                       extra: soundExtras(snd, includeHash: true))
                } else if silentSoundRefs.indices.contains(index) {
                    assets += assetXML("MainSound", ref: silentSoundRefs[index],
                                       extra: soundExtras(silentSoundRefs[index], includeHash: true))
                }
            } else if silentSoundRefs.indices.contains(index) {
                assets += assetXML("MainSound", ref: silentSoundRefs[index],
                                   extra: soundExtras(silentSoundRefs[index], includeHash: true))
            }
            if let subtitleRef {
                assets += assetXML("MainSubtitle", ref: subtitleRef,
                                   extra: subtitleExtras(subtitleRef))
            }
            // SMPTE 429-16: the CompositionMetadataAsset lives in reel 1.
            if index == 0, request.standard == .smpte, var meta = request.metadata {
                // A language list describes subtitles; a composition with none
                // lists none, whatever its metadata was once told.
                if subtitleRefs.allSatisfy({ $0 == nil }) { meta.additionalSubtitleLanguages = [] }
                assets += compositionMetadataAsset(
                    meta, request: request, subtitleLanguage: subtitleLanguage,
                    duration: firstReelDuration,
                    mcaSubDescriptorXML: mcaSubDescriptorXML)
            }
            reelsXML += """
                  <Reel>
                    <Id>urn:uuid:\(reelUUID(at: index, in: reelUUIDs).uuidString.lowercased())</Id>
                    <AssetList>
            \(assets)        </AssetList>
                  </Reel>\n
            """
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="no"?>
        <CompositionPlaylist xmlns="\(StandardProfile.profile(for: request.standard).nsCPL)">
          <Id>urn:uuid:\(cplUUID.uuidString.lowercased())</Id>
          <AnnotationText>\(xmlEscape(cplName))</AnnotationText>
          <IssueDate>\(isoDate())</IssueDate>
          <Issuer>\(xmlEscape(request.issuer))</Issuer>
          <Creator>\(xmlEscape(DCPCreator.current))</Creator>
          <ContentTitleText>\(xmlEscape(cplName))</ContentTitleText>
          <ContentKind>\(xmlEscape(request.contentKind))</ContentKind>
          <ContentVersion>
            <Id>\(xmlEscape(contentVersionID(request)))</Id>
            <LabelText>\(xmlEscape(request.contentVersionLabel ?? cplName))</LabelText>
          </ContentVersion>
        \(ratingListXML(request.ratings))
          <ReelList>
        \(reelsXML)  </ReelList>
        </CompositionPlaylist>
        """
    }

    /// ContentVersion/Id: the one the request carries — an in-place update
    /// rewrites the same version of the same content, and ST 429-7 §6.9 makes
    /// this Id what says so — or a new one for a new composition.
    static func contentVersionID(_ request: Request) -> String {
        if let existing = request.contentVersionID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            return existing
        }
        return "urn:uuid:\(UUID().uuidString.lowercased())"
    }

    /// The CPL's `RatingList`. Always present (the schema requires the
    /// element), empty when the composition carries no rating. A rating with
    /// no agency or no label is not a rating and is left out: both children
    /// are required, and an empty `<Agency/>` fails the schema.
    static func ratingListXML(_ ratings: [ContentRating]) -> String {
        let complete = ratings.filter {
            !$0.agency.trimmingCharacters(in: .whitespaces).isEmpty
                && !$0.rating.trimmingCharacters(in: .whitespaces).isEmpty
        }
        guard !complete.isEmpty else { return "  <RatingList/>" }
        var xml = "  <RatingList>\n"
        for rating in complete {
            xml += "    <Rating>\n"
            xml += "      <Agency>\(xmlEscape(rating.agency.trimmingCharacters(in: .whitespaces)))</Agency>\n"
            xml += "      <Label>\(xmlEscape(rating.rating.trimmingCharacters(in: .whitespaces)))</Label>\n"
            xml += "    </Rating>\n"
        }
        xml += "  </RatingList>"
        return xml
    }

    /// SMPTE ST 429-7 `MainMarkers` for one reel, or "" when it has none.
    ///
    /// `MarkerAssetType` extends `GenericAssetType`, **not**
    /// `TrackFileAssetType` — so it has no `KeyId`, no `Hash` and no file
    /// behind it, and therefore needs no PKL and no ASSETMAP entry. That makes
    /// it the cheapest asset kind in the format, and it is why this function
    /// can return a string rather than having to produce bytes on disk.
    ///
    /// Offsets are reel-relative, in that reel's edit units, which is also how
    /// `DCPMarker` stores them — so there is no conversion here and no place
    /// for one to be wrong.
    static func mainMarkersAsset(request: Request, reelIndex: Int) -> String {
        // InterOp's CPL uses a different marker scope URI and we have never
        // shipped an InterOp package carrying markers. Writing them would be
        // guessing at a delivery rather than reproducing one.
        guard request.standard == .smpte else { return "" }
        guard let set = request.markers[reelIndex], !set.markers.isEmpty else { return "" }

        // RDD 52 §8.2: every Duration within a reel must be equal, so this has
        // to be the reel's own duration and not something derived from the
        // markers. Without a source composition there is no picture to take it
        // from; the fallback keeps the asset schema-valid and long enough to
        // contain its own last marker, which is the weakest claim that is
        // still true.
        let duration: Int = {
            if let src = request.sourceComposition, src.reels.indices.contains(reelIndex) {
                return src.reels[reelIndex].durationEditUnits
            }
            return (set.markers.map(\.offsetEditUnits).max() ?? 0) + 1
        }()
        let editRate = "\(Int(request.frameRate.value.rounded())) 1"

        // Sorted by offset so the XML reads in playback order. The schema does
        // not require it; a human diffing two packages does.
        var list = ""
        for marker in set.markers.sorted(by: { $0.offsetEditUnits < $1.offsetEditUnits }) {
            // A negative offset is a schema violation (xs:long, minInclusive 0)
            // and would make the whole CPL invalid, so clamp rather than emit.
            let offset = max(0, marker.offsetEditUnits)
            list += "              <Marker>\n"
            list += "                <Label>\(xmlEscape(marker.label.rawValue))</Label>\n"
            if let note = marker.annotation, !note.isEmpty {
                list += "                <AnnotationText>\(xmlEscape(note))</AnnotationText>\n"
            }
            list += "                <Offset>\(offset)</Offset>\n"
            list += "              </Marker>\n"
        }

        // Element order below is the GenericAssetType sequence and is
        // normative: Id, AnnotationText?, EditRate, IntrinsicDuration,
        // EntryPoint?, Duration?, then MarkerList.
        return """
                      <MainMarkers>
                        <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id>
                        <EditRate>\(editRate)</EditRate>
                        <IntrinsicDuration>\(duration)</IntrinsicDuration>
                        <EntryPoint>0</EntryPoint>
                        <Duration>\(duration)</Duration>
                        <MarkerList>
        \(list)                </MarkerList>
                      </MainMarkers>\n
        """
    }

    /// SMPTE ST 429-16 CompositionMetadataAsset for reel 1's AssetList.
    private static func compositionMetadataAsset(_ meta: CompositionMetadata,
                                                 request: Request,
                                                 subtitleLanguage: String?,
                                                 duration: Int,
                                                 mcaSubDescriptorXML: String? = nil) -> String {
        // 429-16 requires MainSoundConfiguration AND MainPictureActiveArea. If
        // we don't know the picture dimensions we can't emit a schema-valid
        // asset — and it's optional in the CPL — so skip it entirely.
        guard let w = meta.pictureWidth, let h = meta.pictureHeight else { return "" }
        let ns = "http://www.smpte-ra.org/schemas/429-16/2014/CPL-Metadata"
        let editRate = "\(Int(request.frameRate.value.rounded())) 1"
        var body = ""
        body += "              <meta:FullContentTitleText>\(xmlEscape(meta.fullContentTitle))</meta:FullContentTitleText>\n"
        if let territory = meta.releaseTerritory, !territory.isEmpty {
            body += "              <meta:ReleaseTerritory>\(xmlEscape(territory))</meta:ReleaseTerritory>\n"
        }
        // ST 429-16: VersionNumber carries a status attribute (final/temp/pre).
        body += "              <meta:VersionNumber status=\"\(xmlEscape(meta.versionStatus))\">\(meta.versionNumber)</meta:VersionNumber>\n"
        if let chain = meta.chain, !chain.isEmpty {
            body += "              <meta:Chain>\(xmlEscape(chain))</meta:Chain>\n"
        }
        // Distributor is expected (EasyDCP code 16); fall back to the facility.
        let distributor = meta.distributor?.isEmpty == false ? meta.distributor!
            : (meta.facility ?? "")
        if !distributor.isEmpty {
            body += "              <meta:Distributor>\(xmlEscape(distributor))</meta:Distributor>\n"
        }
        if let facility = meta.facility, !facility.isEmpty {
            body += "              <meta:Facility>\(xmlEscape(facility))</meta:Facility>\n"
        }
        body += "              <meta:Luminance units=\"foot-lambert\">\(String(format: "%g", meta.luminanceFootLamberts))</meta:Luminance>\n"
        // MainSoundConfiguration is REQUIRED (minOccurs=1) — default to stereo.
        var soundConfig = (meta.mainSoundConfig?.isEmpty == false) ? meta.mainSoundConfig! : "20/L,R"
        // Bv2.1 writes the FULL Table 3 slot map: the mix, then a dash per
        // unused slot to sixteen — "51/L,R,C,LFE,Ls,Rs,-,-,-,-,-,-,-,-,-,-".
        // Copied from a validated easyDCP package; the bare "51/L,R,C,LFE,Ls,Rs"
        // describes a 6-slot container that a Bv2.1 file does not have.
        if let width = request.soundChannelContainer {
            soundConfig = padSoundConfiguration(soundConfig, toChannels: width)
        }
        body += "              <meta:MainSoundConfiguration>\(xmlEscape(soundConfig))</meta:MainSoundConfiguration>\n"
        let sampleRate = meta.mainSoundSampleRateHz.flatMap { $0 > 0 ? $0 : nil } ?? 48000
        body += "              <meta:MainSoundSampleRate>\(sampleRate) 1</meta:MainSoundSampleRate>\n"
        body += "              <meta:MainPictureStoredArea>\n"
        body += "                <meta:Width>\(w)</meta:Width>\n"
        body += "                <meta:Height>\(h)</meta:Height>\n"
        body += "              </meta:MainPictureStoredArea>\n"
        // The active area is its own value; only when the composition does not
        // state one does it fall back to the stored raster.
        let activeW = meta.activePictureWidth ?? w
        let activeH = meta.activePictureHeight ?? h
        body += "              <meta:MainPictureActiveArea>\n"
        body += "                <meta:Width>\(activeW)</meta:Width>\n"
        body += "                <meta:Height>\(activeH)</meta:Height>\n"
        body += "              </meta:MainPictureActiveArea>\n"
        // The track's own language first, then any the composition adds —
        // each once, whatever the case it was typed in.
        var languages: [String] = []
        for language in [subtitleLanguage].compactMap({ $0 }) + meta.additionalSubtitleLanguages {
            let tag = language.trimmingCharacters(in: .whitespaces)
            guard !tag.isEmpty,
                  !languages.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame })
            else { continue }
            languages.append(tag)
        }
        if !languages.isEmpty {
            body += "              <meta:MainSubtitleLanguageList>\(xmlEscape(languages.joined(separator: " ")))</meta:MainSubtitleLanguageList>\n"
        }
        body += bv21ApplicationExtension(request: request)
        body += mcaSubDescriptorsElement(mcaSubDescriptorXML)
        return """
                  <meta:CompositionMetadataAsset xmlns:meta="\(ns)">
                    <Id>\(xmlEscape(compositionMetadataAssetID(request)))</Id>
                    <EditRate>\(editRate)</EditRate>
                    <IntrinsicDuration>\(duration)</IntrinsicDuration>
        \(body)          </meta:CompositionMetadataAsset>\n
        """
    }

    /// CompositionMetadataAsset/Id: the one the request carries — an in-place
    /// update rewrites the asset the package already had — or a new one for a
    /// new composition. The same rule as `contentVersionID`.
    static func compositionMetadataAssetID(_ request: Request) -> String {
        if let existing = request.compositionMetadataAssetID?
            .trimmingCharacters(in: .whitespacesAndNewlines), !existing.isEmpty {
            return existing
        }
        return "urn:uuid:\(UUID().uuidString.lowercased())"
    }

    /// Pad a `MainSoundConfiguration` out to the container's slot count.
    ///
    /// The element is "<group>/<slot>,<slot>,…" with one entry per channel of
    /// the sound track file, and `-` for a slot the mix does not use. A 5.1
    /// mix in the RDD 52 Table 3 container is therefore ten dashes long.
    static func padSoundConfiguration(_ config: String, toChannels width: Int) -> String {
        DCPSoundConfiguration.padded(config, toChannels: width)
    }

    /// RDD 52 §8.6.4: the `xs:any` extension point of the
    /// CompositionMetadataAsset carries one `MCASubDescriptors` element in
    /// namespace `http://isdcf.com/ns/cplmd/mca`, holding the ST 2001-1 XML
    /// of the sub-descriptors present in the main sound track file.
    ///
    /// The fragment is produced while those objects are attached to the MXF,
    /// not by re-deriving them: `MCALinkID` — the id tying each channel to its
    /// soundfield group — is minted per parse, so a second derivation would
    /// describe a different layout from the one in the file. §8.6.4 asks for a
    /// mirror, and this is the only way to get one that cannot drift.
    static func mcaSubDescriptorsElement(_ inner: String?) -> String {
        guard let inner, !inner.isEmpty else { return "" }
        // Two registries, not one. The sub-descriptor ELEMENTS are declared in
        // the 395 (AAF) registry; their PROPERTIES — InstanceID, MCATagSymbol,
        // MCALinkID … — are in the 335 registry. RDD 52's schema only names
        // the elements, so this split is invisible there; it came from
        // diffing an easyDCP-produced Bv2.1 package that passes validation.
        return """
                      <mca:MCASubDescriptors xmlns:mca="http://isdcf.com/ns/cplmd/mca" \
        xmlns:r0="http://www.smpte-ra.org/reg/395/2014/13/1/aaf" \
        xmlns:r1="http://www.smpte-ra.org/reg/335/2012">
        \(inner)          </mca:MCASubDescriptors>\n
        """
    }

    /// RDD 52 §8.6.3: the declaration that makes a package Bv2.1.
    ///
    /// Without it a DCP that satisfies every Bv2.1 constraint is still not a
    /// Bv2.1 package — easyDCP reports "'Application Profile' metadata
    /// extension missing" and fails the whole validation. It is the one
    /// element that turns compliance into a claim.
    ///
    /// The triple is exact and is mirrored from the reader's
    /// `declaresBv21Profile`, so what we write is by construction what we
    /// recognise on the way back in.
    static func bv21ApplicationExtension(request: Request) -> String {
        guard request.profile?.enforcesBv21 == true else { return "" }
        return """
                      <meta:ExtensionMetadataList>
                        <meta:ExtensionMetadata scope="http://isdcf.com/ns/cplmd/app">
                          <meta:Name>Application</meta:Name>
                          <meta:PropertyList>
                            <meta:Property>
                              <meta:Name>DCP Constraints Profile</meta:Name>
                              <meta:Value>SMPTE-RDD-52:2020-Bv2.1</meta:Value>
                            </meta:Property>
                          </meta:PropertyList>
                        </meta:ExtensionMetadata>
                      </meta:ExtensionMetadataList>\n
        """
    }

    /// The `PictureTrackFileAssetType` tail.
    ///
    /// `FrameRate` and `ScreenAspectRatio` are **required** children of
    /// `MainPicture` in ST 429-7, and both used to be written only `if let`.
    /// A reel whose picture came from a loose MXF carried neither, so the CPL
    /// was schema-invalid and the whole package failed validation:
    ///
    ///   easyDCP  "Element MainPicture: Missing child element(s). Expected is
    ///            (FrameRate)" — plus "picture track frame rates … not equal"
    ///            and "Frame rate (0/0) must match edit rate (24/1)".
    ///   ClairMeta same schema error, and "FrameRate metadata mismatch, CPL
    ///            claims None but MXF 24".
    ///
    /// The ref should always carry them now (the probe reads them and the pool
    /// hands them on), so the fallbacks below exist for refs assembled before
    /// that — a saved project, or any future path that forgets. None of them
    /// is a guess:
    ///
    ///   FrameRate    the file states it; failing that, a picture track file
    ///                that does not declare its own rate runs at its edit rate.
    ///   ScreenAspect the file states it; failing that, the composition's own
    ///                MainPictureStoredArea, which ST 429-2 already requires
    ///                every picture asset in the composition to agree with
    ///                ("Picture assets in a Composition shall have identical
    ///                characteristics" — the very check easyDCP failed here).
    ///
    /// Both are emitted unconditionally. `xmllint` against the 429-7 schema is
    /// what settled it: leaving the aspect optional simply moved the error from
    /// "Expected is (FrameRate)" to "Expected is (ScreenAspectRatio)".
    private static func pictureExtras(_ ref: DCPAssetRef, includeHash: Bool,
                                      metadata: CompositionMetadata?,
                                      interop: Bool = false) -> String {
        var extra = ""
        if includeHash, let hash = ref.hashB64 {
            extra += "            <Hash>\(xmlEscape(hash))</Hash>\n"
        }
        let probed = (ref.frameRateRaw == nil || ref.aspectRaw == nil)
            ? probedGeometry(ref) : nil
        let frameRate = ref.frameRateRaw
            ?? probed?.frameRate
            ?? "\(ref.editRateNum) \(ref.editRateDen)"
        extra += "            <FrameRate>\(xmlEscape(frameRate))</FrameRate>\n"
        var aspect = ref.aspectRaw ?? probed?.aspect
        if aspect == nil, let w = metadata?.pictureWidth, let h = metadata?.pictureHeight,
           w > 0, h > 0 {
            aspect = "\(w) \(h)"
        }
        // A decimal is what an InterOp package declared. For a SMPTE CPL the
        // file's own raster is the better source than the rounded decimal.
        if !interop, let declared = aspect, declared.split(separator: " ").count != 2,
           let real = probedGeometry(ref)?.aspect {
            aspect = real
        }
        if let aspect {
            let written = interop
                ? interopAspect(aspect)
                : smpteAspect(aspect, width: metadata?.pictureWidth, height: metadata?.pictureHeight)
            extra += "            <ScreenAspectRatio>\(xmlEscape(written))</ScreenAspectRatio>\n"
        }
        return extra
    }

    /// The other direction: a reference read from an InterOp package carries
    /// the decimal ("2.39"), and ST 429-7 takes a rational. Written as it
    /// came, an InterOp package exported as SMPTE failed its CPL schema on
    /// every reel. The raster is used when it is known; otherwise the decimal
    /// is expressed over 100, which is the same ratio.
    static func smpteAspect(_ raw: String, width: Int?, height: Int?) -> String {
        let parts = raw.split(whereSeparator: { $0 == " " || $0 == "/" || $0 == ":" })
        if parts.count == 2, Int(parts[0]) != nil, Int(parts[1]) != nil {
            return "\(parts[0]) \(parts[1])"
        }
        if let width, let height, width > 0, height > 0 { return "\(width) \(height)" }
        if let d = Double(raw.trimmingCharacters(in: .whitespaces)), d > 0 {
            return "\(Int((d * 100).rounded())) 100"
        }
        return raw
    }

    /// The InterOp CPL types ScreenAspectRatio as `xs:decimal` ("2.39"), where
    /// ST 429-7 takes a rational ("2048 858"). Writing the SMPTE form into an
    /// InterOp CPL fails its schema (ClairMeta: "'2048 858' is not a valid
    /// value of the atomic type 'xs:decimal'"). Two decimals, as InterOp
    /// packages write it: 2048×858 → 2.39, 1998×1080 → 1.85, 2048×1080 → 1.90.
    static func interopAspect(_ raw: String) -> String {
        let parts = raw.split(whereSeparator: { $0 == " " || $0 == "/" || $0 == ":" })
            .compactMap { Double($0) }
        if parts.count == 2, parts[1] > 0 {
            return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), parts[0] / parts[1])
        }
        if let d = Double(raw.trimmingCharacters(in: .whitespaces)) {
            return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), d)
        }
        return raw
    }

    /// Last-resort read of a picture file's own geometry. Only reached when
    /// the ref arrived without it; asdcp-info reads the header partition, not
    /// the essence, so this costs milliseconds even on a 62 GB track file.
    private static func probedGeometry(_ ref: DCPAssetRef)
        -> (aspect: String?, frameRate: String?)? {
        guard ref.kind == .picture, let path = ref.filePath,
              FileManager.default.fileExists(atPath: path),
              let probe = try? MXFProbe.probe(url: URL(fileURLWithPath: path))
        else { return nil }
        return (probe.aspectRaw, probe.frameRateRaw)
    }

    /// The whole `SoundTrackFileAssetType` tail — KeyId, Hash, Language, in
    /// schema order.
    ///
    /// It owns KeyId rather than leaving it to a separate `keyIdOnly` call,
    /// because two of the three MainSound call sites are the silent-track ones
    /// and composing the tail by hand at each is how one of them would end up
    /// without a KeyId on an encrypted asset — which 429-7 requires.
    private static func soundExtras(_ ref: DCPAssetRef, includeHash: Bool) -> String {
        var extra = ""
        if let keyID = ref.keyID {
            extra += "            <KeyId>urn:uuid:\(keyID.uuidString.lowercased())</KeyId>\n"
        }
        if includeHash, let hash = ref.hashB64 {
            extra += "            <Hash>\(xmlEscape(hash))</Hash>\n"
        }
        return extra + languageElement(ref)
    }

    /// `<Language>`, last in the sequence — or "".
    ///
    /// Only `SoundTrackFileAssetType` and `SubtitleTrackFileAssetType` extend
    /// `TrackFileAssetType` with it (429-7 and the InterOp CPL agree);
    /// `PictureTrackFileAssetType` does not, so this must never be appended to
    /// a picture asset. Callers name the asset kind, which is why this is a
    /// separate helper rather than folded into `assetXML`.
    ///
    /// The reader has always parsed `Language` and the reel editor displays it,
    /// but no writer emitted it: an imported OV declaring `<Language>it</Language>`
    /// came back out silent, and the sound MXF's own MCA
    /// `RFC5646SpokenLanguage` then described a language the CPL did not.
    ///
    /// Filtered against the `xs:language` lexical space. A tag the schema would
    /// reject turns a missing optional element into an invalid CPL, which is
    /// strictly worse than the omission it replaces.
    private static func languageElement(_ ref: DCPAssetRef) -> String {
        guard let tag = ref.language?.trimmingCharacters(in: .whitespacesAndNewlines),
              !tag.isEmpty, isXMLLanguageTag(tag) else { return "" }
        return "            <Language>\(xmlEscape(tag))</Language>\n"
    }

    /// `xs:language` is `[a-zA-Z]{1,8}(-[a-zA-Z0-9]{1,8})*` — RFC 5646's shape,
    /// which admits ISO 639-3 tags ("arq") and regions ("pt-BR") alike.
    static func isXMLLanguageTag(_ tag: String) -> Bool {
        let parts = tag.split(separator: "-", omittingEmptySubsequences: false)
        guard let first = parts.first,
              (1...8).contains(first.count),
              first.allSatisfy({ $0.isASCII && $0.isLetter }) else { return false }
        return parts.dropFirst().allSatisfy { part in
            (1...8).contains(part.count)
                && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
    }

    /// KeyId + Hash + Language, for a subtitle asset.
    private static func subtitleExtras(_ ref: DCPAssetRef) -> String {
        keyIdExtra(ref) + languageElement(ref)
    }

    /// Just the KeyId element (schema position: right after Duration, before
    /// Hash) — for a picture asset, whose tail continues in `pictureExtras`.
    /// Sound and subtitle assets get theirs from `soundExtras`/`subtitleExtras`.
    private static func keyIdOnly(_ ref: DCPAssetRef) -> String {
        guard let keyID = ref.keyID else { return "" }
        return "            <KeyId>urn:uuid:\(keyID.uuidString.lowercased())</KeyId>\n"
    }

    /// KeyId + Hash for a generated asset. SMPTE 429-7 REQUIRES a Hash on an
    /// encrypted asset (EasyDCP: "Hash element is required if track is
    /// encrypted"); KeyId precedes Hash in the asset schema.
    private static func keyIdExtra(_ ref: DCPAssetRef) -> String {
        var s = ""
        if let keyID = ref.keyID {
            s += "            <KeyId>urn:uuid:\(keyID.uuidString.lowercased())</KeyId>\n"
        }
        if let hash = ref.hashB64 {
            s += "            <Hash>\(xmlEscape(hash))</Hash>\n"
        }
        return s
    }

    /// Streaming SHA-1 (base64) of a file on disk — the DCP asset hash.
    /// `progress`, when given, hears the fraction read every 64 MB.
    static func fileHashB64(_ url: URL, progress: ((Double) -> Void)? = nil) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let total = progress == nil ? 0
            : ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0)
        var done: Int64 = 0
        var chunks = 0
        var hasher = Insecure.SHA1()
        // autoreleasepool per chunk: FileHandle's reads are autoreleased
        // Objective-C objects, and a background export has no runloop to
        // drain them — hashing a 100 GB picture MXF otherwise retains every
        // 8 MB chunk until the system swaps itself to a standstill.
        while let chunk = try autoreleasepool(invoking: {
            try handle.read(upToCount: 8 * 1024 * 1024)
        }), !chunk.isEmpty {
            try throwIfCancelled()
            hasher.update(data: chunk)
            done += Int64(chunk.count)
            chunks += 1
            if let progress, total > 0, chunks % 8 == 0 {
                progress(min(1, Double(done) / Double(total)))
            }
        }
        return Data(hasher.finalize()).base64EncodedString()
    }

    // MARK: Timed-text rewrap

    /// One rewrapped timed-text asset: the packaged file, its CPL ref, and
    /// the encryption key id when the package is being encrypted.
    private struct RewrappedSubtitle {
        let file: PackagedFile
        let ref: DCPAssetRef
        let hashB64: String
        let keyID: UUID?
    }

    /// Rewraps a referenced 429-5 subtitle MXF around its own document:
    /// fresh track-file and resource UUIDs, `<IssueDate>` refreshed to UTC
    /// now, `<ReelNumber>` set to the reel it lands on. The document's cues,
    /// layout and resources travel byte-preserved — only the container and
    /// those three metadata fields change.
    ///
    /// Nil when the rewrap cannot be done faithfully: the file is encrypted
    /// and no content key is at hand, the document's `<Id>` is unreadable
    /// (ST 429-5 coherence could not be re-established), or a resource the
    /// document references is not in the container under that ID — guessing
    /// a font's UUID is worse than copying the file.
    private static func rewrapTimedTextSubtitle(
        mxf: URL, reelIndex: Int, versionIndex: Int, duration: Int,
        annotation: String, request: Request, encrypting: Bool, scratch: URL,
        contentKeys: inout [(keyID: UUID, keyHex: String)],
        keyTypeByKeyID: inout [UUID: String]
    ) throws -> RewrappedSubtitle? {
        guard let resources = try? MXFKLVReader.extractTimedTextResources(from: mxf),
              let text = String(data: resources.xml, encoding: .utf8) else { return nil }

        // Each resource is fetched by the ID the document references it by,
        // through asdcplib's own reader — the descriptor's resource list binds
        // every AncillaryResourceID to its stream. Pairing references in
        // document order with clips in file order assumed the two orders
        // agree, which nothing requires: a writer that stored the font after
        // the PNGs would have put PNG bytes under the font's UUID. A reference
        // the file cannot resolve means copying the file, not guessing.
        var seen = Set<UUID>()
        let references = resourceReferences(in: text).filter { seen.insert($0.uuid).inserted }
        guard let resourceData = try? SMPTEMXFWriter.readTimedTextResources(
                mxf, ids: references.map(\.uuid), scratch: scratch) else { return nil }

        let subtitleUUID = UUID()
        let resourceUUID = UUID()
        var patched = text
        guard let withID = replacingFirstElement(patched, "Id",
                "urn:uuid:\(resourceUUID.uuidString.lowercased())") else { return nil }
        patched = withID
        if let d = replacingFirstElement(patched, "IssueDate", isoDate()) { patched = d }
        if let r = replacingFirstElement(patched, "ReelNumber", "\(reelIndex + 1)") { patched = r }

        var fonts: [SMPTEMXFWriter.FontResource] = []
        for reference in references {
            guard let data = resourceData[reference.uuid] else { return nil }
            let url = scratch.appendingPathComponent(
                "res-\(reference.uuid.uuidString.lowercased()).\(reference.isPNG ? "png" : "otf")")
            try data.write(to: url)
            fonts.append(SMPTEMXFWriter.FontResource(uuid: reference.uuid,
                                                     fileURL: url, isPNG: reference.isPNG))
        }

        let patchedData = Data(patched.utf8)
        let namespace = subtitleRootNamespace(patchedData)
            ?? "http://www.smpte-ra.org/schemas/428-7/2014/DCST"
        let language = firstElementText(patched, "Language") ?? "en"
        let editRate = Int(request.frameRate.value.rounded())

        let mxfURL = scratch.appendingPathComponent("sub_v\(versionIndex + 1)_r\(reelIndex + 1)_rewrap.mxf")
        var subCrypto: SMPTEMXFWriter.Crypto? = nil
        if encrypting {
            let c = SMPTEMXFWriter.Crypto.random()
            subCrypto = c
            contentKeys.append((c.keyID, c.keyHex))
            keyTypeByKeyID[c.keyID] = "MDSK"
        }
        try SMPTEMXFWriter.writeTimedText(
            xml: patchedData,
            assetUUID: subtitleUUID,
            resourceUUID: resourceUUID,
            editRateNum: editRate,
            containerDuration: duration,
            namespaceName: namespace,
            languageTag: language,
            fonts: fonts,
            crypto: subCrypto,
            to: mxfURL)

        let hash = try Self.fileHashB64(mxfURL)
        let profile = StandardProfile.profile(for: request.standard)
        let name = "\(subtitleUUID.uuidString.lowercased())_sub.mxf"
        let file = PackagedFile(uuid: subtitleUUID, filename: name,
                                data: nil, sourceURL: mxfURL, knownHash: hash,
                                mimeType: profile.subtitleMIME,
                                annotation: annotation)
        var ref = DCPAssetRef(
            uuid: subtitleUUID, kind: .subtitle,
            editRateNum: editRate, editRateDen: 1,
            intrinsicDuration: duration, entryPoint: 0, duration: duration,
            // The same tag the MXF descriptor is given above, taken from the
            // timed-text document itself — so the CPL, the MXF and the document
            // cannot disagree about what language this reel is in.
            language: language,
            annotation: annotation)
        ref.hashB64 = hash
        ref.keyID = subCrypto?.keyID
        return RewrappedSubtitle(file: file, ref: ref, hashB64: hash, keyID: subCrypto?.keyID)
    }

    /// Every ancillary resource the document references, in document order.
    /// A `<LoadFont …>urn:uuid:…</LoadFont>` reference is a font; any other
    /// referenced urn:uuid (an Image reference) is a PNG. The document's own
    /// `<Id>` names the document, not a resource, and is skipped.
    private static func resourceReferences(in xml: String) -> [(uuid: UUID, isPNG: Bool)] {
        let urn = #"urn:uuid:[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}"#
        let full = NSRange(xml.startIndex..., in: xml)
        guard let allRE = try? NSRegularExpression(pattern: urn),
              let fontRE = try? NSRegularExpression(
                pattern: #"<LoadFont\b[^>]*>\s*("# + urn + #")\s*</LoadFont>"#) else { return [] }
        let ns = xml as NSString
        let fontURNs = Set(fontRE.matches(in: xml, range: full).map {
            ns.substring(with: $0.range(at: 1)).lowercased()
        })
        let docID = firstElementText(xml, "Id")?.lowercased()
        var out: [(uuid: UUID, isPNG: Bool)] = []
        for match in allRE.matches(in: xml, range: full) {
            let raw = ns.substring(with: match.range).lowercased()
            guard raw != docID,
                  let uuid = UUID(uuidString: String(raw.dropFirst("urn:uuid:".count))) else { continue }
            out.append((uuid, !fontURNs.contains(raw)))
        }
        return out
    }

    /// The text of the first `<element>…</element>`, nil when absent.
    private static func firstElementText(_ xml: String, _ element: String) -> String? {
        guard let open = xml.range(of: "<\(element)>"),
              let close = xml[open.upperBound...].range(of: "</\(element)>") else { return nil }
        let value = xml[open.upperBound..<close.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// Replaces the text of the first `<element>…</element>`, nil when absent.
    private static func replacingFirstElement(_ xml: String, _ element: String,
                                              _ value: String) -> String? {
        guard let open = xml.range(of: "<\(element)>"),
              let close = xml[open.upperBound...].range(of: "</\(element)>") else { return nil }
        return xml.replacingCharacters(in: open.upperBound..<close.lowerBound, with: value)
    }

    /// Sequence order per schema: Id, AnnotationText, EditRate,
    /// IntrinsicDuration, EntryPoint, Duration, then type-specific extras.
    private static func assetXML(_ tag: String, ref: DCPAssetRef, extra: String) -> String {
        var xml = """
                  <\(tag)>
                    <Id>urn:uuid:\(ref.uuid.uuidString.lowercased())</Id>
        """
        if let annotation = ref.annotation {
            xml += "\n            <AnnotationText>\(xmlEscape(annotation))</AnnotationText>"
        }
        xml += """
        \n            <EditRate>\(ref.editRateNum) \(ref.editRateDen)</EditRate>
                    <IntrinsicDuration>\(ref.intrinsicDuration)</IntrinsicDuration>
                    <EntryPoint>\(ref.entryPoint)</EntryPoint>
                    <Duration>\(ref.duration)</Duration>\n
        """
        xml += extra
        xml += "          </\(tag)>\n"
        return xml
    }

    // MARK: PKL

    /// The PKL AnnotationText. RDD 52 §9.1: it **shall be present**, and
    /// shall equal the CPL's ContentTitleText when the PKL carries just one.
    ///
    /// This used to be omitted for a multi-CPL package, chosen to avoid
    /// ClairMeta's "annotation does not match the CPL title" warning — no
    /// annotation can equal three different titles at once. easyDCP then
    /// failed the package outright: "'Annotation Text' of PKL is empty."
    ///
    /// Present wins, but present *what* matters. ClairMeta checks that every
    /// CPL's ContentTitleText *starts with* the PKL AnnotationText in a
    /// multi-CPL package ("common denominator"), and `request.packageName`
    /// fails that the moment the folder name differs from the titles — a
    /// package named with the ISDCF "XX" language wildcard next to FR-EN /
    /// FR-DE CPLs is the stock example. The common part of the CPL titles
    /// passes by construction and still reads as the package's name, which is
    /// all the standard asks of the field.
    ///
    /// The single-CPL case returns the CPL's own title: the one case the
    /// standard constrains to an exact match, and the one ClairMeta compares
    /// for equality.
    static func pklAnnotation(_ request: Request) -> String? {
        let titles = request.versions.map(\.cplName)
        guard let first = titles.first else { return request.packageName }
        guard titles.count > 1 else { return first }
        return commonDenominator(of: titles) ?? request.packageName
    }

    /// What several titles have in common, ended where a name can end.
    ///
    /// The longest common prefix alone stops wherever the titles happen to
    /// part: `Film_SHR_S_EN-XX…` and `Film_SHR_S_EN-EN…` share `Film_SHR_S_EN-`,
    /// and a PKL annotated with a name that ends on a hyphen reads as a
    /// truncated one — which is how it looked in a QC report, quoted in a
    /// warning. So a prefix that stops inside a word is taken back to the
    /// separator before it, and separators left hanging at the end are
    /// dropped: `Film_SHR_S_EN`. Still a prefix of every title, so still the
    /// common denominator ClairMeta asks for.
    ///
    /// nil when the titles share nothing.
    static func commonDenominator(of titles: [String]) -> String? {
        guard var prefix = titles.first else { return nil }
        for title in titles.dropFirst() {
            prefix = String(prefix.commonPrefix(with: title))
            if prefix.isEmpty { return nil }
        }
        let separators: Set<Character> = ["_", "-", " "]
        // Inside a word: the prefix ends on a letter or a digit, and some
        // title goes on with another.
        let endsOnSeparator = prefix.last.map(separators.contains) ?? true
        let cutsAWord = !endsOnSeparator && titles.contains { title in
            guard title.count > prefix.count else { return false }
            return !separators.contains(title[title.index(title.startIndex, offsetBy: prefix.count)])
        }
        var tidy = prefix
        if cutsAWord, let boundary = tidy.lastIndex(where: separators.contains) {
            tidy = String(tidy[..<boundary])
        }
        while let last = tidy.last, separators.contains(last) { tidy.removeLast() }
        // Titles that part inside their first word ("FilmA…", "FilmB…") have
        // no boundary to go back to; what they share is still better than the
        // folder name, which ClairMeta would not accept.
        return tidy.isEmpty ? prefix : tidy
    }

    /// True when the CPLs name a track file this package does not ship — which
    /// is the definition of a Version File (or an Asset Package), whatever the
    /// export UI called it.
    ///
    /// SMPTE 429-2 §8.4 makes `GroupId` mandatory for exactly those and
    /// pointless for a complete package, and easyDCP checks it ("GroupId is
    /// required for VF or Asset Package"). Deriving the answer from the shipped
    /// file list rather than from `mediaMode` means the PKL cannot claim to be
    /// complete while referencing assets that live somewhere else: only
    /// `picture` and `sound` can come from a source composition, everything
    /// else a CPL names is written by this run.
    static func referencesUnshippedAssets(_ request: Request,
                                          files: [PackagedFile]) -> Bool {
        guard let source = request.sourceComposition else { return false }
        let shipped = Set(files.map(\.uuid))
        return source.reels
            .flatMap { [$0.picture, $0.sound].compactMap { $0 } }
            .contains { !shipped.contains($0.uuid) }
    }

    /// The `GroupId` element, or "" — it goes between `Creator` and
    /// `AssetList`, the one slot the 429-8 sequence allows.
    ///
    /// SMPTE only. The InterOp PKL schema has no such element, so emitting it
    /// there would trade a missing-GroupId error for a schema-invalid PKL.
    private static func groupIdElement(_ request: Request,
                                       files: [PackagedFile]) -> String {
        guard request.standard == .smpte,
              referencesUnshippedAssets(request, files: files) else { return "" }
        return "  <GroupId>urn:uuid:\(UUID().uuidString.lowercased())</GroupId>\n"
    }

    private static func buildPKL(request: Request, pklUUID: UUID,
                                 files: [PackagedFile]) -> String {
        var assets = ""
        for file in files {
            let hash = (try? file.hashB64()) ?? ""
            assets += """
                <Asset>
                  <Id>urn:uuid:\(file.uuid.uuidString.lowercased())</Id>
                  <AnnotationText>\(xmlEscape(file.annotation))</AnnotationText>
                  <Hash>\(hash)</Hash>
                  <Size>\(file.size)</Size>
                  <Type>\(xmlEscape(file.mimeType))</Type>
                  <OriginalFileName>\(xmlEscape((file.filename as NSString).lastPathComponent))</OriginalFileName>
                </Asset>\n
            """
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="no"?>
        <PackingList xmlns="\(StandardProfile.profile(for: request.standard).nsPKL)">
          <Id>urn:uuid:\(pklUUID.uuidString.lowercased())</Id>
        \(pklAnnotation(request).map { "  <AnnotationText>\(xmlEscape($0))</AnnotationText>\n" } ?? "")  <IssueDate>\(isoDate())</IssueDate>
          <Issuer>\(xmlEscape(request.issuer))</Issuer>
          <Creator>\(xmlEscape(DCPCreator.current))</Creator>
        \(groupIdElement(request, files: files))  <AssetList>
        \(assets)  </AssetList>
        </PackingList>
        """
    }

    // MARK: ASSETMAP

    private static func buildAssetMap(request: Request, files: [PackagedFile],
                                      pkl: PackagedFile) -> String {
        var assets = ""
        func entry(_ file: PackagedFile, isPKL: Bool) -> String {
            """
                <Asset>
                  <Id>urn:uuid:\(file.uuid.uuidString.lowercased())</Id>
            \(isPKL ? "      <PackingList>true</PackingList>\n" : "")      <ChunkList>
                    <Chunk>
                      <Path>\(xmlEscape(file.filename))</Path>
                      <VolumeIndex>1</VolumeIndex>
                      <Offset>0</Offset>
                      <Length>\(file.size)</Length>
                    </Chunk>
                  </ChunkList>
                </Asset>\n
            """
        }
        assets += entry(pkl, isPKL: true)
        for file in files { assets += entry(file, isPKL: false) }
        // Header order differs per standard: SMPTE 429-9 requires Creator
        // BEFORE VolumeCount (EasyDCP schema-validates this); InterOp keeps
        // the historical PROTO-ASDCP order.
        let header = request.standard == .smpte
            ? """
              <Creator>\(xmlEscape(DCPCreator.current))</Creator>
              <VolumeCount>1</VolumeCount>
              <IssueDate>\(isoDate())</IssueDate>
              <Issuer>\(xmlEscape(request.issuer))</Issuer>
            """
            : """
              <VolumeCount>1</VolumeCount>
              <IssueDate>\(isoDate())</IssueDate>
              <Issuer>\(xmlEscape(request.issuer))</Issuer>
              <Creator>\(xmlEscape(DCPCreator.current))</Creator>
            """
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="no"?>
        <AssetMap xmlns="\(StandardProfile.profile(for: request.standard).nsAM)">
          <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id>
          <AnnotationText>\(xmlEscape(request.packageName))</AnnotationText>
        \(header)  <AssetList>
        \(assets)  </AssetList>
        </AssetMap>
        """
    }

    // MARK: Small helpers

    static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func shortID(_ uuid: UUID) -> String {
        String(uuid.uuidString.lowercased().prefix(8))
    }

    /// UTC with a numeric `+00:00` zone — see `DCPIssueDate` for why not `Z`.
    private static func isoDate() -> String {
        DCPIssueDate.string()
    }
}
