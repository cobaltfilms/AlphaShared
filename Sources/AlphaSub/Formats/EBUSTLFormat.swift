import Foundation
import AlphaSubCore

// MARK: - EBU STL (Tech 3264) shared tables & codec
//
// EBU Tech 3264 defines a binary subtitle exchange format: one 1024-byte GSI
// (General Subtitle Information) block followed by N 128-byte TTI (Text and
// Timing Information) blocks. Numeric GSI fields are stored as *ASCII digits*
// (not binary) — a reader does `int(field)` on them, so leaving them as 0x00
// makes conformant tools (e.g. Rougegorge) throw `invalid literal for int()`.
// Timecodes in TTI are four plain bytes HH/MM/SS/FF. Text is ISO 6937 with
// EBU/teletext control codes.

public enum EBUSTL {

    // MARK: Language Code (LC) — EBU Tech 3264 Annex, 1 byte (hex) ↔ BCP-47

    /// EBU LC byte → BCP-47 primary subtag.
    static let lcToBCP47: [UInt8: String] = [
        0x01: "sq", 0x02: "br", 0x03: "ca", 0x04: "hr", 0x05: "cy", 0x06: "cs",
        0x07: "da", 0x08: "de", 0x09: "en", 0x0A: "es", 0x0B: "eo", 0x0C: "et",
        0x0D: "eu", 0x0E: "fo", 0x0F: "fr", 0x10: "fy", 0x11: "ga", 0x12: "gd",
        0x13: "gl", 0x14: "is", 0x15: "it", 0x16: "se", 0x17: "la", 0x18: "lv",
        0x19: "lb", 0x1A: "lt", 0x1B: "hu", 0x1C: "mt", 0x1D: "nl", 0x1E: "no",
        0x1F: "oc", 0x20: "pl", 0x21: "pt", 0x22: "ro", 0x23: "rm", 0x24: "sr",
        0x25: "sk", 0x26: "sl", 0x27: "fi", 0x28: "sv", 0x29: "tr", 0x2A: "nl",
        0x2B: "wa",
    ]

    /// BCP-47 primary subtag → EBU LC byte. Built so the canonical code wins
    /// for languages with two EBU entries (Dutch/Flemish both map to "nl" → 0x1D).
    static let bcp47ToLC: [String: UInt8] = {
        var map: [String: UInt8] = [:]
        for (lc, bcp) in lcToBCP47 where map[bcp] == nil || lc < map[bcp]! {
            map[bcp] = lc
        }
        return map
    }()

    public static func lc(forBCP47 raw: String) -> UInt8? {
        let primary = raw.split(separator: "-").first.map(String.init)?.lowercased() ?? raw.lowercased()
        return bcp47ToLC[primary]
    }

    // MARK: ISO 6937 combining diacritics (0xC0–0xCF prefix the base letter)

    /// ISO 6937 diacritic byte → Unicode combining mark scalar.
    static let diacriticToCombining: [UInt8: Unicode.Scalar] = [
        0xC1: "\u{0300}", // grave
        0xC2: "\u{0301}", // acute
        0xC3: "\u{0302}", // circumflex
        0xC4: "\u{0303}", // tilde
        0xC5: "\u{0304}", // macron
        0xC6: "\u{0306}", // breve
        0xC7: "\u{0307}", // dot above
        0xC8: "\u{0308}", // diaeresis / umlaut
        0xCA: "\u{030A}", // ring above
        0xCB: "\u{0327}", // cedilla
        0xCD: "\u{030B}", // double acute
        0xCE: "\u{0328}", // ogonek
        0xCF: "\u{030C}", // caron / háček
    ]

    static let combiningToDiacritic: [Unicode.Scalar: UInt8] = {
        var map: [Unicode.Scalar: UInt8] = [:]
        for (byte, scalar) in diacriticToCombining { map[scalar] = byte }
        return map
    }()

    // MARK: ISO 6937 standalone letters (G2 right-hand set, ≥ 0xA0)
    //
    // The full ISO/IEC 6937 / ITU T.51 supplementary (G2) set. EBU STL Tech
    // 3264 uses ISO 6937 as its character set (CCT=00), so every byte the G2
    // set defines is representable in an STL file. This is *not* the same as
    // Latin-1 (ISO 8859-1): rows A–B diverge significantly (e.g. 0xA8 is the
    // currency sign ¤, not ¨ diaeresis; 0xA9/0xAA/0xB9/0xBA are curly quotes,
    // not ©/ª/¹/º; 0xD0 is the horizontal bar ―, not Ð).
    //
    // French typography relies on the curly quotes (0xA9 ‘ 0xB9 ’ 0xAA “ 0xBA ”),
    // the guillemets (0xAB « 0xBB »), and the horizontal bar (0xD0 ―) — all of
    // which are in the G2 set but were missing from the earlier, partial
    // mapping, causing the conformance check to flag perfectly representable
    // French text as unrepresentable.

