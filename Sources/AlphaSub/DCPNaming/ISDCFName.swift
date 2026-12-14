import Foundation
import AlphaSubCore

// MARK: - ISDCF Digital Cinema Naming Convention
//
// Assembles the DCNC composition/folder name field by field:
//   Title_ContentType_AspectRatio_Language_Territory_Audio_Resolution_
//   Studio_Date_Facility_Standard_PackageType
// Fields are underscore-separated; sub-fields use hyphens. This builder
// covers the fields a subtitle house needs; unknown fields can be edited
// in the panel before export.

/// Parses an existing DCNC name (an imported DCP's folder/CPL title) back
/// into its fields so authoring inherits the source package's settings.
/// Tolerant of the field-count variations real names show (missing
/// territory, extra sub-fields): anchors on the unambiguous fields — the
/// 8-digit date, the IOP/SMPTE standard, the OV/VF package — and pattern-
/// matches the rest.
///
/// Known limits, where a name with a field missing cannot be read without
/// guessing (pinned by `ISDCFLanguageFieldParseTests`):
/// - a lone language field with a code outside the ISDCF registry and no
///   territory after it (`JP-EN`) reads as territory `JP`, rating `EN`;
/// - a lone territory-rating field whose two halves are both registry
///   language codes (`HU-KN`: Hungarian, Kannada) reads as a language field;
/// - a rating with no territory (`EN-FR_PG`) reads as territory `PG`;
/// - a language field with an unknown code followed by a territory-rating
///   made of two language codes (`EN-CZ_BE-NL`) is swapped: language
///   `BE-NL`, territory `EN`, rating `CZ`. Not swapping when the first
///   field's first code is a known language would misread `BE-AL_EN-FR` and
///   `UK-PG_EN-FR` instead (Belarusian and Ukrainian are registry codes).
public struct ISDCFNameParser {
    public var title: String?
    public var contentType: String?
    public var dimension: String?
    /// DCNC content-type `Version` modifier — the `2` of `FTR-2-25`, meaning
    /// the second version of this feature. Nil when the name states none.
    ///
    /// A single digit by the convention's own grammar, so a name cannot express
    /// version 10 or beyond.
    public var versionNumber: Int?
    /// DCNC content-type `FrameRate` modifier — the `25` of `FTR-2-25`. Nil
    /// when the name states none (which is the norm at 24 fps).
    public var frameRate: Int?
    public var aspect: String?            // combined form, e.g. "S-239"
    /// The image-ratio sub-field ×100 — the `239` of `S-239`, the `133` of
    /// `F-133`. Nil when the name states only a container letter.
    ///
    /// The ratio of the IMAGE, not of the container: `F-133` is 1.33 content in
    /// the 1.85 flat container, so this must never be compared against the
    /// CPL's `ScreenAspectRatio` (which is the container). Its counterpart is
    /// ST 429-16's `MainPictureActiveAspectRatio`.
    public var imageAspectRatio: Int?
    /// The language field exactly as written (`EN-FR`, `en-fr`, `EN-EN-CCAP`,
    /// `GSW-FR-IT`, `EN-FR+NL`), or nil when the name has none.
    public var languageField: String?
    /// The audio code, upper-cased (`EN`; `XX` = no dialogue).
    public var audioLanguage: String?
    /// The first subtitle code, upper-cased — `FR` for `EN-FR`, `EN-fr` and
    /// `EN-FR-NL`; `XX` for none. One code in one case, for anything that
    /// compares it. Every code is in `subtitleLanguages`; the part as written
    /// (case and separators kept) is `subtitleField`.
    public var subtitleLanguage: String?
    /// Each subtitle code of the field in order, upper-cased (`["FR", "NL"]`
    /// for `EN-FR+nl`; `["XX"]` for none).
    public var subtitleLanguages: [String] = []
    /// The subtitle part of the language field as written, without the
    /// caption suffix: `FR`, `fr`, `XX`, `FR-NL`, `FR+nl`. For writing the name
    /// back (`ISDCFNameBuilder.subtitleLanguage` with `preservesSubtitleCase`),
    /// not for comparing: by the convention an upper-case code is rendered by
    /// the projection system and a lower-case one is burned into the picture.
    public var subtitleField: String?
    /// The caption suffix closing the language field — `CCAP`, `OCAP` or
    /// `OPNCAP` — upper-cased, or nil.
    public var captions: String?
    public var territory: String?
    public var rating: String?
    public var audioConfig: String?
    public var resolution: String?
    public var studio: String?
    public var facility: String?
    public var standard: DCPStandard?
    public var packageType: String?
    /// The `2` of `VF-2`, when the name carries one.
    public var packageVersion: Int?

