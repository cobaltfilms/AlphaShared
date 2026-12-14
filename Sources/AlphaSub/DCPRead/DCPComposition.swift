import Foundation
import AlphaSubCore
import AlphaSubDCPNaming

// MARK: - DCP composition model
//
// The reel/asset graph of a DCP composition — parsed from an imported CPL
// or assembled for export. Shared by the package reader and writer.

public enum DCPAssetKind: String, Codable, Sendable, Equatable {
    case picture, sound, subtitle
}

/// One asset reference inside a reel. `fileURL == nil` means the asset lives
/// in another package (OV-referenced from a VF) — it appears in the CPL but
/// not in this package's ASSETMAP/PKL.
/// Colour signalling read from a picture asset's essence descriptor (SMPTE
/// 377-1 GenericPictureEssenceDescriptor) or from the CPL's ST 429-16
/// CompositionMetadataAsset.
///
/// Stored as the registry's short names rather than raw ULs so the values are
/// readable in a project file and stable if the UL table grows. Everything is
/// optional: an asset may declare none of it, and a composition authored from
/// scratch declares none of it either.
public struct DCPColorMetadata: Codable, Sendable, Equatable {
    /// e.g. "SMPTE_428_1" (DCDM), "ITU_R_709_2", "P3_D65", "ITU_R_2020".
    public var primaries: String?
    /// e.g. "SMPTE_428_1", "ITU_R_709_2", "SMPTE_ST_2084_PQ", "ITU_R_2100_HLG".
    public var transferCharacteristic: String?
    /// Coding equations, e.g. "ITU_R_709_2". Moot for RGB/XYZ essence but the
    /// descriptor carries it, so it round-trips.
    public var codingEquations: String?
    /// Black and white code values from the descriptor. For 12-bit DCDM these
    /// are 0 and 4095 (full range); a narrow-range asset says 256 and 3760.
    public var componentMinRef: Int?
    public var componentMaxRef: Int?

    // SMPTE ST 2086 mastering display colour volume. Parsed and round-tripped
    // when present; nothing generates it yet (HDR is out of scope for v1).
    public var masteringDisplayPrimaries: String?
    public var masteringDisplayWhitePointChromaticity: String?
    public var masteringDisplayMaximumLuminance: Int?
    public var masteringDisplayMinimumLuminance: Int?
    public var maxCLL: Int?
    public var maxFALL: Int?

    public init(primaries: String? = nil, transferCharacteristic: String? = nil,
                codingEquations: String? = nil,
                componentMinRef: Int? = nil, componentMaxRef: Int? = nil,
                masteringDisplayPrimaries: String? = nil,
                masteringDisplayWhitePointChromaticity: String? = nil,
                masteringDisplayMaximumLuminance: Int? = nil,
                masteringDisplayMinimumLuminance: Int? = nil,
                maxCLL: Int? = nil, maxFALL: Int? = nil) {
        self.primaries = primaries
        self.transferCharacteristic = transferCharacteristic
        self.codingEquations = codingEquations
        self.componentMinRef = componentMinRef
        self.componentMaxRef = componentMaxRef
        self.masteringDisplayPrimaries = masteringDisplayPrimaries
        self.masteringDisplayWhitePointChromaticity = masteringDisplayWhitePointChromaticity
        self.masteringDisplayMaximumLuminance = masteringDisplayMaximumLuminance
        self.masteringDisplayMinimumLuminance = masteringDisplayMinimumLuminance
        self.maxCLL = maxCLL
        self.maxFALL = maxFALL
    }

    /// True when nothing at all was declared — the common case for a
    /// composition built in the reel editor.
    public var isEmpty: Bool {
        self == DCPColorMetadata()
    }

    /// Whether the code values span the full quantisation range. nil when the
    /// descriptor did not say. `bitDepth` is the essence component depth.
    public func isFullRange(bitDepth: Int) -> Bool? {
        guard let componentMinRef, let componentMaxRef else { return nil }
        return componentMinRef == 0 && componentMaxRef == (1 << bitDepth) - 1
    }