    static let g2ToUnicode: [UInt8: Character] = [
        // Row A — spacing + symbols
        0xA0: "\u{00A0}",   // NBSP
        0xA1: "\u{00A1}",   // ¡
        0xA2: "\u{00A2}",   // ¢
        0xA3: "\u{00A3}",   // £
        0xA4: "\u{0024}",   // $ (dollar sign; ISO 6937 moved ¤ to 0xA8)
        0xA5: "\u{00A5}",   // ¥
        0xA6: "\u{0023}",   // # (number sign; ISO 6937 moved ¦ to 0xD7)
        0xA7: "\u{00A7}",   // §
        0xA8: "\u{00A4}",   // ¤ (international currency sign — NOT ¨ diaeresis)
        0xA9: "\u{2018}",   // ‘ left single quote — NOT ©
        0xAA: "\u{201C}",   // “ left double quote — NOT ª
        0xAB: "\u{00AB}",   // «
        0xAC: "\u{2190}",   // ← — NOT ¬
        0xAD: "\u{2191}",   // ↑ — NOT soft hyphen
        0xAE: "\u{2192}",   // → — NOT ®
        0xAF: "\u{2193}",   // ↓ — NOT ¯
        // Row B — spacing + symbols
        0xB0: "\u{00B0}",   // °
        0xB1: "\u{00B1}",   // ±
        0xB2: "\u{00B2}",   // ²
        0xB3: "\u{00B3}",   // ³
        0xB4: "\u{00D7}",   // × — NOT ´ acute
        0xB5: "\u{00B5}",   // µ
        0xB6: "\u{00B6}",   // ¶
        0xB7: "\u{00B7}",   // ·
        0xB8: "\u{00F7}",   // ÷ — NOT ¸ cedilla
        0xB9: "\u{2019}",   // ’ right single quote — NOT ¹ (¹ is at 0xD1)
        0xBA: "\u{201D}",   // ” right double quote — NOT º (º is at 0xEB)
        0xBB: "\u{00BB}",   // »
        0xBC: "\u{00BC}",   // ¼
        0xBD: "\u{00BD}",   // ½
        0xBE: "\u{00BE}",   // ¾
        0xBF: "\u{00BF}",   // ¿
        // Row D — symbols (row C is diacritics, handled separately)
        0xD0: "\u{2015}",   // ― horizontal bar (quotation dash) — close to U+2014 em dash
        0xD1: "\u{00B9}",   // ¹
        0xD2: "\u{00AE}",   // ®
        0xD3: "\u{00A9}",   // ©
        0xD4: "\u{2122}",   // ™
        0xD5: "\u{266A}",   // ♪
        0xD6: "\u{00AC}",   // ¬
        0xD7: "\u{00A6}",   // ¦
        0xD8: "\u{215B}",   // ⅛
        0xD9: "\u{215C}",   // ⅜
        0xDA: "\u{215D}",   // ⅝
        0xDB: "\u{215E}",   // ⅞
        // Row E — uppercase special letters
        0xE0: "\u{2126}",   // Ω (Ohm sign; visually identical to Ω)
        0xE1: "\u{00C6}",   // Æ
        0xE2: "\u{0110}",   // Đ (D with stroke)
        0xE3: "\u{00AA}",   // ª
        0xE4: "\u{0126}",   // Ħ
        0xE6: "\u{0132}",   // Ĳ
        0xE7: "\u{013F}",   // Ŀ
        0xE8: "\u{0141}",   // Ł
        0xE9: "\u{00D8}",   // Ø
        0xEA: "\u{0152}",   // Œ
        0xEB: "\u{00BA}",   // º
        0xEC: "\u{00DE}",   // Þ
        0xED: "\u{0166}",   // Ŧ
        0xEE: "\u{014A}",   // Ŋ
        0xEF: "\u{0149}",   // ŉ
        // Row F — lowercase special letters
        0xF0: "\u{0138}",   // ĸ
        0xF1: "\u{00E6}",   // æ
        0xF2: "\u{0111}",   // đ
        0xF3: "\u{00F0}",   // ð
        0xF4: "\u{0127}",   // ħ
        0xF5: "\u{0131}",   // ı
        0xF6: "\u{0133}",   // ĳ
        0xF7: "\u{0140}",   // ŀ
        0xF8: "\u{0142}",   // ł
        0xF9: "\u{00F8}",   // ø
        0xFA: "\u{0153}",   // œ
        0xFB: "\u{00DF}",   // ß
        0xFC: "\u{00FE}",   // þ
        0xFD: "\u{0167}",   // ŧ
        0xFE: "\u{014B}",   // ŋ
        0xFF: "\u{00AD}",   // soft hyphen
    ]

    static let unicodeToG2: [Character: UInt8] = {
        var map: [Character: UInt8] = [:]
        for (byte, ch) in g2ToUnicode where map[ch] == nil { map[ch] = byte }
        return map
    }()

    // MARK: Teletext alpha-colour spacing attributes (0x00–0x07)
    //
    // 0x00 AlphaBlack, 0x01 AlphaRed, 0x02 AlphaGreen, 0x03 AlphaYellow,
    // 0x04 AlphaBlue, 0x05 AlphaMagenta, 0x06 AlphaCyan, 0x07 AlphaWhite.
    // The index into `TextColor.teletextColors` matches the code value.