    /// Reads the modifiers of a DCNC content-type field (`FTR-2-3D-48`).
    ///
    /// DCNC 9.6 fixes their order:
    ///
    ///     Type[-Version][-Temp][-Pre][-RedBand][-TheatreChain]
    ///         [-Dimension][-MasteringLuminance][-FrameRate][-DVis][-EC]
    ///
    /// Only `Version`, `Dimension` and `FrameRate` are modelled; the rest are
    /// skipped rather than misread. Order is honoured because two of the slots
    /// are bare integers — `Version` is a single digit and `FrameRate` is one or
    /// more, so `FTR-2-25` is version 2 at 25 fps, and taking whichever came
    /// first as the frame rate would call it a 2 fps package.
    ///
    /// Before this existed the whole tail was discarded (only a bare `2D`/`3D`
    /// was recognised), so a re-export lost the version the name declared.
    private mutating func readContentTypeModifiers(_ field: String) {
        var tokens = field.split(separator: "-").dropFirst().map(String.init)
        // RTG-F / RTG-T: the type itself carries a second token.
        if let first = tokens.first, ["F", "T"].contains(first.uppercased()),
           contentType?.uppercased() == "RTG" {
            tokens = Array(tokens.dropFirst())
        }
        var index = 0
        func take(_ matches: (String) -> Bool) -> String? {
            guard index < tokens.count, matches(tokens[index]) else { return nil }
            defer { index += 1 }
            return tokens[index]
        }
        func isDigits(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy(\.isNumber) }

        if let v = take({ $0.count == 1 && isDigits($0) }) { versionNumber = Int(v) }
        _ = take { $0.caseInsensitiveCompare("Temp") == .orderedSame }
        _ = take { $0.caseInsensitiveCompare("Pre") == .orderedSame }
        _ = take { $0.caseInsensitiveCompare("RedBand") == .orderedSame }
        // TheatreChain is one alphanumeric. A single digit here can only be a
        // chain, because Version ran first and would have claimed it — the same
        // precedence DCNC's own grammar has.
        _ = take { $0.count == 1 && $0.allSatisfy(\.isLetter) || ($0.count == 1 && isDigits($0)) }
        if let d = take({ ["2D", "3D"].contains($0.uppercased()) }) { dimension = d.uppercased() }
        _ = take { $0.lowercased().hasSuffix("fl") && isDigits(String($0.dropLast(2))) }
        if let r = take({ isDigits($0) }) { frameRate = Int(r) }
    }

    /// The suffixes ISDCF writes at the end of the language field, after a
    /// hyphen: `CCAP` (closed captions), `OCAP` / `OPNCAP` (open captions).
    /// Source: ISDCF Digital Cinema Naming Convention, "Open and Closed
    /// Captions". Sign language (`SL`), `HI` and `VI` are not here: the
    /// convention puts them in the audio field (`51-VI-SL`), and `SL` in a
    /// language field is the code for Slovenian.
    public static let captionSuffixes = ["CCAP", "OCAP", "OPNCAP"]

    /// Reads `field` as a DCNC language field, or nil when it is not one.
    ///
    /// The forms the convention allows:
    ///
    ///     Audio-Subtitle[-Subtitle2][-CCAP|-OCAP|-OPNCAP]
    ///
    /// where Audio is a language code or `XX` (no dialogue), each Subtitle is
    /// a language code or a `+`-joined list of them, and the whole subtitle
    /// part may instead be `XX` (no subtitles). Every code must be a code of
    /// the ISDCF language registry (`ISDCFLanguageTable`, obsolete codes
    /// included), so a territory-rating field such as `US-PG` or `BE-AL` is
    /// not mistaken for a language field — which is what the old "two 2–4
    /// letter halves" test did, losing the territory whenever the language
    /// field was absent or in another form.
    static func languageField(_ field: String)
        -> (audio: String, subtitle: String, subtitleCodes: [String], captions: String?)? {
        var parts = field.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, parts.allSatisfy({ !$0.isEmpty }) else { return nil }

        var captions: String?
        if parts.count >= 3, let last = parts.last,
           captionSuffixes.contains(last.uppercased()) {
            captions = last
            parts.removeLast()
        }
        // Audio, then one or two subtitle positions.
        guard (2...3).contains(parts.count) else { return nil }

        func isNone(_ code: String) -> Bool {
            code.uppercased() == ISDCFLanguageTable.noLanguageDCNC
        }
        func isLanguage(_ code: String) -> Bool {
            code.allSatisfy { $0.isASCII && $0.isLetter } && ISDCFLanguageTable.isDCNCTag(code)
        }

        let audio = parts[0]
        guard isNone(audio) || isLanguage(audio) else { return nil }

        let subtitleParts = Array(parts.dropFirst())
        var codes: [String] = []
        if subtitleParts.count == 1, isNone(subtitleParts[0]) {
            codes = [subtitleParts[0]]
        } else {
            for position in subtitleParts {
                let joined = position.split(separator: "+", omittingEmptySubsequences: false)
                    .map(String.init)
                guard joined.allSatisfy(isLanguage) else { return nil }
                codes += joined
            }
        }
        return (audio, subtitleParts.joined(separator: "-"), codes, captions)
    }

