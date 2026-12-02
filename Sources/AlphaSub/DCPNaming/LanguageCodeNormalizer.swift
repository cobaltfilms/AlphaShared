import Foundation

// MARK: - Language Code Normalizer

/// Converts between BCP-47, ISO 639-1/2, and DCNC language code systems used
/// across the formats AlphaSub imports and exports.
public enum LanguageCodeNormalizer {
    // MARK: - Normalize (canonicalize) a BCP-47 tag

    /// Lowercase the language subtag, uppercase the region subtag, canonicalize
    /// the script subtag title-case. Returns nil for empty or unparseable input.
    /// Does NOT validate against the registry — that is `ISDCFLanguageTable.isKnownBCP47`.
    public static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // ISDCF "und" passes through (it's a valid lowercase BCP-47 subtag).
        if trimmed.lowercased() == ISDCFLanguageTable.undefinedDCNC { return "und" }

        let parts = trimmed.split(separator: "-").map(String.init)
        guard let first = parts.first, !first.isEmpty else { return nil }

        var canonical: [String] = []
        canonical.append(first.lowercased())

        for sub in parts.dropFirst() {
            if sub.count == 4 {
                // Script subtag: Title case (e.g. "hans" → "Hans", "LATN" → "Latn")
                canonical.append(sub.prefix(1).uppercased() + sub.dropFirst().lowercased())
            } else if sub.count == 2 || sub.count == 3 {
                // Region subtag: uppercase
                canonical.append(sub.uppercased())
            } else if sub.count == 5 || sub.count == 8 {
                // Variant or private-use: preserve case
                canonical.append(sub)
            } else {
                canonical.append(sub)
            }
        }
        return canonical.joined(separator: "-")
    }

    // MARK: - Any → BCP-47

    /// Best-effort conversion of any of: BCP-47, ISO 639-1, ISO 639-2/T,
    /// ISO 639-2/B, or DCNC tag, to canonical BCP-47 lowercase. Returns nil
    /// if input is empty or unrecognised.
    public static func toBCP47(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // DCNC tag? (uppercase 2-4 chars, registered in ISDCF)
        if trimmed == trimmed.uppercased() && ISDCFLanguageTable.isDCNCTag(trimmed) {
            return ISDCFLanguageTable.bcp47(forDCNCTag: trimmed)
        }

        let lower = trimmed.lowercased()
        if let iso = ISO639.bcp47(forISO6391: lower) ?? ISO639.bcp47(forISO6392T: lower) ?? ISO639.bcp47(forISO6392B: lower) {
            return iso
        }

        // Already BCP-47?
        if let n = normalize(trimmed) {
            return n
        }
        return nil
    }

    // MARK: - BCP-47 → DCNC (for DCP subtitle reel <Language>)

    /// Returns the ISDCF DCNC tag (uppercase) for a BCP-47 input.
    /// Used by DCP SMPTE 428-7 and DLP InterOp CineCanvas exporters.
    /// Returns nil if the language is not in the ISDCF registry.
    public static func toDCNC(_ bcp47: String) -> String? {
        guard let normalized = normalize(bcp47) else { return nil }
        return ISDCFLanguageTable.dcnc(forBCP47: normalized)
    }

    // MARK: - BCP-47 → ISO 639-1 (2-letter)

    public static func toISO639_1(_ bcp47: String) -> String? {
        guard let normalized = normalize(bcp47),
              let first = normalized.split(separator: "-").first else { return nil }
        let two = String(first.prefix(2))
        return two.count == 2 ? two : nil
    }

    // MARK: - BCP-47 → ISO 639-2/T (terminologic, 3-letter)

    /// Returns the ISO 639-2/T code (e.g. `fra` for French, `deu` for German,
    /// `zho` for Chinese). Used by some legacy tools.
    public static func toISO639_2T(_ bcp47: String) -> String? {
        guard let normalized = normalize(bcp47),
              let first = normalized.split(separator: "-").first else { return nil }
        return ISO639.iso639_2T(forISO6391: String(first.prefix(2)))
    }

    // MARK: - BCP-47 → ISO 639-2/B (bibliographic, 3-letter)

    /// Returns the ISO 639-2/B code (e.g. `fre` for French, `ger` for German,
    /// `eng` for English, `chi` for Chinese). Used by EBU STL Tech 3264 and
    /// (conventionally) by ASS/SSA.
    public static func toISO639_2B(_ bcp47: String) -> String? {
        guard let normalized = normalize(bcp47),
              let first = normalized.split(separator: "-").first else { return nil }
        return ISO639.iso639_2B(forISO6391: String(first.prefix(2)))
    }

    // MARK: - Display name

    /// Human-readable language name. Prefers the ISDCF display name (e.g.
    /// "English - United States") when the tag is in the registry; otherwise
    /// uses the system Locale.
    public static func displayName(_ bcp47: String, in locale: Locale = .current) -> String {
        if let entry = ISDCFLanguageTable.entry(forBCP47: bcp47) {
            return entry.dcncLanguage
        }
        return locale.localizedString(forLanguageCode: bcp47) ?? bcp47
    }

    // MARK: - Flag emoji

    /// ISO 639-1 language code → default ISO 3166-1 alpha-2 country code.
    /// Used when the BCP-47 tag carries no region subtag.
    /// Countries chosen match the language's primary/home country.
    private static let defaultCountry: [String: String] = [
        "ab": "GE", "af": "ZA", "ak": "GH", "am": "ET", "ar": "SA", "as": "IN",
        "av": "RU", "ay": "BO", "az": "AZ", "ba": "RU", "be": "BY", "bg": "BG",
        "bh": "IN", "bi": "VU", "bm": "ML", "bn": "BD", "bo": "CN", "br": "FR",
        "bs": "BA", "ca": "ES", "ce": "RU", "ch": "GU", "co": "FR", "cr": "CA",
        "cs": "CZ", "cu": "RU", "cv": "RU", "cy": "GB", "da": "DK", "de": "DE",
        "dv": "MV", "dz": "BT", "ee": "GH", "el": "GR", "en": "US", "eo": "EU",
        "es": "ES", "et": "EE", "eu": "ES", "fa": "IR", "ff": "NG", "fi": "FI",
        "fj": "FJ", "fo": "FO", "fr": "FR", "fy": "NL", "ga": "IE", "gd": "GB",
        "gl": "ES", "gn": "PY", "gu": "IN", "gv": "GB", "ha": "NG", "he": "IL",
        "hi": "IN", "ho": "PG", "hr": "HR", "ht": "HT", "hu": "HU", "hy": "AM",
        "hz": "NA", "id": "ID", "ig": "NG", "ii": "CN", "ik": "US", "is": "IS",
        "it": "IT", "iu": "CA", "ja": "JP", "ka": "GE", "kg": "CD", "ki": "KE",
        "kj": "NA", "kk": "KZ", "kl": "GL", "km": "KH", "kn": "IN", "ko": "KR",
        "kr": "NG", "ks": "IN", "ku": "IQ", "kv": "RU", "kw": "GB", "ky": "KG",
        "la": "VA", "lb": "LU", "lg": "UG", "li": "NL", "ln": "CD", "lo": "LA",
        "lt": "LT", "lu": "CD", "lv": "LV", "mg": "MG", "mh": "MH", "mi": "NZ",
        "mk": "MK", "ml": "IN", "mn": "MN", "mr": "IN", "ms": "MY", "mt": "MT",
        "my": "MM", "na": "NR", "nb": "NO", "nd": "ZW", "ne": "NP", "ng": "NA",
        "nl": "NL", "nn": "NO", "no": "NO", "nr": "ZA", "nv": "US", "ny": "MW",
        "oc": "FR", "oj": "CA", "om": "ET", "or": "IN", "os": "RU", "pa": "IN",
        "pi": "IN", "pl": "PL", "ps": "AF", "pt": "PT", "qu": "PE", "rm": "CH",
        "rn": "BI", "ro": "RO", "ru": "RU", "rw": "RW", "sa": "IN", "sc": "IT",
        "sd": "PK", "se": "NO", "sg": "CF", "si": "LK", "sk": "SK", "sl": "SI",
        "sm": "WS", "sn": "ZW", "so": "SO", "sq": "AL", "sr": "RS", "ss": "SZ",
        "st": "ZA", "su": "ID", "sv": "SE", "sw": "TZ", "ta": "IN", "te": "IN",
        "tg": "TJ", "th": "TH", "ti": "ET", "tk": "TM", "tl": "PH", "tn": "BW",
        "to": "TO", "tr": "TR", "ts": "ZA", "tt": "RU", "tw": "GH", "ty": "PF",
        "ug": "CN", "uk": "UA", "ur": "PK", "uz": "UZ", "ve": "ZA", "vi": "VN",
        "vo": "EU", "wa": "BE", "wo": "SN", "xh": "ZA", "yi": "IL", "yo": "NG",
        "za": "CN", "zh": "CN", "zu": "ZA",
    ]

    /// Regional-indicator flag emoji for the language. When the BCP-47 tag
    /// includes a 2-letter region subtag that flag is used directly. Otherwise
    /// the language's home country (from `defaultCountry`) supplies the flag.
    /// Returns nil for completely unknown codes.
    public static func flagEmoji(_ bcp47: String) -> String? {
        let parts = bcp47.split(separator: "-").map(String.init)

        // First: use explicit region subtag if present.
        for sub in parts.dropFirst() where sub.count == 2 && sub.allSatisfy({ $0.isLetter }) {
            let region = sub.uppercased()
            let scalars = region.unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }
            if scalars.count == 2 { return String(String.UnicodeScalarView(scalars)) }
        }

        // Second: map the primary language subtag to a default country.
        guard let lang = parts.first?.lowercased() else { return nil }
        if let country = defaultCountry[lang] {
            let scalars = country.unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }
            if scalars.count == 2 { return String(String.UnicodeScalarView(scalars)) }
        }

        return nil
    }

    /// Returns the flag emoji for the language, falling back to 🌐 when
    /// neither a region nor a default country mapping is available.
    public static func flagEmojiOrGlobe(_ bcp47: String) -> String {
        flagEmoji(bcp47) ?? "🌐"
    }

    // MARK: - Validation helpers

    public static func isValidBCP47(_ s: String) -> Bool {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let parts = trimmed.split(separator: "-").map(String.init)
        // Primary subtag must be 2-3 letters (ISO 639-1/2/T/B)
        guard let first = parts.first, (2...3).contains(first.count),
              first.allSatisfy({ $0.isLetter }) else { return false }
        return true
    }
}