    /// The colour selected by an alpha-colour control code. AlphaWhite is the
    /// teletext default and maps to `nil` (no explicit segment colour).
    static func color(forControlCode code: UInt8) -> TextColor? {
        guard code <= 0x07, code != 0x07 else { return nil }
        return TextColor.teletextColors[Int(code)]
    }

    /// The alpha-colour control code for one of the 8 teletext colours.
    static func controlCode(for color: TextColor) -> UInt8 {
        UInt8(TextColor.teletextColors.firstIndex(of: color.closestTeletextColor) ?? 7)
    }

    // MARK: Text control codes

    static let italicOn: UInt8    = 0x80
    static let italicOff: UInt8   = 0x81
    static let underlineOn: UInt8 = 0x82
    static let underlineOff: UInt8 = 0x83
    static let newline: UInt8     = 0x8A
    static let unused: UInt8      = 0x8F   // fills the remainder of a text field
    static let startBox: UInt8    = 0x0B
    static let endBox: UInt8      = 0x0A
    static let doubleHeight: UInt8 = 0x0D

    static let textFieldLength = 112       // TTI bytes 16..128

    // MARK: Typography normalization (Unicode → ISO 6937 representable)

    /// Common Unicode typography characters that have no exact ISO 6937
    /// codepoint but have a widely-accepted representable equivalent. The
    /// exporter applies this normalization before encoding, so the
    /// conformance check only flags characters that are genuinely
    /// unrepresentable after normalization.
    ///
    /// This is what professional subtitling tools do for EBU STL delivery:
    /// French curly quotes map to the G2 single/double quote characters;
    /// the em dash maps to the G2 horizontal bar (―, 0xD0); the ellipsis
    /// maps to three ASCII dots; the en dash maps to an ASCII hyphen.
    static let typographyNormalization: [Character: String] = [
        // Dashes
        "\u{2014}": "\u{2015}",   // — em dash → ― horizontal bar (G2 0xD0)
        "\u{2013}": "-",          // – en dash → - hyphen
        // Punctuation
        "\u{2026}": "...",        // … ellipsis → three dots
        "\u{00B4}": "'",          // ´ acute spacing → ASCII apostrophe
        "\u{02BC}": "'",          // ʼ modifier letter apostrophe → ASCII
        "\u{02BB}": "'",          // ʻ Hawaiian ʻokina → ASCII
        // Low-9 quotes (German/Dutch/Czech) — not in the G2 set
        "\u{201E}": "\"",         // „ double low-9 → straight double quote
        "\u{201A}": "'",          // ‚ single low-9 → straight single quote
        // Single guillemets — not in the G2 set
        "\u{2039}": "<",          // ‹ single left guillemet → <
        "\u{203A}": ">",          // › single right guillemet → >
        // Euro — not in ISO 6937 (standardized 1992, before the Euro in 1999)
        "\u{20AC}": "EUR",        // € → EUR
        // Fractions → ASCII
        "\u{00BC}": " 1/4",       // ¼ → 1/4
        "\u{00BD}": " 1/2",       // ½ → 1/2
        "\u{00BE}": " 3/4",       // ¾ → 3/4
        // Superscripts → ASCII
        "\u{00B2}": "2",          // ² → 2
        "\u{00B3}": "3",          // ³ → 3
        "\u{00B9}": "1",          // ¹ → 1
        // Icelandic Eth (Ð/ð) — ISO 6937 0xE2 is shared between Đ (stroke)
        // and Ð (Eth); the standard notes them as visually different in
        // lowercase. Normalize Eth → D-with-stroke so it encodes to 0xE2/0xF2.
        "\u{00D0}": "\u{0110}",   // Ð → Đ (D with stroke, G2 0xE2)
        "\u{00F0}": "\u{0111}",   // ð → đ (d with stroke, G2 0xF2)
        // Romanian comma-below → cedilla (ISO 6937 only has cedilla variants)
        "\u{0219}": "\u{015F}",   // ș → ş (cedilla)
        "\u{021B}": "\u{0163}",   // ț → ţ (cedilla)
        "\u{0218}": "\u{015E}",   // Ș → Ş (cedilla)
        "\u{021A}": "\u{0162}",   // Ț → Ţ (cedilla)
    ]

    /// Normalize `text` so that common Unicode typography characters are
    /// replaced by their ISO 6937-representable equivalents. Characters that
    /// are directly representable (including the G2 curly quotes ‘ ’ “ ” and
    /// guillemets « ») pass through unchanged.
    ///
    /// Call this before `encodeLine` / `unrepresentable` so the check reports
    /// only characters that are genuinely unrepresentable after normalization.
    public static func normalizeForISO6937(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text {
            if let replacement = typographyNormalization[ch] {
                out.append(replacement)
            } else {
                out.append(ch)
            }
        }
        return out
    }

    // MARK: ISO 6937 encoding (Unicode → bytes)