    /// Letters, hyphens and `+` only, with no empty part: what any language
    /// field looks like, known codes or not.
    static func isLanguageShaped(_ field: String) -> Bool {
        let parts = field.split(separator: "-", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { part in
            !part.isEmpty && part.split(separator: "+", omittingEmptySubsequences: false)
                .allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isLetter } }
        }
    }

    /// Fills the language properties from `field`. `strict` = it passed
    /// `languageField(_:)`; otherwise it is read as written, codes unknown to
    /// the registry included.
    private mutating func readLanguageField(_ field: String, strict: Bool) {
        var parts = field.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard let audio = parts.first else { return }
        parts.removeFirst()
        if let last = parts.last, Self.captionSuffixes.contains(last.uppercased()),
           strict ? parts.count >= 2 : true {
            captions = last.uppercased()
            parts.removeLast()
        }
        languageField = field
        audioLanguage = audio.uppercased()
        let subtitlePart = parts.joined(separator: "-")
        subtitleField = subtitlePart.isEmpty ? nil : subtitlePart
        subtitleLanguages = parts
            .flatMap { $0.split(separator: "+").map { String($0).uppercased() } }
        subtitleLanguage = subtitleLanguages.first
    }

    /// Territory and rating from `field` (`BE`, `US-PG`, `FR-` while typing).
    private mutating func readTerritoryField(_ field: String) {
        let head = field.split(separator: "-").first.map(String.init)?.uppercased() ?? ""
        guard (2...3).contains(head.count), head.allSatisfy(\.isLetter) else { return }
        territory = head
        // `contains("-")` is not the same question as "there is a
        // rating after the dash". split omits empty subsequences, so a
        // half-typed "FR-" splits to ["FR"] and indexing [1] traps —
        // which is exactly what backspacing a rating produces, and it
        // crashed the app: this parser runs on every keystroke to
        // label the CPL tabs, so the name is malformed most of the
        // time the operator is typing it.
        let ratingPart = field.split(separator: "-", maxSplits: 1,
                                     omittingEmptySubsequences: false)
            .dropFirst().first
        if let ratingPart, !ratingPart.isEmpty {
            rating = String(ratingPart)
        }
    }

    public static func parse(_ name: String) -> ISDCFNameParser {
        var parsed = ISDCFNameParser()
        let fields = name.split(separator: "_").map(String.init)
        guard fields.count >= 4 else { parsed.title = name; return parsed }

        parsed.title = fields[0]

        var remaining = Array(fields.dropFirst())

        // Anchors from the tail. The package type may carry a version — `VF-2`,
        // the second version file cut against one OV — so split it off rather
        // than failing to recognise the field and leaving the whole tail
        // unparsed.
        if let last = remaining.last {
            let parts = last.uppercased().split(separator: "-").map(String.init)
            if let head = parts.first, ["OV", "VF"].contains(head) {
                parsed.packageType = head
                if parts.count == 2, let v = Int(parts[1]), (1...9).contains(v) {
                    parsed.packageVersion = v
                }
                remaining.removeLast()
            }
        }
        if let last = remaining.last, ["IOP", "SMPTE"].contains(last.uppercased()) {
            parsed.standard = last.uppercased() == "IOP" ? .interop : .smpte
            remaining.removeLast()
        }
        if let dateIndex = remaining.lastIndex(where: { $0.count == 8 && $0.allSatisfy(\.isNumber) }) {
            // studio _ DATE _ facility
            if dateIndex + 1 < remaining.count { parsed.facility = remaining[dateIndex + 1] }
            if dateIndex >= 1 { parsed.studio = remaining[dateIndex - 1] }
            remaining = Array(remaining.prefix(max(dateIndex - 1, 0)))
                + Array(remaining.suffix(from: min(dateIndex + 2, remaining.count)))
        }

        // First the fields that say what they are whatever their place:
        // content type, aspect, audio configuration, resolution.
        var claimed = Set<Int>()
        var leadingEnd = -1        // the content type or aspect field, whichever is later
        var audioIndex: Int?
        for (index, field) in remaining.enumerated() {
            let upper = field.uppercased()
            let head = field.split(separator: "-").first.map(String.init)?.uppercased() ?? upper

            if parsed.contentType == nil,
               ISDCFNameBuilder.contentTypes.contains(where: { $0.code == head }) {
                parsed.contentType = head
                parsed.readContentTypeModifiers(field)
                leadingEnd = max(leadingEnd, index)
            } else if parsed.aspect == nil,
                      ISDCFNameBuilder.isValidAspectField(field) {
                // The convention's own grammar rather than a length guess: a
                // `field.count <= 6` test accepted `F-1234` as an aspect and
                // then had to stop looking, so a name with one typo lost every
                // field after it.
                parsed.aspect = upper
                let parts = upper.split(separator: "-")
                if parts.count == 2 { parsed.imageAspectRatio = Int(parts[1]) }
                leadingEnd = max(leadingEnd, index)
            } else if parsed.audioConfig == nil,
                      ISDCFNameBuilder.audioConfigs.contains(where: { $0.code == upper })
                        || ["51", "71", "20", "10", "MOS"].contains(head) {
                parsed.audioConfig = upper
                audioIndex = index
            } else if parsed.resolution == nil, ["2K", "4K"].contains(upper) {
                parsed.resolution = upper
            } else {
                continue
            }
            claimed.insert(index)
        }

        // Then language and territory, by POSITION: the convention puts them
        // between the aspect field and the audio configuration, language
        // first. With two candidates there, the first is the language field
        // whatever its codes — an unknown code (`EN-CZ`, `JP-EN`) is kept as
        // written, never reread as a territory, which is how the registry-only
        // test lost the real territory after it — unless the registry says the
        // two were written the other way round (`BE-AL_EN-FR`: the first is no
        // language field, the second is one). A lone candidate is told apart
        // by the registry: `US-PG` and `BE-AL` are a territory, `EN-FR` a
        // language. When nothing sits before the audio configuration
        // (`…_51_EN-NL_BE_…`), the fields after it are read the same way.
        // Fields before the content type are part of the title that was
        // split on an underscore, not fields.
        func unclaimed(_ range: Range<Int>) -> [String] {
            range.filter { !claimed.contains($0) }.map { remaining[$0] }
        }
        let start = leadingEnd + 1
        var candidates: [String]
        if let audioIndex, audioIndex >= start {
            candidates = unclaimed(start..<audioIndex)
            if candidates.isEmpty { candidates = unclaimed((audioIndex + 1)..<remaining.count) }
        } else {
            candidates = unclaimed(min(start, remaining.count)..<remaining.count)
        }

        if candidates.count >= 2, Self.languageField(candidates[0]) == nil,
           Self.languageField(candidates[1]) != nil {
            parsed.readLanguageField(candidates[1], strict: true)
            parsed.readTerritoryField(candidates[0])
        } else if candidates.count >= 2, Self.isLanguageShaped(candidates[0]) {
            parsed.readLanguageField(candidates[0], strict: false)
            parsed.readTerritoryField(candidates[1])
        } else {
            for field in candidates {
                if parsed.languageField == nil, Self.languageField(field) != nil {
                    parsed.readLanguageField(field, strict: true)
                } else if parsed.territory == nil {
                    parsed.readTerritoryField(field)
                }
            }
        }
        return parsed
    }
}