    /// True when the asset declares the DCDM's own colour signalling — the
    /// expected answer for any conformant DCP picture track.
    public var isDCDM: Bool {
        primaries == "SMPTE_428_1" && transferCharacteristic == "SMPTE_428_1"
    }
}

public struct DCPAssetRef: Codable, Sendable, Equatable {
    public var uuid: UUID
    public var kind: DCPAssetKind
    /// Edit units per second, numerator/denominator ("24 1").
    public var editRateNum: Int
    public var editRateDen: Int
    public var intrinsicDuration: Int
    public var entryPoint: Int
    public var duration: Int
    public var language: String?
    public var annotation: String?
    /// Encrypted assets carry a KeyId in the CPL — import refuses these (v1).
    public var keyID: UUID?
    /// Absolute path of the asset file (nil = OV-referenced).
    public var filePath: String?
    /// Original relative path from the ASSETMAP (kept for VF references).
    public var packagePath: String?
    /// Subtitle-only: when set, this slot's content is authored from a project
    /// `Track` (identified by its `id`) rather than an MXF/XML file on disk.
    /// The export generates the reel's subtitle from that track (sliced to the
    /// reel's time window). Mutually exclusive with `filePath` in practice —
    /// a project-sourced subtitle has no on-disk file yet.
    public var sourceTrackID: UUID?
    /// Backing store for `isAuthored`. Optional so projects serialized before
    /// this field existed decode as absent (→ false) instead of throwing
    /// `keyNotFound` — a non-optional Bool with a default still fails to decode.
    public var isAuthoredFlag: Bool?
    /// Subtitle-only: true when the user assigned this slot in the reel editor
    /// (project track / new empty / referenced MXF), as opposed to a subtitle
    /// asset parsed from an imported source CPL. Only *authored* subtitles
    /// drive the composition-based export; imported ones stay display-only so
    /// the ordinary VF flow (import an OV, add new subtitle tracks) is intact.
    public var isAuthored: Bool {
        get { isAuthoredFlag ?? false }
        set { isAuthoredFlag = newValue }
    }
    /// Raw CPL attributes preserved verbatim for VF re-emission
    /// (picture: FrameRate "24 1", ScreenAspectRatio "1.85"/"1998 1080").
    public var frameRateRaw: String?
    public var aspectRaw: String?
    /// base64 SHA-1 from the source package's PKL/CPL — lets copy-mode OV
    /// exports reuse the hash instead of re-hashing multi-GB MXFs.
    public var hashB64: String?
    /// Colour signalling from this asset's essence descriptor (picture only).
    /// Optional so projects serialized before it existed decode as nil.
    public var color: DCPColorMetadata?

    public init(uuid: UUID = UUID(), kind: DCPAssetKind,
                editRateNum: Int, editRateDen: Int = 1,
                intrinsicDuration: Int, entryPoint: Int = 0, duration: Int,
                language: String? = nil, annotation: String? = nil,
                keyID: UUID? = nil, filePath: String? = nil, packagePath: String? = nil) {
        self.uuid = uuid
        self.kind = kind
        self.editRateNum = editRateNum
        self.editRateDen = editRateDen
        self.intrinsicDuration = intrinsicDuration
        self.entryPoint = entryPoint
        self.duration = duration
        self.language = language
        self.annotation = annotation
        self.keyID = keyID
        self.filePath = filePath
        self.packagePath = packagePath
    }

    public var editRateSeconds: Double {
        editRateDen > 0 ? Double(editRateNum) / Double(editRateDen) : 24
    }

    /// Where a subtitle slot's content comes from at export time.
    public enum SubtitleSource: Equatable {
        /// Authored from a project track (its `id`).
        case projectTrack(UUID)
        /// An existing subtitle file on disk (SMPTE MXF), copied verbatim.
        case file(String)
        /// A slot with neither — a placeholder with no renderable content.
        case unset
    }

    /// The subtitle source for this ref (only meaningful when `kind == .subtitle`).
    public var subtitleSource: SubtitleSource {
        if let trackID = sourceTrackID { return .projectTrack(trackID) }
        if let path = filePath, !path.isEmpty { return .file(path) }
        return .unset
    }