    /// Characters in `text` that ISO 6937 cannot represent, *after* applying
    /// `normalizeForISO6937`. These are the characters that will actually be
    /// exported as `?`. Used by the export conformance check.
    public static func unrepresentable(in text: String) -> [Character] {
        let normalized = normalizeForISO6937(text)
        var seen: Set<Character> = []
        var result: [Character] = []
        for ch in normalized where ch != "?" && !ch.isNewline {
            if encodeLine(String(ch)) == [0x3F], !seen.contains(ch) {
                seen.insert(ch)
                result.append(ch)
            }
        }
        return result
    }

    /// Encode a single display line (no newlines) to ISO 6937 bytes.
    /// Applies `normalizeForISO6937` first so common typography (em dash,
    /// ellipsis, etc.) maps to representable equivalents.
    static func encodeLine(_ line: String) -> [UInt8] {
        let normalized = normalizeForISO6937(line)
        var out: [UInt8] = []
        // Decompose so accented letters become base + combining mark.
        for scalarCluster in normalized.unicodeScalars.precomposedToDecomposedRuns() {
            out.append(contentsOf: scalarCluster)
        }
        return out
    }

    // MARK: ISO 6937 decoding (bytes → Unicode), control codes handled by caller

    /// Decode a run of ISO 6937 text bytes (already stripped of control codes
    /// other than diacritic prefixes) into a Swift string.
    static func decodeText(_ bytes: [UInt8]) -> String {
        var scalars = String.UnicodeScalarView()
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if let combining = diacriticToCombining[b] {
                // Diacritic prefixes the following base character.
                let baseByte = (i + 1 < bytes.count) ? bytes[i + 1] : 0x20
                let base = scalarForByte(baseByte)
                var s = String(String.UnicodeScalarView([base, combining]))
                s = s.precomposedStringWithCanonicalMapping
                scalars.append(contentsOf: s.unicodeScalars)
                i += 2
            } else {
                scalars.append(scalarForByte(b))
                i += 1
            }
        }
        return String(scalars)
    }

    private static func scalarForByte(_ b: UInt8) -> Unicode.Scalar {
        if b >= 0x20 && b <= 0x7E { return Unicode.Scalar(b) }       // ASCII
        if let ch = g2ToUnicode[b], let s = ch.unicodeScalars.first { return s }
        return Unicode.Scalar(b)                                      // best effort
    }
}

private extension String.UnicodeScalarView {
    /// Yields, per source scalar, the ISO 6937 byte sequence (diacritic prefix +
    /// base for accented letters, single byte otherwise).
    func precomposedToDecomposedRuns() -> [[UInt8]] {
        var result: [[UInt8]] = []
        for scalar in self {
            let ch = Character(scalar)
            if scalar.value >= 0x20 && scalar.value <= 0x7E {
                result.append([UInt8(scalar.value)])
                continue
            }
            if let g2 = EBUSTL.unicodeToG2[ch] {
                result.append([g2])
                continue
            }
            // Try canonical decomposition into base + combining mark(s).
            let decomposed = String(scalar).decomposedStringWithCanonicalMapping.unicodeScalars
            if decomposed.count >= 2,
               let base = decomposed.first,
               base.value >= 0x20 && base.value <= 0x7E {
                var bytes: [UInt8] = []
                // ISO 6937 places the diacritic byte *before* the base letter.
                for mark in decomposed.dropFirst() {
                    if let dia = EBUSTL.combiningToDiacritic[mark] { bytes.append(dia) }
                }
                bytes.append(UInt8(base.value))
                if bytes.count >= 2 { result.append(bytes); continue }
            }
            // Unmappable — approximate with '?'.
            result.append([0x3F])
        }
        return result
    }
}

// MARK: - Export settings (driven by the STL export dialog)

public struct STLExportSettings {
    public enum DisplayMode: Int { case open = 0, teletextL1 = 1, teletextL2 = 2 }

    public var displayMode: DisplayMode
    public var forArte: Bool
    public var forceYellow: Bool
    public var offset: Timecode?
    public var languageCode: UInt8?       // explicit LC override; nil = derive from track
    public var country: String
    public var originalTitle: String?     // OPT — nil = use track name
    public var originalEpisode: String
    public var translatedTitle: String
    public var translatedEpisode: String
    public var translator: String
    public var translatorContact: String
    public var creationDate: String?      // YYMMDD — nil = today
    public var revisionDate: String?      // YYMMDD — nil = today

    public init() {
        displayMode = .teletextL2
        forArte = false
        forceYellow = false
        offset = nil
        languageCode = nil
        country = ""
        originalTitle = nil
        originalEpisode = ""
        translatedTitle = ""
        translatedEpisode = ""
        translator = ""
        translatorContact = ""
        creationDate = nil
        revisionDate = nil
    }