public struct ISDCFNameBuilder {
    public var title: String
    public var contentType: String = "TST"          // FTR, TLR, TST, SHR…
    /// 2D/3D marker appended to the content type ("SHR-2D"); empty = none.
    public var dimension: String = ""
    /// DCNC content-type `Version` — the `2` of `FTR-2`, the second version of
    /// this content. Nil omits it, which reads as version 1.
    ///
    /// The same number as ST 429-16's `<VersionNumber>`; they are two spellings
    /// of one fact and must not be edited independently. A single digit by the
    /// convention's grammar, so it is clamped to 1…9.
    public var versionNumber: Int?
    /// DCNC content-type `FrameRate` — the `25` of `FTR-2-25`. Nil omits it,
    /// which the convention reads as 24 fps.
    public var frameRate: Int?
    /// Free-form version/modifier token(s) appended after the dimension
    /// ("SHR-1", "FTR-2D-AltCut") — DaVinci's Custom Modifiers field.
    /// Sanitized to alphanumerics and hyphens on build; the case is kept.
    public var customModifiers: String = ""
    public var aspect: String = "F"                 // F(lat), S(cope), C
    /// Container ratio sub-field ("185", "239"…) → "S-239"; empty = bare.
    public var aspectRatio: String = ""
    /// Audio-language–SubtitleLanguage, e.g. "EN-FR".
    public var audioLanguage: String = "XX"
    /// The subtitle part: one code, or several as the convention writes them
    /// (`FR-NL`, `FR+NL`). Upper-cased on build unless `preservesSubtitleCase`.
    public var subtitleLanguage: String = "XX"
    /// Keep `subtitleLanguage` as written instead of upper-casing it.
    ///
    /// By the convention a lower-case subtitle code means the subtitles are
    /// burned into the picture (`EN-fr`). Off by default, so a code typed in
    /// lower case by habit still names a projector-rendered subtitle as it
    /// always did; set it when the value comes from a parsed name
    /// (`ISDCFNameParser.subtitleField`) whose case is meaningful.
    ///
    /// Only the subtitle part keeps its case. The audio code and the caption
    /// suffix are always written upper-case, so parse → build gives `EN-fr`
    /// for a name written `en-fr`, and `CCAP` for `ccap`.
    public var preservesSubtitleCase = false
    /// Caption suffix closing the language field — `CCAP`, `OCAP` or
    /// `OPNCAP` (`ISDCFNameParser.captionSuffixes`); empty = none.
    public var captions: String = ""
    /// The territory, written in the name with the registry's NAME code:
    /// a CPL spelling of `territoryPairs`, typed or stored, is rewritten —
    /// `GB` → `UK`, `001` → `INT`, `003` → `NAM`, `419` → `LAS`, `AN` →
    /// `ANT`, `RS` → `CS`, `CW` → `CUW` (`nameTerritory(_:)`). So a Version
    /// File named after an OV whose name carries the CPL code differs from
    /// it in this field.
    public var territory: String = "INT"
    /// Local rating appended to the territory ("BE-12"); empty = none.
    public var rating: String = ""
    public var audioConfig: String = "51"
    public var resolution: String = "2K"
    public var studio: String = "ALS"
    public var date: Date = Date()
    public var facility: String = "ALS"
    public var standard: DCPStandard = .interop
    public var packageType: String = "VF"           // OV / VF
    /// Which version file this is — the `1` of `VF-1`. Nil emits a bare `VF`.
    ///
    /// A feature commonly ships several VFs against one OV (a subtitled one, a
    /// dubbed one, a re-graded one), and a facility distinguishes them here so
    /// two packages do not arrive with the same name. Only meaningful on a VF:
    /// an OV is by definition the one original, so the number is dropped rather
    /// than emitted as a nonsensical `OV-2`.
    ///
    /// Distinct from `versionNumber`, which is the DCNC content-type version
    /// (the `2` of `FTR-2`) and says the CONTENT changed. This says the same
    /// content was packaged again. A single digit by the convention's grammar,
    /// so it is clamped to 1…9.
    public var packageVersion: Int?