    /// True when this subtitle slot was authored in the reel editor and should
    /// therefore drive the composition-based export. A project-sourced subtitle
    /// (`sourceTrackID`, from "Import from Project" / "New Empty Subtitle") is
    /// inherently authored — an imported CPL never carries a `sourceTrackID`.
    /// A referenced MXF is authored only when explicitly flagged (imported
    /// subtitle MXFs are not), so those still rely on `isAuthored`.
    public var isReelEditorSubtitle: Bool {
        sourceTrackID != nil || isAuthored
    }

    /// Builds a subtitle ref that draws its content from a project track.
    /// `duration` is the reel's length in edit units (governs the CPL entry).
    public static func projectSubtitle(trackID: UUID,
                                       editRateNum: Int, editRateDen: Int = 1,
                                       duration: Int,
                                       language: String? = nil,
                                       annotation: String? = nil) -> DCPAssetRef {
        var ref = DCPAssetRef(uuid: UUID(), kind: .subtitle,
                              editRateNum: editRateNum, editRateDen: editRateDen,
                              intrinsicDuration: duration, entryPoint: 0,
                              duration: duration,
                              language: language, annotation: annotation)
        ref.sourceTrackID = trackID
        ref.isAuthored = true
        return ref
    }
}

public struct DCPReel: Codable, Sendable, Equatable {
    public var uuid: UUID
    public var picture: DCPAssetRef?
    public var sound: DCPAssetRef?
    public var subtitle: DCPAssetRef?

    /// ST 429-7 `MainMarkers`, when the CPL carried one.
    ///
    /// A plain list rather than a `DCPMarkerSet`: the set carries a
    /// composition id and a reel index, which a reel already knows about
    /// itself — storing them again is two sources of truth for where a marker
    /// lives, and they can disagree after a reel move.
    ///
    /// Not a `DCPAssetRef` either, because `MarkerAssetType` extends
    /// `GenericAssetType`, not `TrackFileAssetType`: there is no file, no hash
    /// and no key behind it.
    ///
    /// **Optional, not a defaulted array.** A non-optional property with a
    /// default still throws `keyNotFound` against JSON written before it
    /// existed, so every project saved so far would fail to open. `nil` and
    /// `[]` mean the same thing to every reader of this field.
    public var markers: [DCPMarker]?

    public init(uuid: UUID = UUID(), picture: DCPAssetRef? = nil,
                sound: DCPAssetRef? = nil, subtitle: DCPAssetRef? = nil,
                markers: [DCPMarker]? = nil) {
        self.uuid = uuid
        self.picture = picture
        self.sound = sound
        self.subtitle = subtitle
        self.markers = markers
    }

    /// Reel duration in edit units: the picture governs; subtitle-only
    /// reels fall back to whatever asset exists.
    public var durationEditUnits: Int {
        picture?.duration ?? sound?.duration ?? subtitle?.duration ?? 0
    }
}

/// ST 429-16 CompositionMetadataAsset fields parsed from an imported CPL,
/// plus the 429-7 ContentVersion / RatingList (both standards) and the
/// RDD 52 §8.6.3 Bv2.1 declaration.
///
/// Every field is OPTIONAL: nil means "the CPL did not say", never "the
/// default" (RDD 52 §8.6.1 omission semantics are export-visible — a re-export
/// must omit what the source omitted, not fill it with a guessed value).
public struct DCPCompositionMetadata: Codable, Sendable, Equatable {
    /// One 429-7 RatingList entry: the issuing agency and its label.
    public struct Rating: Codable, Sendable, Equatable {
        public var agency: String
        public var rating: String

        public init(agency: String, rating: String) {
            self.agency = agency
            self.rating = rating
        }
    }

    // 429-7 ContentVersion (SMPTE and InterOp).
    public var contentVersionId: String?
    public var contentVersionLabelText: String?