    /// Reconstruct settings from `ExportOptions.extra` string keys.
    public init(extra: [String: String]) {
        self.init()
        if let m = extra["stl_dsc"], let v = Int(m), let mode = DisplayMode(rawValue: v) {
            displayMode = mode
        }
        forArte = extra["stl_for_arte"] == "1"
        forceYellow = extra["stl_force_yellow"] == "1"
        if let lc = extra["stl_lc"], let v = UInt8(lc) { languageCode = v }
        country = extra["stl_country"] ?? ""
        originalTitle = extra["stl_opt"]
        originalEpisode = extra["stl_oet"] ?? ""
        translatedTitle = extra["stl_tpt"] ?? ""
        translatedEpisode = extra["stl_tet"] ?? ""
        translator = extra["stl_tn"] ?? ""
        translatorContact = extra["stl_tcd"] ?? ""
        creationDate = extra["stl_cd"]
        revisionDate = extra["stl_rd"]
        if let tc = extra["stl_offset_frames"], let frames = Int64(tc) {
            offset = Timecode(totalFrames: frames, frameRate: .fps25)
        }
    }
}

// MARK: - EBU STL Importer

public struct EBUSTLImporter: FormatImporter {
    public static let formatID = FormatID.stl
    public static let formatName = String(localized: "EBU STL (Tech 3264)")
    public static let fileExtensions = ["stl"]

    public static func canImport(_ data: Data) -> Bool {
        guard data.count >= 11 else { return false }
        // CPN is 3 ASCII digits, DFC begins "STL".
        let cpn = data[data.startIndex ..< data.startIndex + 3]
        let dfc = data[data.startIndex + 3 ..< data.startIndex + 6]
        let cpnOK = cpn.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
        let dfcOK = String(data: dfc, encoding: .ascii) == "STL"
        return cpnOK && dfcOK
    }

    public static func `import`(_ data: Data, options: ImportOptions? = nil) throws -> [Track] {
        let opts = options ?? ImportOptions()
        guard data.count >= 1024 else {
            throw FormatError.invalidData("EBU STL file too small — need at least 1024 bytes for GSI")
        }

        let gsi = parseGSI(Data(data.prefix(1024)))
        let frameRate = opts.targetFrameRate ?? gsi.frameRate

        var subtitles: [Subtitle] = []
        var offset = 1024
        while offset + 128 <= data.count {
            let block = Data(data[offset ..< offset + 128])
            if let sub = parseTTI(block, frameRate: frameRate) {
                appendTTI(sub, into: &subtitles)
            }
            offset += 128
        }

        // EBU STL always carries the frame rate in the GSI's DFC field, so
        // record it on the track.
        var track = Track(
            name: gsi.title,
            language: LanguageCode(gsi.languageCode),
            subtitles: subtitles,
            formatOrigin: "stl",
            metadata: gsi.metadata,
            frameRate: opts.targetFrameRate ?? gsi.frameRate
        )
        track.timecodeOffset = gsi.timecodeOffset
        return [track]
    }

    // A TTI block may be an extension (EBN < 0xFF and not the first) continuing
    // the previous subtitle's text. We merge those into the last subtitle.
    private static func appendTTI(_ parsed: ParsedTTI, into subtitles: inout [Subtitle]) {
        if parsed.isExtension, var last = subtitles.last {
            last.textBlocks.append(contentsOf: parsed.subtitle.textBlocks)
            subtitles[subtitles.count - 1] = last
        } else {
            subtitles.append(parsed.subtitle)
        }
    }

    // MARK: GSI

    private struct GSIInfo {
        var title: String
        var languageCode: String
        var frameRate: FrameRate
        var timecodeOffset: Timecode?
        var metadata: FormatMetadata
    }

    private static func parseGSI(_ gsi: Data) -> GSIInfo {
        func field(_ start: Int, _ length: Int) -> String {
            let lo = gsi.startIndex + start
            let hi = lo + length
            guard hi <= gsi.endIndex else { return "" }
            let raw = String(data: gsi[lo ..< hi], encoding: .isoLatin1) ?? ""
            return raw.trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
        }

        let dfc = field(3, 8)
        let frameRate = frameRate(forDFC: dfc)

        // LC: 2 hex chars at offset 14.
        let lcHex = field(14, 2)
        let language: String
        if let lcByte = UInt8(lcHex, radix: 16), let bcp = EBUSTL.lcToBCP47[lcByte] {
            language = bcp
        } else {
            language = ""
        }

        var title = field(16, 32)                    // OPT
        if title.isEmpty { title = field(80, 32) }   // fall back to TPT (translated)
        if title.isEmpty { title = "EBU STL Import" }

        let tcp = field(256, 8)                       // start-of-programme timecode
        let timecodeOffset = parseHHMMSSFF(tcp, frameRate: frameRate)

        var meta: FormatMetadata = [
            "gsi_dfc": dfc,
            "gsi_dsc": field(11, 1),
            "gsi_cct": field(12, 2),
            "gsi_lc": lcHex,
            "gsi_co": field(274, 3),
            "gsi_cd": field(224, 6),
            "gsi_rd": field(230, 6),
        ]
        let oet = field(48, 32); if !oet.isEmpty { meta["gsi_oet"] = oet }
        let tpt = field(80, 32); if !tpt.isEmpty { meta["gsi_tpt"] = tpt }
        let tet = field(112, 32); if !tet.isEmpty { meta["gsi_tet"] = tet }
        let tn  = field(144, 32); if !tn.isEmpty  { meta["gsi_tn"]  = tn }
        let tcd = field(176, 32); if !tcd.isEmpty { meta["gsi_tcd"] = tcd }

        return GSIInfo(title: title, languageCode: language, frameRate: frameRate,
                       timecodeOffset: timecodeOffset, metadata: meta)
    }