    public init(title: String) {
        self.title = title
    }

    // Registry value sets (ISDCF DCNC v9.6, registry-page.isdcf.com) for
    // the naming helper's dropdowns.
    public static let contentTypes: [(code: String, name: String)] = [
        ("FTR", "Feature"), ("SHR", "Short"), ("TLR", "Trailer"),
        ("TSR", "Teaser"), ("PRO", "Promo"), ("ADV", "Advertisement"),
        ("PSA", "Public Service Announcement"), ("POL", "Policy"),
        ("XSN", "Transitional"), ("TST", "Test"), ("RTG", "Rating"),
        ("EPS", "Episode"), ("HLT", "Highlights"), ("EVT", "Event"),
    ]
    /// DCNC projector-aspect quick-picks.
    ///
    /// The field is `<container><-image ratio×100>`: the LETTER is the projector
    /// container (F = 1.85 flat, S = 2.39 scope, C = 1.90 full) and the number is
    /// the ratio of the IMAGE inside it. The two are allowed to differ — `F-133`
    /// is 1.33 content pillarboxed in the flat container, which is why the number
    /// cannot be inferred from the container and has to be offered as a choice.
    ///
    /// Not an exhaustive list and not a closed one: the field accepts any 1–3
    /// digit ratio (`S-200`, `S-266`, `F-200`…), so the helper's aspect control
    /// is a free-text combo and these are only the common values.
    public static let aspectRatios: [(code: String, name: String)] = [
        ("F-185", "Flat 1.85"), ("S-239", "Scope 2.39"),
        ("C-190", "Full Container 1.90"),
        ("F-178", "Flat container, 1.78 image (16:9)"),
        ("F-166", "Flat container, 1.66 image"),
        ("F-137", "Flat container, 1.37 image (Academy)"),
        ("F-133", "Flat container, 1.33 image (4:3)"),
        ("F-200", "Flat container, 2.00 image"),
        ("S-200", "Scope container, 2.00 image"),
        ("S-235", "Scope container, 2.35 image"),
        ("S-266", "Scope container, 2.66 image"),
        ("C-100", "Full container, 1.00 image"),
        ("C-133", "Full container, 1.33 image"),
        ("C-178", "Full container, 1.78 image"),
        ("F", "Flat (image ratio unstated)"),
        ("S", "Scope (image ratio unstated)"),
        ("C", "Full container (image ratio unstated)"),
    ]

    // MARK: Aspect field → picture geometry
    //
    // The DCNC aspect field states two things: a CONTAINER (F flat, S scope,
    // C full) and, optionally, the IMAGE ratio inside it. Both are pixel facts
    // in a DCI package, so a name like F-166 or S-200 already says what the
    // CPL's stored and active areas are — and retyping them into the metadata
    // editor from a spec sheet is how a transcription error reaches a
    // projector.

    /// The DCI container rasters, by aspect letter and resolution.
    ///
    /// These are the containers themselves, not a guess: ST 428-1 fixes flat at
    /// 1998×1080 and scope at 2048×858 for 2K, doubled for 4K, with the full
    /// container the whole 2048×1080 (4096×2160) raster.
    public static func containerRaster(aspectLetter: String,
                                       resolution: String) -> (width: Int, height: Int)? {
        let fourK = resolution.uppercased() == "4K"
        switch aspectLetter.uppercased() {
        case "F": return fourK ? (3996, 2160) : (1998, 1080)
        case "S": return fourK ? (4096, 1716) : (2048, 858)
        case "C": return fourK ? (4096, 2160) : (2048, 1080)
        default:  return nil
        }
    }

