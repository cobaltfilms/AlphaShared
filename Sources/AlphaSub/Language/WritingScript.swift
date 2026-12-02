import Foundation
import AlphaSubDCPNaming

#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

// MARK: - Writing Script

/// Major writing script used by a piece of text. Used to drive RTL rendering,
/// appropriate smart-quote / smart-dash behaviour, and per-track UI colouring.
public enum WritingScript: String, CaseIterable, Codable, Hashable {
    case latin
    case cyrillic
    case arabic
    case hebrew
    case devanagari
    case thai
    case greek
    case armenian
    case georgian
    case hanSimplified
    case hanTraditional
    case hangul
    case kana
    case other

    public var displayName: String {
        switch self {
        case .latin:           return String(localized: "Latin")
        case .cyrillic:        return String(localized: "Cyrillic")
        case .arabic:          return String(localized: "Arabic")
        case .hebrew:          return String(localized: "Hebrew")
        case .devanagari:      return String(localized: "Devanagari")
        case .thai:            return String(localized: "Thai")
        case .greek:           return String(localized: "Greek")
        case .armenian:        return String(localized: "Armenian")
        case .georgian:        return String(localized: "Georgian")
        case .hanSimplified:   return String(localized: "Han (Simplified)")
        case .hanTraditional:  return String(localized: "Han (Traditional)")
        case .hangul:          return String(localized: "Hangul")
        case .kana:            return String(localized: "Kana")
        case .other:           return String(localized: "Other")
        }
    }

    /// Right-to-left scripts.
    public var isRTL: Bool {
        self == .arabic || self == .hebrew
    }

    /// IANA/BCP-47 subtag for this script (e.g. `Hans`, `Latn`, `Cyrl`, `Arab`).
    public var localeScriptCode: String? {
        switch self {
        case .latin:          return "Latn"
        case .cyrillic:       return "Cyrl"
        case .arabic:         return "Arab"
        case .hebrew:         return "Hebr"
        case .devanagari:     return "Deva"
        case .thai:           return "Thai"
        case .greek:          return "Grek"
        case .armenian:       return "Armn"
        case .georgian:       return "Geor"
        case .hanSimplified:  return "Hans"
        case .hanTraditional: return "Hant"
        case .hangul:         return "Hang"
        case .kana:           return "Kana"
        case .other:          return nil
        }
    }

    // MARK: - Detection

    /// Detect the dominant writing script in `text` using Unicode block ranges.
    /// First non-whitespace character with a recognisable block wins; falls back
    /// to `NLLanguageRecognizer.dominantScript` when no obvious match exists.
    public static func detect(in text: String) -> WritingScript {
        guard !text.isEmpty else { return .latin }

        for scalar in text.unicodeScalars {
            guard !CharacterSet.whitespacesAndNewlines.contains(scalar) else { continue }
            if let script = script(for: scalar.value) { return script }
        }

        #if canImport(NaturalLanguage)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        // NLLanguageRecognizer exposes dominantLanguage (a language), not a
        // writing script. To get the script, look at the language tag's
        // implied script via the BCP-47 subtag (e.g. "zh-Hans" → Hans).
        if let dom = recognizer.dominantLanguage {
            if let entry = ISDCFLanguageTable.entry(forBCP47: dom.rawValue),
               let code = entry.dcncTag,
               code == "ZHS" {
                return .hanSimplified
            }
            if let entry = ISDCFLanguageTable.entry(forBCP47: dom.rawValue),
               let code = entry.dcncTag,
               code == "ZHT" {
                return .hanTraditional
            }
            // Map common primary subtag → script
            let primary = dom.rawValue.split(separator: "-").first.map(String.init) ?? ""
            switch primary {
            case "ja": return .kana
            case "ko": return .hangul
            case "zh": return .hanSimplified   // best-effort
            case "ar": return .arabic
            case "he", "yi": return .hebrew
            case "hi", "ne", "mr", "sa": return .devanagari
            case "th": return .thai
            case "el": return .greek
            case "hy": return .armenian
            case "ka": return .georgian
            case "ru", "uk", "be", "bg", "sr", "mk": return .cyrillic
            case "en", "fr", "de", "es", "it", "pt", "nl", "sv", "da", "no", "fi", "pl", "tr", "cs":
                return .latin
            default: return .other
            }
        }
        #endif
        return .other
    }

    private static func script(for scalar: UInt32) -> WritingScript? {
        switch scalar {
        case 0x0041...0x024F, 0x1E00...0x1EFF, 0x2C60...0x2C7F: // Latin + extended
            return .latin
        case 0x0370...0x03FF, 0x1F00...0x1FFF:                  // Greek + extended
            return .greek
        case 0x0400...0x04FF, 0x0500...0x052F:                  // Cyrillic
            return .cyrillic
        case 0x0530...0x058F:                                    // Armenian
            return .armenian
        case 0x0590...0x05FF:                                    // Hebrew
            return .hebrew
        case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF:
            return .arabic
        case 0x0900...0x097F, 0xA8E0...0xA8FF, 0x1CD0...0x1CFF:  // Devanagari + Vedic
            return .devanagari
        case 0x3040...0x309F, 0x31F0...0x31FF:                   // Hiragana
            return .kana
        case 0x30A0...0x30FF, 0x31C0...0x31EF:                   // Katakana
            return .kana
        case 0x2E80...0x2FFF, 0x3400...0x4DBF, 0xF900...0xFAFF:  // Han (CJK Unified Ideographs part 1+2, compat)
            return .hanSimplified
        case 0x4E00...0x9FFF, 0x20000...0x2A6DF:                 // Han (CJK Unified Ideographs main + ext B)
            // CJK Unified Ideographs are script-agnostic; for a quick heuristic
            // we treat them as Simplified. The more precise NLLanguageRecognizer
            // would be needed to distinguish Hans vs Hant — left to that.
            return .hanSimplified
        case 0xAC00...0xD7AF, 0x1100...0x11FF, 0xA960...0xA97F:  // Hangul
            return .hangul
        case 0x0E00...0x0E7F:                                    // Thai
            return .thai
        case 0x10A0...0x10FF:                                    // Georgian
            return .georgian
        default:
            return nil
        }
    }
}