    private static func frameRate(forDFC dfc: String) -> FrameRate {
        let s = dfc.trimmingCharacters(in: .whitespaces).uppercased()
        switch s {
        case let x where x.hasPrefix("STL23"): return .fps23_976
        case let x where x.hasPrefix("STL24"): return .fps24
        case let x where x.hasPrefix("STL25"): return .fps25
        case let x where x.hasPrefix("STL30"): return .fps29_97_ndf
        default: return .fps25
        }
    }

    // MARK: TTI

    private struct ParsedTTI {
        var subtitle: Subtitle
        var isExtension: Bool
    }

    private static func parseTTI(_ tti: Data, frameRate: FrameRate) -> ParsedTTI? {
        guard tti.count >= 128 else { return nil }
        let base = tti.startIndex
        func byte(_ i: Int) -> UInt8 { tti[base + i] }

        let ebn = byte(3)
        let isExtension = ebn != 0xFF && ebn != 0x00   // continuation block

        let tci = Timecode(h: Int(byte(5)), m: Int(byte(6)), s: Int(byte(7)),
                           f: Int(byte(8)), frameRate: frameRate)
        let tco = Timecode(h: Int(byte(9)), m: Int(byte(10)), s: Int(byte(11)),
                           f: Int(byte(12)), frameRate: frameRate)

        let vp = byte(13)
        // JC (byte 14): 00 = unchanged, 01 = left, 02 = centred, 03 = right.
        let jc = byte(14)
        let cf = byte(15)
        let isComment = cf == 0x01

        let textBytes = (16..<128).map { byte($0) }
        let blocks = decodeTextField(textBytes)

        let position: VerticalPosition
        if vp >= 1 && vp <= 23 { position = .row(Int(vp)) } else { position = .bottom }

        let alignment: TextAlignment
        switch jc {
        case 0x01: alignment = .left
        case 0x03: alignment = .right
        default:   alignment = .center
        }

        let sub = Subtitle(
            startTime: tci,
            endTime: tco,
            textBlocks: blocks,
            verticalPosition: position,
            horizontalPosition: .centered,
            alignment: alignment,
            useCustomPosition: position != .bottom || alignment != .center,
            isForced: false,
            isMusic: false,
            isOffSpeech: isComment,
            isNewScene: false
        )
        return ParsedTTI(subtitle: sub, isExtension: isExtension)
    }

    /// Decode a 112-byte TTI text field: split on newline (0x8A), strip teletext
    /// control codes, honour italic toggles and alpha-colour codes, decode
    /// ISO 6937 letters.
    private static func decodeTextField(_ bytes: [UInt8]) -> [TextBlock] {
        var blocks: [TextBlock] = []
        var segments: [TextSegment] = []
        var runBytes: [UInt8] = []
        var italic = false
        var color: TextColor?

        func flushRun() {
            guard !runBytes.isEmpty else { return }
            let text = EBUSTL.decodeText(runBytes)
            if !text.isEmpty {
                segments.append(TextSegment(text: text, style: italic ? .italic : [], color: color))
            }
            runBytes.removeAll(keepingCapacity: true)
        }
        func flushLine() {
            flushRun()
            if !segments.isEmpty { blocks.append(TextBlock(segments: segments)) }
            segments.removeAll(keepingCapacity: true)
            color = nil                                // each teletext row starts white
        }

        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            switch b {
            case EBUSTL.unused:
                i += 1                                 // padding — skip
            case EBUSTL.newline:
                flushLine()
                i += 1
            case EBUSTL.italicOn:
                flushRun(); italic = true; i += 1
            case EBUSTL.italicOff:
                flushRun(); italic = false; i += 1
            case 0x00...0x07:
                // Teletext alpha-colour spacing attribute — starts a new
                // coloured run (AlphaWhite maps back to the nil default).
                flushRun()
                color = EBUSTL.color(forControlCode: b)
                i += 1
            case 0x08...0x1F:
                // Other teletext spacing attributes (box, size, mosaics) — not text.
                i += 1
            case 0x82...0x8F:
                // Other C1 attributes (underline, box on/off) — skip.
                i += 1
            case 0xC0...0xCF:
                // Diacritic + following base byte; keep the pair for the decoder.
                runBytes.append(b)
                if i + 1 < bytes.count { runBytes.append(bytes[i + 1]); i += 2 } else { i += 1 }
            default:
                runBytes.append(b)
                i += 1
            }
        }
        flushLine()
        return blocks
    }

    private static func parseHHMMSSFF(_ s: String, frameRate: FrameRate) -> Timecode? {
        guard s.count == 8, s.allSatisfy({ $0.isNumber }) else { return nil }
        let d = Array(s)
        func n(_ a: Int, _ b: Int) -> Int { Int(String([d[a], d[b]])) ?? 0 }
        let tc = Timecode(h: n(0, 1), m: n(2, 3), s: n(4, 5), f: n(6, 7), frameRate: frameRate)
        return tc.totalFrames == 0 ? nil : tc
    }
}