    /// Stored and active picture areas implied by a DCNC aspect field.
    ///
    /// `F-166` in a 2K package is a 1998×1080 container carrying a 1.66 image:
    /// 1.66 is TALLER than the 1.85 container, so the image keeps the full
    /// height and narrows to 1792×1080. `S-200` is a 2048×858 container
    /// carrying a 2.00 image, which is narrower than 2.387, so again the height
    /// governs: 1716×858. Widths and heights are rounded to the nearest even
    /// number, because JPEG 2000 subsampling in a DCP wants even dimensions.
    ///
    /// Returns nil for a field with no container letter. With no image ratio
    /// (`F` alone) the active area is the container — which is what a package
    /// mastered to its container declares.
    public static func pictureAreas(aspectField: String, resolution: String)
        -> (stored: (width: Int, height: Int), active: (width: Int, height: Int))? {
        guard isValidAspectField(aspectField) else { return nil }
        let parts = aspectField.uppercased().split(separator: "-")
        guard let letter = parts.first,
              let stored = containerRaster(aspectLetter: String(letter), resolution: resolution)
        else { return nil }

        let ratioField = parts.count == 2 ? String(parts[1]) : nil
        return (stored, activeArea(ratioField: ratioField, within: stored))
    }

    /// The image a DCNC aspect field places inside a stored raster that is
    /// already known — the picture track file's own, rather than the DCI
    /// container the letter implies. A 4K package named without its `4K`
    /// field, or a raster that is not a DCI container at all, still gets an
    /// active area that fits the picture it actually carries.
    ///
    /// Returns nil when the field is not an aspect field. With no image ratio
    /// (`F` alone) the active area is the stored raster.
    public static func activeArea(aspectField: String,
                                  within stored: (width: Int, height: Int))
        -> (width: Int, height: Int)? {
        guard isValidAspectField(aspectField), stored.width > 0, stored.height > 0 else { return nil }
        let parts = aspectField.uppercased().split(separator: "-")
        return activeArea(ratioField: parts.count == 2 ? String(parts[1]) : nil, within: stored)
    }

    /// `ratioField` is the digits after the dash: `137`, `239`, `2`.
    ///
    /// Rounded to the NEAREST even number, not down: 1080 × 1.37 is 1479.6,
    /// and the Academy image in a flat container is 1480 wide, not 1478. A
    /// ratio within half a percent of the raster's own is the raster — `S-239`
    /// names the 2048×858 scope container (2.387), and dividing 2048 by 2.39
    /// would declare an 856-line image that no scope master has.
    private static func activeArea(ratioField: String?,
                                   within stored: (width: Int, height: Int))
        -> (width: Int, height: Int) {
        guard let ratioField, let digits = Int(ratioField), digits > 0 else { return stored }
        // DCNC writes the ratio ×100 (185) — or ×10 for a two-digit field.
        var ratio: Double
        switch ratioField.count {
        case 1: ratio = Double(digits)
        case 2: ratio = Double(digits) / 10
        default: ratio = Double(digits) / 100
        }
        // Three fields are abbreviations of exact ratios, and labs master to
        // the exact one: 1.66 is 5:3 (1800×1080 in a flat container — what a
        // delivered F-166 package declares, where 1080 × 1.66 gave 1792), 1.78
        // is 16:9 (1920) and 1.33 is 4:3 (1440). Every other field is taken
        // at its word: 1.37 is 1.37.
        switch ratioField {
        case "166": ratio = 5.0 / 3.0
        case "178": ratio = 16.0 / 9.0
        case "133": ratio = 4.0 / 3.0
        default: break
        }
        guard ratio > 0 else { return stored }

        let containerRatio = Double(stored.width) / Double(stored.height)
        if abs(ratio - containerRatio) / containerRatio < 0.005 { return stored }

        /// Nearest even number; a tie goes down.
        func even(_ value: Double) -> Int {
            let lower = Int((value / 2).rounded(.down)) * 2
            return value - Double(lower) > 1 ? lower + 2 : lower
        }
        var active: (width: Int, height: Int)
        if ratio > containerRatio {
            // Wider than its container: full width, shorter image.
            active = (stored.width, even(Double(stored.width) / ratio))
        } else {
            // Taller than its container: full height, narrower image.
            active = (even(Double(stored.height) * ratio), stored.height)
        }
        active.width = max(2, min(active.width, stored.width))
        active.height = max(2, min(active.height, stored.height))
        return active
    }

