import Foundation

// MARK: - ISO 639 Lookup

/// Minimal ISO 639-1 ↔ ISO 639-2/T (terminologic) ↔ ISO 639-2/B (bibliographic)
/// table covering the ~100 languages that appear in professional subtitling work.
/// DCNC-specific codes and detailed regional variants live in `ISDCFLanguageTable`.
public enum ISO639 {
    /// Each row: ISO 639-1 (2-letter), ISO 639-2/T (3-letter terminologic),
    /// ISO 639-2/B (3-letter bibliographic), canonical BCP-47 primary subtag.
    public struct Entry {
        public let iso639_1: String
        public let iso639_2T: String
        public let iso639_2B: String
        public let bcp47: String
    }

    public static let entries: [Entry] = [
        .init(iso639_1: "aa", iso639_2T: "aar", iso639_2B: "aar", bcp47: "aa"), // Afar
        .init(iso639_1: "ab", iso639_2T: "abk", iso639_2B: "abk", bcp47: "ab"), // Abkhazian
        .init(iso639_1: "af", iso639_2T: "afr", iso639_2B: "afr", bcp47: "af"), // Afrikaans
        .init(iso639_1: "ak", iso639_2T: "aka", iso639_2B: "aka", bcp47: "ak"), // Akan
        .init(iso639_1: "am", iso639_2T: "amh", iso639_2B: "amh", bcp47: "am"), // Amharic
        .init(iso639_1: "ar", iso639_2T: "ara", iso639_2B: "ara", bcp47: "ar"), // Arabic
        .init(iso639_1: "as", iso639_2T: "asm", iso639_2B: "asm", bcp47: "as"), // Assamese
        .init(iso639_1: "ay", iso639_2T: "aym", iso639_2B: "aym", bcp47: "ay"), // Aymara
        .init(iso639_1: "az", iso639_2T: "aze", iso639_2B: "aze", bcp47: "az"), // Azerbaijani
        .init(iso639_1: "ba", iso639_2T: "bak", iso639_2B: "bak", bcp47: "ba"), // Bashkir
        .init(iso639_1: "be", iso639_2T: "bel", iso639_2B: "bel", bcp47: "be"), // Belarusian
        .init(iso639_1: "bg", iso639_2T: "bul", iso639_2B: "bul", bcp47: "bg"), // Bulgarian
        .init(iso639_1: "bh", iso639_2T: "bih", iso639_2B: "bih", bcp47: "bh"), // Bihari
        .init(iso639_1: "bi", iso639_2T: "bis", iso639_2B: "bis", bcp47: "bi"), // Bislama
        .init(iso639_1: "bm", iso639_2T: "bam", iso639_2B: "bam", bcp47: "bm"), // Bambara
        .init(iso639_1: "bn", iso639_2T: "ben", iso639_2B: "ben", bcp47: "bn"), // Bengali
        .init(iso639_1: "bo", iso639_2T: "bod", iso639_2B: "tib", bcp47: "bo"), // Tibetan
        .init(iso639_1: "br", iso639_2T: "bre", iso639_2B: "bre", bcp47: "br"), // Breton
        .init(iso639_1: "bs", iso639_2T: "bos", iso639_2B: "bos", bcp47: "bs"), // Bosnian
        .init(iso639_1: "ca", iso639_2T: "cat", iso639_2B: "cat", bcp47: "ca"), // Catalan
        .init(iso639_1: "ce", iso639_2T: "che", iso639_2B: "che", bcp47: "ce"), // Chechen
        .init(iso639_1: "ch", iso639_2T: "cha", iso639_2B: "cha", bcp47: "ch"), // Chamorro
        .init(iso639_1: "co", iso639_2T: "cos", iso639_2B: "cos", bcp47: "co"), // Corsican
        .init(iso639_1: "cs", iso639_2T: "ces", iso639_2B: "cze", bcp47: "cs"), // Czech
        .init(iso639_1: "cv", iso639_2T: "chv", iso639_2B: "chv", bcp47: "cv"), // Chuvash
        .init(iso639_1: "cy", iso639_2T: "cym", iso639_2B: "wel", bcp47: "cy"), // Welsh
        .init(iso639_1: "da", iso639_2T: "dan", iso639_2B: "dan", bcp47: "da"), // Danish
        .init(iso639_1: "de", iso639_2T: "deu", iso639_2B: "ger", bcp47: "de"), // German
        .init(iso639_1: "dv", iso639_2T: "div", iso639_2B: "div", bcp47: "dv"), // Divehi
        .init(iso639_1: "dz", iso639_2T: "dzo", iso639_2B: "dzo", bcp47: "dz"), // Dzongkha
        .init(iso639_1: "ee", iso639_2T: "ewe", iso639_2B: "ewe", bcp47: "ee"), // Ewe
        .init(iso639_1: "el", iso639_2T: "ell", iso639_2B: "gre", bcp47: "el"), // Greek
        .init(iso639_1: "en", iso639_2T: "eng", iso639_2B: "eng", bcp47: "en"), // English
        .init(iso639_1: "es", iso639_2T: "spa", iso639_2B: "spa", bcp47: "es"), // Spanish
        .init(iso639_1: "et", iso639_2T: "est", iso639_2B: "est", bcp47: "et"), // Estonian
        .init(iso639_1: "eu", iso639_2T: "eus", iso639_2B: "baq", bcp47: "eu"), // Basque
        .init(iso639_1: "fa", iso639_2T: "fas", iso639_2B: "per", bcp47: "fa"), // Persian
        .init(iso639_1: "ff", iso639_2T: "ful", iso639_2B: "ful", bcp47: "ff"), // Fulah
        .init(iso639_1: "fi", iso639_2T: "fin", iso639_2B: "fin", bcp47: "fi"), // Finnish
        .init(iso639_1: "fj", iso639_2T: "fij", iso639_2B: "fij", bcp47: "fj"), // Fijian
        .init(iso639_1: "fo", iso639_2T: "fao", iso639_2B: "fao", bcp47: "fo"), // Faroese
        .init(iso639_1: "fr", iso639_2T: "fra", iso639_2B: "fre", bcp47: "fr"), // French
        .init(iso639_1: "ga", iso639_2T: "gle", iso639_2B: "gle", bcp47: "ga"), // Irish
        .init(iso639_1: "gd", iso639_2T: "gla", iso639_2B: "gla", bcp47: "gd"), // Scottish Gaelic
        .init(iso639_1: "gl", iso639_2T: "glg", iso639_2B: "glg", bcp47: "gl"), // Galician
        .init(iso639_1: "gn", iso639_2T: "grn", iso639_2B: "grn", bcp47: "gn"), // Guarani
        .init(iso639_1: "gu", iso639_2T: "guj", iso639_2B: "guj", bcp47: "gu"), // Gujarati
        .init(iso639_1: "ha", iso639_2T: "hau", iso639_2B: "hau", bcp47: "ha"), // Hausa
        .init(iso639_1: "he", iso639_2T: "heb", iso639_2B: "heb", bcp47: "he"), // Hebrew
        .init(iso639_1: "hi", iso639_2T: "hin", iso639_2B: "hin", bcp47: "hi"), // Hindi
        .init(iso639_1: "hr", iso639_2T: "hrv", iso639_2B: "hrv", bcp47: "hr"), // Croatian
        .init(iso639_1: "ht", iso639_2T: "hat", iso639_2B: "hat", bcp47: "ht"), // Haitian
        .init(iso639_1: "hu", iso639_2T: "hun", iso639_2B: "hun", bcp47: "hu"), // Hungarian
        .init(iso639_1: "hy", iso639_2T: "hye", iso639_2B: "arm", bcp47: "hy"), // Armenian
        .init(iso639_1: "id", iso639_2T: "ind", iso639_2B: "ind", bcp47: "id"), // Indonesian
        .init(iso639_1: "ig", iso639_2T: "ibo", iso639_2B: "ibo", bcp47: "ig"), // Igbo
        .init(iso639_1: "is", iso639_2T: "isl", iso639_2B: "ice", bcp47: "is"), // Icelandic
        .init(iso639_1: "it", iso639_2T: "ita", iso639_2B: "ita", bcp47: "it"), // Italian
        .init(iso639_1: "iu", iso639_2T: "iku", iso639_2B: "iku", bcp47: "iu"), // Inuktitut
        .init(iso639_1: "ja", iso639_2T: "jpn", iso639_2B: "jpn", bcp47: "ja"), // Japanese
        .init(iso639_1: "jv", iso639_2T: "jav", iso639_2B: "jav", bcp47: "jv"), // Javanese
        .init(iso639_1: "ka", iso639_2T: "kat", iso639_2B: "geo", bcp47: "ka"), // Georgian
        .init(iso639_1: "kk", iso639_2T: "kaz", iso639_2B: "kaz", bcp47: "kk"), // Kazakh
        .init(iso639_1: "kl", iso639_2T: "kal", iso639_2B: "kal", bcp47: "kl"), // Kalaallisut
        .init(iso639_1: "km", iso639_2T: "khm", iso639_2B: "khm", bcp47: "km"), // Khmer
        .init(iso639_1: "kn", iso639_2T: "kan", iso639_2B: "kan", bcp47: "kn"), // Kannada
        .init(iso639_1: "ko", iso639_2T: "kor", iso639_2B: "kor", bcp47: "ko"), // Korean
        .init(iso639_1: "ks", iso639_2T: "kas", iso639_2B: "kas", bcp47: "ks"), // Kashmiri
        .init(iso639_1: "ku", iso639_2T: "kur", iso639_2B: "kur", bcp47: "ku"), // Kurdish
        .init(iso639_1: "ky", iso639_2T: "kir", iso639_2B: "kir", bcp47: "ky"), // Kyrgyz
        .init(iso639_1: "la", iso639_2T: "lat", iso639_2B: "lat", bcp47: "la"), // Latin
        .init(iso639_1: "lb", iso639_2T: "ltz", iso639_2B: "ltz", bcp47: "lb"), // Luxembourgish
        .init(iso639_1: "ln", iso639_2T: "lin", iso639_2B: "lin", bcp47: "ln"), // Lingala
        .init(iso639_1: "lo", iso639_2T: "lao", iso639_2B: "lao", bcp47: "lo"), // Lao
        .init(iso639_1: "lt", iso639_2T: "lit", iso639_2B: "lit", bcp47: "lt"), // Lithuanian
        .init(iso639_1: "lv", iso639_2T: "lav", iso639_2B: "lav", bcp47: "lv"), // Latvian
        .init(iso639_1: "mg", iso639_2T: "mlg", iso639_2B: "mlg", bcp47: "mg"), // Malagasy
        .init(iso639_1: "mi", iso639_2T: "mri", iso639_2B: "mao", bcp47: "mi"), // Maori
        .init(iso639_1: "mk", iso639_2T: "mkd", iso639_2B: "mac", bcp47: "mk"), // Macedonian
        .init(iso639_1: "ml", iso639_2T: "mal", iso639_2B: "mal", bcp47: "ml"), // Malayalam
        .init(iso639_1: "mn", iso639_2T: "mon", iso639_2B: "mon", bcp47: "mn"), // Mongolian
        .init(iso639_1: "mr", iso639_2T: "mar", iso639_2B: "mar", bcp47: "mr"), // Marathi
        .init(iso639_1: "ms", iso639_2T: "msa", iso639_2B: "may", bcp47: "ms"), // Malay
        .init(iso639_1: "mt", iso639_2T: "mlt", iso639_2B: "mlt", bcp47: "mt"), // Maltese
        .init(iso639_1: "my", iso639_2T: "mya", iso639_2B: "bur", bcp47: "my"), // Burmese
        .init(iso639_1: "nb", iso639_2T: "nob", iso639_2B: "nob", bcp47: "nb"), // Norwegian Bokmål
        .init(iso639_1: "ne", iso639_2T: "nep", iso639_2B: "nep", bcp47: "ne"), // Nepali
        .init(iso639_1: "nl", iso639_2T: "nld", iso639_2B: "dut", bcp47: "nl"), // Dutch
        .init(iso639_1: "nn", iso639_2T: "nno", iso639_2B: "nno", bcp47: "nn"), // Norwegian Nynorsk
        .init(iso639_1: "no", iso639_2T: "nor", iso639_2B: "nor", bcp47: "no"), // Norwegian
        .init(iso639_1: "oc", iso639_2T: "oci", iso639_2B: "oci", bcp47: "oc"), // Occitan
        .init(iso639_1: "om", iso639_2T: "orm", iso639_2B: "orm", bcp47: "om"), // Oromo
        .init(iso639_1: "or", iso639_2T: "ori", iso639_2B: "ori", bcp47: "or"), // Oriya
        .init(iso639_1: "pa", iso639_2T: "pan", iso639_2B: "pan", bcp47: "pa"), // Punjabi
        .init(iso639_1: "pl", iso639_2T: "pol", iso639_2B: "pol", bcp47: "pl"), // Polish
        .init(iso639_1: "ps", iso639_2T: "pus", iso639_2B: "pus", bcp47: "ps"), // Pushto
        .init(iso639_1: "pt", iso639_2T: "por", iso639_2B: "por", bcp47: "pt"), // Portuguese
        .init(iso639_1: "qu", iso639_2T: "que", iso639_2B: "que", bcp47: "qu"), // Quechua
        .init(iso639_1: "rm", iso639_2T: "roh", iso639_2B: "roh", bcp47: "rm"), // Romansh
        .init(iso639_1: "rn", iso639_2T: "run", iso639_2B: "run", bcp47: "rn"), // Rundi
        .init(iso639_1: "ro", iso639_2T: "ron", iso639_2B: "rum", bcp47: "ro"), // Romanian
        .init(iso639_1: "ru", iso639_2T: "rus", iso639_2B: "rus", bcp47: "ru"), // Russian
        .init(iso639_1: "rw", iso639_2T: "kin", iso639_2B: "kin", bcp47: "rw"), // Kinyarwanda
        .init(iso639_1: "sa", iso639_2T: "san", iso639_2B: "san", bcp47: "sa"), // Sanskrit
        .init(iso639_1: "sd", iso639_2T: "snd", iso639_2B: "snd", bcp47: "sd"), // Sindhi
        .init(iso639_1: "sg", iso639_2T: "sag", iso639_2B: "sag", bcp47: "sg"), // Sango
        .init(iso639_1: "si", iso639_2T: "sin", iso639_2B: "sin", bcp47: "si"), // Sinhala
        .init(iso639_1: "sk", iso639_2T: "slk", iso639_2B: "slo", bcp47: "sk"), // Slovak
        .init(iso639_1: "sl", iso639_2T: "slv", iso639_2B: "slv", bcp47: "sl"), // Slovenian
        .init(iso639_1: "sm", iso639_2T: "smo", iso639_2B: "smo", bcp47: "sm"), // Samoan
        .init(iso639_1: "sn", iso639_2T: "sna", iso639_2B: "sna", bcp47: "sn"), // Shona
        .init(iso639_1: "so", iso639_2T: "som", iso639_2B: "som", bcp47: "so"), // Somali
        .init(iso639_1: "sq", iso639_2T: "sqi", iso639_2B: "alb", bcp47: "sq"), // Albanian
        .init(iso639_1: "sr", iso639_2T: "srp", iso639_2B: "scc", bcp47: "sr"), // Serbian
        .init(iso639_1: "st", iso639_2T: "sot", iso639_2B: "sot", bcp47: "st"), // Southern Sotho
        .init(iso639_1: "su", iso639_2T: "sun", iso639_2B: "sun", bcp47: "su"), // Sundanese
        .init(iso639_1: "sv", iso639_2T: "swe", iso639_2B: "swe", bcp47: "sv"), // Swedish
        .init(iso639_1: "sw", iso639_2T: "swa", iso639_2B: "swa", bcp47: "sw"), // Swahili
        .init(iso639_1: "ta", iso639_2T: "tam", iso639_2B: "tam", bcp47: "ta"), // Tamil
        .init(iso639_1: "te", iso639_2T: "tel", iso639_2B: "tel", bcp47: "te"), // Telugu
        .init(iso639_1: "tg", iso639_2T: "tgk", iso639_2B: "tgk", bcp47: "tg"), // Tajik
        .init(iso639_1: "th", iso639_2T: "tha", iso639_2B: "tha", bcp47: "th"), // Thai
        .init(iso639_1: "ti", iso639_2T: "tir", iso639_2B: "tir", bcp47: "ti"), // Tigrinya
        .init(iso639_1: "tk", iso639_2T: "tuk", iso639_2B: "tuk", bcp47: "tk"), // Turkmen
        .init(iso639_1: "tl", iso639_2T: "tgl", iso639_2B: "tgl", bcp47: "tl"), // Tagalog
        .init(iso639_1: "tn", iso639_2T: "tsn", iso639_2B: "tsn", bcp47: "tn"), // Tswana
        .init(iso639_1: "to", iso639_2T: "ton", iso639_2B: "ton", bcp47: "to"), // Tonga
        .init(iso639_1: "tr", iso639_2T: "tur", iso639_2B: "tur", bcp47: "tr"), // Turkish
        .init(iso639_1: "ts", iso639_2T: "tso", iso639_2B: "tso", bcp47: "ts"), // Tsonga
        .init(iso639_1: "tt", iso639_2T: "tat", iso639_2B: "tat", bcp47: "tt"), // Tatar
        .init(iso639_1: "ug", iso639_2T: "uig", iso639_2B: "uig", bcp47: "ug"), // Uighur
        .init(iso639_1: "uk", iso639_2T: "ukr", iso639_2B: "ukr", bcp47: "uk"), // Ukrainian
        .init(iso639_1: "ur", iso639_2T: "urd", iso639_2B: "urd", bcp47: "ur"), // Urdu
        .init(iso639_1: "uz", iso639_2T: "uzb", iso639_2B: "uzb", bcp47: "uz"), // Uzbek
        .init(iso639_1: "vi", iso639_2T: "vie", iso639_2B: "vie", bcp47: "vi"), // Vietnamese
        .init(iso639_1: "wo", iso639_2T: "wol", iso639_2B: "wol", bcp47: "wo"), // Wolof
        .init(iso639_1: "xh", iso639_2T: "xho", iso639_2B: "xho", bcp47: "xh"), // Xhosa
        .init(iso639_1: "yi", iso639_2T: "yid", iso639_2B: "yid", bcp47: "yi"), // Yiddish
        .init(iso639_1: "yo", iso639_2T: "yor", iso639_2B: "yor", bcp47: "yo"), // Yoruba
        .init(iso639_1: "za", iso639_2T: "zha", iso639_2B: "zha", bcp47: "za"), // Zhuang
        .init(iso639_1: "zh", iso639_2T: "zho", iso639_2B: "chi", bcp47: "zh"), // Chinese
        .init(iso639_1: "zu", iso639_2T: "zul", iso639_2B: "zul", bcp47: "zu"), // Zulu
    ]

    // MARK: - Lookup

    public static func entry(forISO6391 code: String) -> Entry? {
        let lower = code.lowercased()
        return entries.first { $0.iso639_1 == lower }
    }

    public static func iso639_2T(forISO6391 code: String) -> String? {
        entry(forISO6391: code)?.iso639_2T
    }

    public static func iso639_2B(forISO6391 code: String) -> String? {
        entry(forISO6391: code)?.iso639_2B
    }

    public static func bcp47(forISO6391 code: String) -> String? {
        entry(forISO6391: code)?.bcp47
    }

    public static func bcp47(forISO6392T code: String) -> String? {
        let lower = code.lowercased()
        return entries.first { $0.iso639_2T == lower }?.bcp47
    }

    public static func bcp47(forISO6392B code: String) -> String? {
        let lower = code.lowercased()
        return entries.first { $0.iso639_2B == lower }?.bcp47
    }
}