// MARK: - EBU STL Exporter

public struct EBUSTLExporter: FormatExporter {
    public static let formatID = FormatID.stl
    public static let formatName = String(localized: "EBU STL (Tech 3264)")
    public static let fileExtension = "stl"

    public static func export(_ tracks: [Track], options: ExportOptions? = nil) throws -> Data {
        let opts = options ?? ExportOptions()
        guard let track = tracks.first else {
            throw FormatError.invalidData("No tracks to export")
        }
        let frameRate = opts.sourceFrameRate ?? track.subtitles.first?.startTime.frameRate ?? .fps25
        let settings = STLExportSettings(extra: opts.extra)

        var output = buildGSI(track: track, frameRate: frameRate, settings: settings)
        for (index, sub) in track.subtitles.enumerated() {
            output.append(buildTTI(subtitle: sub, index: index, frameRate: frameRate, settings: settings))
        }
        return output
    }

    // MARK: GSI

    private static func buildGSI(track: Track, frameRate: FrameRate, settings: STLExportSettings) -> Data {
        var gsi = Data(repeating: 0x20, count: 1024)   // space-filled per spec

        func put(_ start: Int, _ string: String, length: Int, padDigit: Bool = false) {
            let pad: Character = padDigit ? "0" : " "
            var s = string
            if s.count > length { s = String(s.prefix(length)) }
            else { s = padDigit ? String(repeating: pad, count: length - s.count) + s
                               : s.padding(toLength: length, withPad: " ", startingAt: 0) }
            let bytes = Array(s.unicodeScalars.map { UInt8($0.value & 0xFF) }.prefix(length))
            for (i, b) in bytes.enumerated() { gsi[gsi.startIndex + start + i] = b }
        }

        put(0, "850", length: 3)                                    // CPN — code page 850
        put(3, dfcForFrameRate(frameRate), length: 8)               // DFC
        put(11, String(settings.displayMode.rawValue), length: 1)   // DSC
        put(12, "00", length: 2)                                    // CCT — Latin (ISO 6937)

        // LC — explicit override, else derive from the track's language.
        let lcByte = settings.languageCode ?? EBUSTL.lc(forBCP47: track.language.rawValue) ?? 0x00
        put(14, String(format: "%02X", lcByte), length: 2)

        put(16, settings.originalTitle ?? track.name, length: 32)   // OPT
        put(48, settings.originalEpisode, length: 32)               // OET
        put(80, settings.translatedTitle, length: 32)               // TPT
        put(112, settings.translatedEpisode, length: 32)            // TET
        put(144, settings.translator, length: 32)                   // TN
        put(176, settings.translatorContact, length: 32)            // TCD
        put(208, "", length: 16)                                    // SLR

        let today = todayYYMMDD()
        put(224, settings.creationDate ?? today, length: 6, padDigit: true)   // CD
        put(230, settings.revisionDate ?? today, length: 6, padDigit: true)   // RD
        put(236, "00", length: 2, padDigit: true)                   // RN

        let count = track.subtitles.count
        put(238, String(count), length: 5, padDigit: true)         // TNB
        put(243, String(count), length: 5, padDigit: true)         // TNS
        put(248, "001", length: 3, padDigit: true)                 // TNG

        let mnc = max(track.subtitles.flatMap { $0.textBlocks.map { $0.plainText.count } }.max() ?? 40, 40)
        put(251, String(min(mnc, 99)), length: 2, padDigit: true)  // MNC
        put(253, "23", length: 2, padDigit: true)                  // MNR (fixed 23)
        put(255, "1", length: 1)                                   // TCS

        // TCP — start-of-programme; TCF — first in-cue.
        let offset = settings.offset
        put(256, hhmmssff(applyOffset(Timecode(h: 0, m: 0, s: 0, f: 0, frameRate: frameRate), offset)), length: 8)
        let firstCue = track.subtitles.first?.startTime ?? Timecode(h: 0, m: 0, s: 0, f: 0, frameRate: frameRate)
        put(264, hhmmssff(applyOffset(firstCue, offset)), length: 8)        // TCF

        put(272, "1", length: 1)                                   // TND
        put(273, "1", length: 1)                                   // DSN
        put(274, settings.country.isEmpty ? "   " : settings.country, length: 3) // CO
        // PUB / EN / ECD / spare / UDA remain space-filled.

        return gsi
    }

    // MARK: TTI