    /// True when `field` is a DCNC projector-aspect field: a container letter,
    /// optionally followed by a 1–3 digit image ratio.
    ///
    /// Mirrors the convention's grammar, `(F|S|C)(-\d{1,3})?`, so the helper can
    /// say that a hand-typed `S-2660` or `X-185` is not a name any lab will
    /// parse — the field is free text precisely so unusual ratios can be typed,
    /// which also means typos reach the package unless something checks.
    public static func isValidAspectField(_ field: String) -> Bool {
        let parts = field.uppercased().split(separator: "-", omittingEmptySubsequences: false)
        guard let container = parts.first, ["F", "S", "C"].contains(String(container)) else {
            return false
        }
        switch parts.count {
        case 1: return true
        case 2:
            let digits = String(parts[1])
            return (1...3).contains(digits.count) && digits.allSatisfy(\.isNumber)
        default: return false
        }
    }
    public static let audioConfigs: [(code: String, name: String)] = [
        ("51", "5.1 Surround"), ("71", "7.1 Surround"), ("20", "2.0 Stereo"),
        ("10", "1.0 Mono"), ("51-Atmos", "5.1 + Dolby Atmos"),
        ("71-Atmos", "7.1 + Dolby Atmos"), ("MOS", "No sound (MOS)"),
    ]
    public static let resolutions = ["2K", "4K"]
    public static let dimensions: [(code: String, name: String)] = [
        ("", "None"), ("2D", "2D"), ("3D", "3D"),
    ]
    /// Territory codes for the NAME's territory field — the ISDCF registry's
    /// "DCNC Code" column, which is not always the CPL's ReleaseTerritory:
    /// the United Kingdom is `UK` here and `GB` in the CPL, International is
    /// `INT` here and `001` there (`territoryPairs`).
    ///
    /// `GB` has no row: it is the CPL spelling, and a name built from it would
    /// not be the registry's. This list offered it until 2026-12, so projects
    /// store it; `territoryRow(matching:)` finds the `UK` row for it, and the
    /// builder writes `UK` in the name either way.
    public static let commonTerritories: [(code: String, name: String)] = [
        ("INT", "International"), ("BE", "Belgium"), ("FR", "France"),
        ("NL", "Netherlands"), ("DE", "Germany"), ("UK", "United Kingdom"),
        ("US", "United States"), ("ES", "Spain"), ("IT", "Italy"),
        ("CH", "Switzerland"), ("LU", "Luxembourg"), ("CA", "Canada"),
    ]

    /// The ISDCF territory registry's pairs whose two spellings differ:
    /// the code written in a DCNC name ("DCNC Code (For CTT)") and the tag
    /// written in the CPL's ReleaseTerritory ("ReleaseTerritory Tag (For DCP
    /// Metadata)"). Source: https://www.isdcf.com/registry/territories/
    ///
    /// Only the pairs whose CPL tag needs no `scope` attribute. Dubai
    /// (`DU`/`AE-DU`), UK and Ireland (`UKI`/`901`), the CIS (`CIS`/`900`),
    /// Kosovo (`ZK`/`XK`) and Crimea (`XC`) are registered with an ISDCF
    /// scope URI, which the writer does not emit, so mapping their value
    /// alone would write a tag that claims the RFC 5646 meaning instead; they
    /// pass through. The package's one copy of the table:
    /// `DCPPackageWriter.CompositionMetadata` maps the other way with it.
    public static let territoryPairs: [(name: String, cpl: String)] = [
        ("INT", "001"),   // International
        ("UK", "GB"),     // United Kingdom
        ("NAM", "003"),   // North America
        ("LAS", "419"),   // Latin America
        ("ANT", "AN"),    // Netherlands Antilles
        ("CS", "RS"),     // Serbia
        ("CUW", "CW"),    // Curacao
    ]

    /// The name's spelling of a territory: a CPL tag of `territoryPairs`
    /// becomes its name code (`GB` → `UK`, `001` → `INT`); anything else is
    /// returned as written. Case-insensitive on input.
    public static func nameTerritory(_ territory: String) -> String {
        let key = territory.trimmingCharacters(in: .whitespaces).uppercased()
        return territoryPairs.first { $0.cpl == key }?.name ?? territory
    }

    /// The `commonTerritories` row a stored territory belongs to, CPL
    /// spellings included: a project that stored `GB` finds the `UK` row.
    public static func territoryRow(matching stored: String) -> (code: String, name: String)? {
        let code = nameTerritory(stored).uppercased()
        return commonTerritories.first { $0.code == code }
    }

    /// CamelCase title, alphanumeric, ≤14 chars per DCNC practice. Words
    /// already containing interior capitals ("AQuietSea") keep them.
    static func condenseTitle(_ raw: String) -> String {
        let words = raw.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let camel = words.map { word -> String in
            let hasInteriorCaps = word.dropFirst().contains(where: \.isUppercase)
            return hasInteriorCaps
                ? word.prefix(1).uppercased() + word.dropFirst()
                : word.prefix(1).uppercased() + word.dropFirst().lowercased()
        }.joined()
        return String(camel.prefix(14)).isEmpty ? "Untitled" : String(camel.prefix(14))
    }

