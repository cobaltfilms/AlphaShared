import Foundation
import AlphaSubCore

/// Wires the real ISDCF / ISO 639 lookups into the `LanguageBaliseProvider`
/// indirection in Core. Call `LanguageBaliseWiring.install()` once at app
/// launch (before any format export runs) to enable rich DCP / EBU STL / ASS
/// language code resolution. Safe to call multiple times.
public enum LanguageBaliseWiring {
    private static var installed = false
    private static let lock = NSLock()

    public static func install() {
        lock.lock()
        defer { lock.unlock() }
        guard !installed else { return }
        installed = true

        LanguageBaliseProvider.dcnc = { bcp47 in
            LanguageCodeNormalizer.toDCNC(bcp47)
        }
        LanguageBaliseProvider.iso639_2B = { bcp47 in
            LanguageCodeNormalizer.toISO639_2B(bcp47)
        }
        LanguageBaliseProvider.interOpName = { bcp47 in
            ISDCFLanguageTable.interOpLanguageName(for: bcp47)
        }
    }
}