    // ST 429-16 CompositionMetadataAsset (SMPTE only).
    /// The asset's own `<Id>`, verbatim (`urn:uuid:…`). Kept so that a CPL
    /// rewritten in place describes the same asset it did before: the writer
    /// minted a new one on every update, which is a change no one made.
    /// Declared with a default so the memberwise init keeps its signature.
    public var compositionMetadataAssetId: String? = nil
    /// The film's title in plain language. Not the CPL's ContentTitleText,
    /// which is usually the DCNC name: a reader that kept only that one made
    /// every in-place update replace the film's plain title with the package name.
    /// Declared with a default so the memberwise init keeps its signature.
    public var fullContentTitleText: String? = nil
    public var releaseTerritory: String?
    public var chain: String?
    public var distributor: String?
    public var facility: String?
    /// Luminance magnitude; `luminanceUnits` carries the units attribute
    /// (e.g. "foot-lambert"). Either side may be present without the other.
    public var luminanceValue: Double?
    public var luminanceUnits: String?
    /// e.g. "51/L,R,C,LFE,Ls,Rs" or "20/L,R".
    public var mainSoundConfiguration: String?
    /// First component of "48000 1", in Hz.
    public var mainSoundSampleRateHz: Int?
    public var mainPictureStoredWidth: Int?
    public var mainPictureStoredHeight: Int?
    public var mainPictureActiveWidth: Int?
    public var mainPictureActiveHeight: Int?
    /// Raw aspect token as written ("1.85", "1998 1080", …).
    public var mainPictureActiveAspectRatio: String?
    public var versionNumber: Int?
    /// 429-7 RatingList. nil = the CPL carried no RatingList at all; an empty
    /// array means it declared `<RatingList/>` (explicitly no ratings).
    public var ratings: [Rating]?
    /// Language tokens from MainSubtitleLanguageList ("fr nl" → ["fr", "nl"]).
    public var mainSubtitleLanguageList: [String]?
    /// True when the exact ExtensionMetadata triple of RDD 52 §8.6.3 is
    /// present: scope "http://isdcf.com/ns/cplmd/app", Name "Application",
    /// property "DCP Constraints Profile" = "SMPTE-RDD-52:2020-Bv2.1".
    public var declaresBv21: Bool
    /// Composition-level colour signalling, when the CPL declares any. Left
    /// nil for a composition authored from scratch; on import it is filled
    /// from the main picture asset's essence descriptor so the value survives
    /// a round-trip even though no CPL element carries it today.
    public var color: DCPColorMetadata?

    public init(contentVersionId: String? = nil, contentVersionLabelText: String? = nil,
                releaseTerritory: String? = nil, chain: String? = nil,
                distributor: String? = nil, facility: String? = nil,
                luminanceValue: Double? = nil, luminanceUnits: String? = nil,
                mainSoundConfiguration: String? = nil, mainSoundSampleRateHz: Int? = nil,
                mainPictureStoredWidth: Int? = nil, mainPictureStoredHeight: Int? = nil,
                mainPictureActiveWidth: Int? = nil, mainPictureActiveHeight: Int? = nil,
                mainPictureActiveAspectRatio: String? = nil,
                versionNumber: Int? = nil, ratings: [Rating]? = nil,
                mainSubtitleLanguageList: [String]? = nil, declaresBv21: Bool = false,
                color: DCPColorMetadata? = nil) {
        self.contentVersionId = contentVersionId
        self.contentVersionLabelText = contentVersionLabelText
        self.releaseTerritory = releaseTerritory
        self.chain = chain
        self.distributor = distributor
        self.facility = facility
        self.luminanceValue = luminanceValue
        self.luminanceUnits = luminanceUnits
        self.mainSoundConfiguration = mainSoundConfiguration
        self.mainSoundSampleRateHz = mainSoundSampleRateHz
        self.mainPictureStoredWidth = mainPictureStoredWidth
        self.mainPictureStoredHeight = mainPictureStoredHeight
        self.mainPictureActiveWidth = mainPictureActiveWidth
        self.mainPictureActiveHeight = mainPictureActiveHeight
        self.mainPictureActiveAspectRatio = mainPictureActiveAspectRatio
        self.versionNumber = versionNumber
        self.ratings = ratings
        self.mainSubtitleLanguageList = mainSubtitleLanguageList
        self.declaresBv21 = declaresBv21
        self.color = color
    }
}

