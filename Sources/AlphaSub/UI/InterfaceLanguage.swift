import Foundation

// MARK: - Interface language
//
// Shared by AlphaSUB and AlphaDCP. It lives here rather than in either app
// target because both offer the same picker and must agree on the stored
// value: they read and write the one `AppleLanguages` key, so a user who sets
// French in one and finds English in the other would be looking at a bug.
//
// It is also what picks the localised *content* — the bundled User Guide, and
// the language tag sent with a licence request — so a second, drifting copy
// would silently serve the wrong guide.

/// The interface language the user picks in Preferences. Applied via the
/// standard `AppleLanguages` override, which AppKit reads at launch — so it
/// localises the entire UI, including the system menu bar — and takes effect
/// after a relaunch.
public enum InterfaceLanguage: String, CaseIterable, Identifiable {
    case system, en, fr, de, nl, es, pt, it
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return String(localized: "System default")
        case .en:     return "English"
        case .fr:     return "Français"
        case .de:     return "Deutsch"
        case .nl:     return "Nederlands"
        case .es:     return "Español"
        case .pt:     return "Português"
        case .it:     return "Italiano"
        }
    }

    /// The BCP-47 code written into `AppleLanguages`, or nil for "follow the
    /// system" (which removes the override).
    public var appleCode: String? {
        switch self {
        case .system: return nil
        case .en:     return "en"
        case .fr:     return "fr"
        case .de:     return "de"
        case .nl:     return "nl"
        case .es:     return "es"
        case .pt:     return "pt"
        case .it:     return "it"
        }
    }

    /// A concrete 2-letter language code for picking localized *content* —
    /// the User Guide, server-side emails. Resolves `.system` to the running
    /// locale so it is never nil.
    public static var resolvedLanguageCode: String {
        if let code = current.appleCode { return code }
        return Locale.current.language.languageCode?.identifier ?? "en"
    }

    /// A concrete 2-letter language code for server-side localization (emails).
    public static var emailLanguageCode: String { resolvedLanguageCode }

    /// The currently-effective choice, derived from the stored override.
    public static var current: InterfaceLanguage {
        guard let first = (UserDefaults.standard.array(forKey: "AppleLanguages") as? [String])?.first
        else { return .system }
        if first.hasPrefix("fr") { return .fr }
        if first.hasPrefix("de") { return .de }
        if first.hasPrefix("nl") { return .nl }
        if first.hasPrefix("es") { return .es }
        if first.hasPrefix("pt") { return .pt }
        if first.hasPrefix("it") { return .it }
        if first.hasPrefix("en") { return .en }
        return .system
    }

    public func apply() {
        if let code = appleCode {
            UserDefaults.standard.set([code], forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        }
    }
}