    /// Custom modifier tokens → ASCII alphanumerics and hyphens, spaces and
    /// underscores collapsed to single hyphens ("Alt cut_2" → "Alt-cut-2").
    ///
    /// The case is the operator's (AlphaDCP #6): "AltCut" stays "AltCut", the
    /// way DCNC itself writes `Temp`, `Pre` and `RedBand`. It used to be forced
    /// to capitals, so a modifier could not be written in lower case at all.
    static func sanitizeModifiers(_ raw: String) -> String {
        let allowed = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-")
        let cleaned = raw
            .replacingOccurrences(of: "[\\s_]+", with: "-", options: .regularExpression)
            .components(separatedBy: allowed.inverted)
            .joined()
        return cleaned.components(separatedBy: "-").filter { !$0.isEmpty }.joined(separator: "-")
    }

    public func build() -> String {
        segments().map(\.value).joined(separator: "_")
    }

    /// The ISDCF fields in name order, for the naming helper's colored
    /// segmented preview (EasyDCP-style): each segment's value and which
    /// field it represents. `build()` is these values joined with "_".
    public enum ISDCFField: String, Sendable, CaseIterable {
        case title, contentType, aspectRatio, language, territoryRating
        case audio, resolution, studio, date, facility, standard, packageType
    }
    public struct ISDCFNameSegment: Sendable, Equatable {
        public var value: String
        public var field: ISDCFField
    }
    public func segments() -> [ISDCFNameSegment] {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // DCNC 9.6 fixes the order of the content-type modifiers:
        //   Type[-Version][-Temp][-Pre][-RedBand][-TheatreChain]
        //       [-Dimension][-MasteringLuminance][-FrameRate][-DVis][-EC]
        // Version therefore precedes Dimension, and FrameRate follows it.
        // `customModifiers` is the escape hatch for the slots not modelled
        // here; it keeps its historical position after the dimension, so names
        // already being produced do not change.
        var typeField = contentType.uppercased()
        if let versionNumber, (1...9).contains(versionNumber) {
            typeField += "-\(versionNumber)"
        }
        if !dimension.isEmpty { typeField += "-\(dimension.uppercased())" }
        let custom = Self.sanitizeModifiers(customModifiers)
        if !custom.isEmpty { typeField += "-\(custom)" }
        if let frameRate, frameRate > 0 { typeField += "-\(frameRate)" }
        // The image-ratio sub-field is free text so unusual ratios (S-266,
        // F-200) can be typed, which means typos reach here too. Digits only and
        // at most three, per the convention's `(-\d{1,3})?`: a stray character
        // is dropped rather than shipped in a name a lab cannot parse.
        let ratioDigits = String(aspectRatio.filter(\.isNumber).prefix(3))
        let aspectField = ratioDigits.isEmpty
            ? aspect.uppercased()
            : (aspect.contains("-") ? aspect.uppercased()
               : "\(aspect.uppercased())-\(ratioDigits)")
        var lang = "\(audioLanguage.uppercased())-"
            + (preservesSubtitleCase ? subtitleLanguage : subtitleLanguage.uppercased())
        if !captions.isEmpty { lang += "-\(captions.uppercased())" }
        // The registry's name code, whatever spelling was stored: GB (the CPL
        // spelling, offered by this list until 2026-12) is written UK.
        let territoryCode = Self.nameTerritory(territory).uppercased()
        let territoryField = rating.isEmpty
            ? territoryCode
            : "\(territoryCode)-\(rating)"
        let standardField = standard == .interop ? "IOP" : "SMPTE"
        // `VF-2`, but never `OV-2`: there is only ever one original version, so
        // a number left over from editing a VF is dropped rather than written
        // into a name no lab would accept.
        var packageField = packageType.uppercased()
        if packageField == "VF", let packageVersion, (1...9).contains(packageVersion) {
            packageField += "-\(packageVersion)"
        }
        return [
            ISDCFNameSegment(value: Self.condenseTitle(title), field: .title),
            ISDCFNameSegment(value: typeField, field: .contentType),
            ISDCFNameSegment(value: aspectField, field: .aspectRatio),
            ISDCFNameSegment(value: lang, field: .language),
            ISDCFNameSegment(value: territoryField, field: .territoryRating),
            ISDCFNameSegment(value: audioConfig, field: .audio),
            ISDCFNameSegment(value: resolution.uppercased(), field: .resolution),
            ISDCFNameSegment(value: studio.uppercased(), field: .studio),
            ISDCFNameSegment(value: formatter.string(from: date), field: .date),
            ISDCFNameSegment(value: facility.uppercased(), field: .facility),
            ISDCFNameSegment(value: standardField, field: .standard),
            ISDCFNameSegment(value: packageField, field: .packageType),
        ]
    }
}