public struct DCPComposition: Codable, Sendable, Equatable {
    public var uuid: UUID
    public var standard: DCPStandard
    public var title: String
    public var contentKind: String       // feature, trailer, test, short, …
    public var issuer: String
    public var editRateNum: Int
    public var editRateDen: Int
    public var reels: [DCPReel]
    /// Root folder of the imported package (import only).
    public var packagePath: String?
    /// The CPL's subtitle language as a DCNC code ("FR", "NL"…), "XX" for a
    /// deliberately subtitle-free composition, or nil = derive from the
    /// assigned tracks at export. Drives the ISDCF name and the language of
    /// empty subtitles created in the reel editor. Optional so projects
    /// serialized before it existed decode as nil (→ derive).
    public var language: String?
    /// The subtitle language the IMPORTED package's own name claimed, parsed
    /// from its ISDCF title. Display/fallback only — never an explicit choice.
    ///
    /// Kept apart from `language` because the two answer different questions
    /// and one field answering both was a bug: the importer wrote the title's
    /// code into `language`, which made an imported `…_IT-XX_…` OV
    /// indistinguishable from a user deliberately picking "XX" in the reel
    /// editor. That killed the `nil = derive` path above, so assigning an
    /// English subtitle to that CPL still exported it named `IT-XX`.
    public var titleLanguage: String?
    /// Every subtitle code the imported package's name claimed, upper-cased
    /// (`["FR", "NL"]` for `EN-FR-NL`), for the label. `titleLanguage` is the
    /// first, the one code the name's subtitle field is compared and rebuilt
    /// with.
    public var titleSubtitleLanguages: [String]?
    /// CPL metadata (ContentVersion, ratings, ST 429-16 asset, Bv2.1 flag).
    /// Parsed on import; all-empty for compositions authored from scratch.
    public var metadata: DCPCompositionMetadata

    public init(uuid: UUID = UUID(), standard: DCPStandard, title: String,
                contentKind: String = "feature", issuer: String = "AlphaSub",
                editRateNum: Int = 24, editRateDen: Int = 1,
                reels: [DCPReel] = [], packagePath: String? = nil,
                metadata: DCPCompositionMetadata = DCPCompositionMetadata()) {
        self.uuid = uuid
        self.standard = standard
        self.title = title
        self.contentKind = contentKind
        self.issuer = issuer
        self.editRateNum = editRateNum
        self.editRateDen = editRateDen
        self.reels = reels
        self.packagePath = packagePath
        self.metadata = metadata
    }

    /// Legacy decode: projects serialized before `metadata` existed lack the
    /// key, and a non-optional property with a default still throws
    /// `keyNotFound` (the `isAuthoredFlag` trap) unless decoding handles the
    /// missing key explicitly. `encode(to:)` stays synthesized.
    private enum CodingKeys: String, CodingKey {
        case uuid, standard, title, contentKind, issuer, editRateNum, editRateDen
        case reels, packagePath, language, titleLanguage, titleSubtitleLanguages, metadata
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uuid = try c.decode(UUID.self, forKey: .uuid)
        standard = try c.decode(DCPStandard.self, forKey: .standard)
        title = try c.decode(String.self, forKey: .title)
        contentKind = try c.decode(String.self, forKey: .contentKind)
        issuer = try c.decode(String.self, forKey: .issuer)
        editRateNum = try c.decode(Int.self, forKey: .editRateNum)
        editRateDen = try c.decode(Int.self, forKey: .editRateDen)
        reels = try c.decode([DCPReel].self, forKey: .reels)
        packagePath = try c.decodeIfPresent(String.self, forKey: .packagePath)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        titleLanguage = try c.decodeIfPresent(String.self, forKey: .titleLanguage)
        titleSubtitleLanguages = try c.decodeIfPresent([String].self, forKey: .titleSubtitleLanguages)
        metadata = try c.decodeIfPresent(DCPCompositionMetadata.self, forKey: .metadata)
            ?? DCPCompositionMetadata()
    }