    private static func buildTTI(subtitle: Subtitle, index: Int, frameRate: FrameRate, settings: STLExportSettings) -> Data {
        var tti = Data(count: 128)
        func set(_ i: Int, _ b: UInt8) { tti[tti.startIndex + i] = b }

        set(0, 0)                                  // SGN
        let sn = UInt16(index & 0xFFFF)
        set(1, UInt8(sn & 0xFF))                   // SN low (little-endian)
        set(2, UInt8((sn >> 8) & 0xFF))            // SN high
        set(3, 0xFF)                               // EBN — last/only block
        set(4, 0)                                  // CS

        let tci = applyOffset(subtitle.startTime, settings.offset).components
        set(5, UInt8(clamping: tci.h)); set(6, UInt8(clamping: tci.m))
        set(7, UInt8(clamping: tci.s)); set(8, UInt8(clamping: tci.f))
        let tco = applyOffset(subtitle.endTime, settings.offset).components
        set(9, UInt8(clamping: tco.h)); set(10, UInt8(clamping: tco.m))
        set(11, UInt8(clamping: tco.s)); set(12, UInt8(clamping: tco.f))

        set(13, verticalPosition(for: subtitle))  // VP
        set(14, justification(for: subtitle.alignment))  // JC
        set(15, 0)                                 // CF — normal subtitle

        let textBytes = encodeTextField(subtitle, settings: settings)
        for (i, b) in textBytes.enumerated() where i < EBUSTL.textFieldLength {
            set(16 + i, b)
        }
        // Pad the remainder of the text field with the "unused" code.
        for i in textBytes.count..<EBUSTL.textFieldLength {
            set(16 + i, EBUSTL.unused)
        }
        return tti
    }

    /// Build the 112-byte text field: per-row teletext prefixes (mode dependent),
    /// ISO 6937 letters with italic toggles, rows joined by newline.
    private static func encodeTextField(_ subtitle: Subtitle, settings: STLExportSettings) -> [UInt8] {
        let teletext = settings.displayMode != .open
        let double = settings.forArte             // ARTE uses double-height rows
        var out: [UInt8] = []

        for (rowIndex, block) in subtitle.textBlocks.enumerated() {
            if rowIndex > 0 {
                out.append(EBUSTL.newline)
                if teletext { out.append(EBUSTL.newline) }   // doubled in teletext
            }
            if teletext {
                if double { out.append(EBUSTL.doubleHeight) }
                if settings.forceYellow { out.append(0x03) }  // yellow alpha colour
                out.append(EBUSTL.startBox); out.append(EBUSTL.startBox)
            }
            // Each teletext row starts in AlphaWhite; an alpha-colour code is
            // emitted only when a segment's colour differs from the current
            // one. Never in open-subtitle mode, and forceYellow overrides any
            // per-segment colours (the whole file is forced yellow).
            var currentColorCode: UInt8 = 0x07
            for segment in block.segments {
                if teletext && !settings.forceYellow {
                    let code = segment.color.map { EBUSTL.controlCode(for: $0) } ?? 0x07
                    if code != currentColorCode {
                        out.append(code)
                        currentColorCode = code
                    }
                }
                let isItalic = segment.style.contains(.italic)
                if isItalic { out.append(EBUSTL.italicOn) }
                out.append(contentsOf: EBUSTL.encodeLine(segment.text))
                if isItalic { out.append(EBUSTL.italicOff) }
            }
            if teletext {
                out.append(EBUSTL.endBox); out.append(EBUSTL.endBox)
            }
            if out.count >= EBUSTL.textFieldLength { break }
        }
        if out.count > EBUSTL.textFieldLength { out = Array(out.prefix(EBUSTL.textFieldLength)) }
        return out
    }

    private static func verticalPosition(for subtitle: Subtitle) -> UInt8 {
        switch subtitle.verticalPosition {
        case .row(let r):       return UInt8(max(1, min(23, r)))
        case .lineShift(let s): return UInt8(max(1, min(23, 22 - s)))
        case .percentage(let p): return UInt8(max(1, min(23, Int(((100.0 - p) / 100.0) * 23.0))))
        case .safeArea(let pos):
            switch pos {
            case .top:    return 1
            case .center: return 11
            case .bottom: return 20
            }
        }
    }

    private static func justification(for alignment: TextAlignment) -> UInt8 {
        switch alignment {
        case .left, .start: return 1
        case .center:       return 2
        case .right, .end:  return 3
        }
    }

    private static func dfcForFrameRate(_ frameRate: FrameRate) -> String {
        switch frameRate {
        case .fps23_976:                   return "STL23.01"
        case .fps24, .fps47_952, .fps48:   return "STL24.01"
        case .fps29_97_ndf, .fps29_97_df, .fps30, .fps59_94_ndf:
            return "STL30.01"
        default:                           return "STL25.01"
        }
    }

    private static func applyOffset(_ tc: Timecode, _ offset: Timecode?) -> Timecode {
        guard let offset = offset, offset.totalFrames != 0 else { return tc }
        let frames = tc.totalFrames + offset.totalFrames
        return Timecode(totalFrames: max(0, frames), frameRate: tc.frameRate)
    }

    private static func hhmmssff(_ tc: Timecode) -> String {
        let c = tc.components
        return String(format: "%02d%02d%02d%02d", c.h, c.m, c.s, c.f)
    }

    private static func todayYYMMDD() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyMMdd"
        return f.string(from: Date())
    }
}