    public var editRate: Double {
        editRateDen > 0 ? Double(editRateNum) / Double(editRateDen) : 24
    }

    /// The DCNC subtitle-language code that names this CPL — "FR", "EN", or
    /// "XX" for a composition with no subtitles.
    ///
    /// One function so the reel editor's tab badge, the ISDCF field and the
    /// exported package name cannot disagree. They used to derive it
    /// separately with different precedence, which is how a CPL could show
    /// "(EN)" in the editor and still be written to disk as `IT-XX`.
    ///
    /// Precedence, strongest first:
    /// 1. `language` — the operator picked it in the reel editor. An explicit
    ///    choice always wins, including a deliberate "XX".
    /// 2. The subtitle actually assigned to a reel: its project track's
    ///    language, else the asset's own tag. This is what "auto" means, and
    ///    what makes the name follow the content rather than the other way
    ///    round.
    /// 3. `titleLanguage` — what the imported package called itself. A
    ///    fallback, not evidence: the whole point is that a package can be
    ///    misnamed, which is why it loses to an actual assignment.
    /// 4. "XX" — no subtitles anywhere.
    ///
    /// - Parameter trackLanguage: BCP-47 language for a project track id.
    ///   Supplied by the caller because the tracks live in the project, not in
    ///   the composition.
    public func subtitleDCNC(trackLanguage: (UUID) -> String?) -> String {
        subtitleSource(trackLanguage: trackLanguage).code
    }

    /// `subtitleDCNC`, and whether it came from the package's own name.
    private func subtitleSource(trackLanguage: (UUID) -> String?) -> (code: String, fromTitle: Bool) {
        func dcnc(_ raw: String) -> String? {
            guard !raw.isEmpty else { return nil }
            return ISDCFLanguageTable.dcnc(forBCP47: raw) ?? raw.uppercased()
        }
        if let language, !language.isEmpty { return (language, false) }
        for reel in reels {
            guard let subtitle = reel.subtitle else { continue }
            if let id = subtitle.sourceTrackID,
               let raw = trackLanguage(id), let code = dcnc(raw) { return (code, false) }
            if let raw = subtitle.language, let code = dcnc(raw) { return (code, false) }
        }
        if let titleLanguage, !titleLanguage.isEmpty { return (titleLanguage, true) }
        return ("XX", false)
    }

    /// The audio half of the DCNC language balise, or nil when nothing states
    /// it.
    ///
    /// There is no audio-language field on a composition: unlike subtitles,
    /// which are assigned per reel and can be read off the assignment, the
    /// spoken language of a sound track file is not derivable from the
    /// essence. The only thing that states it is the package's own DCNC name,
    /// so that is what is read — and when the composition has not been named
    /// yet, the answer is nil rather than a guess.
    ///
    /// nil is deliberately NOT "XX". In DCNC, XX in the audio position means
    /// "no dialogue", which is a claim; not knowing is not.
    public var audioDCNC: String? {
        let parsed = ISDCFNameParser.parse(title)
        guard let audio = parsed.audioLanguage, !audio.isEmpty else { return nil }
        return audio.uppercased()
    }

    /// The DCNC language balise as a label — "EN-FR" when the audio language
    /// is known, "FR" alone when it is not.
    ///
    /// Showing the pair matters because the two halves answer different
    /// questions, and a badge reading "(FR)" on a French-subtitled English
    /// film looks like the audio is French.
    public func languageLabel(trackLanguage: (UUID) -> String?) -> String {
        // A name with several subtitle languages is labelled with all of them
        // (`EN-FR-NL`), not just the first one `subtitleDCNC` compares with.
        let source = subtitleSource(trackLanguage: trackLanguage)
        var subtitle = source.code
        if source.fromTitle, let all = titleSubtitleLanguages, all.count > 1,
           all.first == subtitle {
            subtitle = all.joined(separator: "-")
        }
        guard let audio = audioDCNC else { return subtitle }
        return "\(audio)-\(subtitle)"
    }

    /// True when any reel carries a subtitle — what the name's language field
    /// has to agree with. A CPL with subtitles must not be named "XX", and an
    /// "XX" CPL must not carry any.
    public var hasSubtitles: Bool {
        reels.contains { $0.subtitle != nil }
    }

    /// The picture size this CPL declares, for anything that has to lay out
    /// over the picture before a frame has been decoded.
    ///
    /// The subtitle overlay needs it and cannot get it from AVFoundation: in
    /// DCP playback the AVPlayer holds the extracted WAV, which has no video
    /// track, so `displaySize` stays zero and the aspect falls back to 16:9.
    /// The overlay was then laid out in a 16:9 rectangle over a 2.39:1
    /// picture, which moves every positioned subtitle — and moves it by an
    /// amount that depends on the window, so it looks like a rounding error
    /// rather than the wrong rectangle.
    ///
    /// ActiveArea first: that is the picture an audience sees, and DCP
    /// positions are relative to it. StoredArea next, then the picture asset's
    /// own declared aspect, because a CPL need not carry either area.
    public var declaredPictureSize: (width: Double, height: Double)? {
        if let w = metadata.mainPictureActiveWidth, let h = metadata.mainPictureActiveHeight,
           w > 0, h > 0 {
            return (Double(w), Double(h))
        }
        if let w = metadata.mainPictureStoredWidth, let h = metadata.mainPictureStoredHeight,
           w > 0, h > 0 {
            return (Double(w), Double(h))
        }
        for reel in reels {
            guard let raw = reel.picture?.aspectRaw else { continue }
            let parts = raw.split(whereSeparator: { $0 == " " || $0 == "/" })
                .compactMap { Double($0) }
            if parts.count == 2, parts[0] > 0, parts[1] > 0 {
                return (parts[0], parts[1])
            }
            // Interop writes the ratio as one decimal ("2.39", "1.85"), not
            // SMPTE's "2048 858". Ignoring it left an Interop package at the
            // 1920×1080 fallback: the subtitles were laid out in a 16:9 box
            // around a 2.39 picture and landed below it.
            if parts.count == 1, let size = Self.containerSize(forRatio: parts[0]) {
                return size
            }
        }
        return nil
    }

    /// The 2K DCI container picture of a ratio: 2048 wide for anything wider
    /// than the full container (2048×858 for 2.39), 1080 high otherwise
    /// (1998×1080 for 1.85). Nil for a ratio no picture has (under 1, over 4).
    /// The ratio is what places the subtitles; the size only scales pixel
    /// values (active-picture insets) and is 2K even for a 4K package.
    public static func containerSize(forRatio ratio: Double) -> (width: Double, height: Double)? {
        guard ratio.isFinite, ratio >= 1, ratio <= 4 else { return nil }
        if abs(ratio - 2.39) < 0.01 { return (2048, 858) }
        if ratio > 2048.0 / 1080.0 { return (2048, (2048 / ratio).rounded()) }
        return ((1080 * ratio).rounded(), 1080)
    }

    /// Cumulative start offset of each reel, in edit units.
    ///
    /// Saturating: the durations can come from a decoded project, which the
    /// CPL parser's range check never saw, and two of Int.max overflowed the
    /// sum (security review 2026-12-02, L-1).
    public var reelOffsets: [Int] {
        var offsets: [Int] = []
        var acc = 0
        for reel in reels {
            offsets.append(acc)
            let (sum, overflow) = acc.addingReportingOverflow(reel.durationEditUnits)
            acc = overflow ? (reel.durationEditUnits < 0 ? Int.min : Int.max) : sum
        }
        return offsets
    }

    /// Serialization key inside `SubtitleDocument.featureMetadata` for the
    /// imported reel structure (used later to author VF packages).
    public static let featureMetadataKey = "dcp_reel_context"
    /// Multi-CPL variant: the whole composition set (each CPL its own
    /// composition). The singular key mirrors the first composition so
    /// single-composition builds keep reading the reel context.
    public static let featureMetadataSetKey = "dcp_reel_contexts"
}
