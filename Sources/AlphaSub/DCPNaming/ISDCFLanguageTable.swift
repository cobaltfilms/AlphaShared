import Foundation

// MARK: - ISDCF Language Registry

/// One entry from the ISDCF Digital Cinema Naming Convention (DCNC) language registry.
/// Snapshot of `https://registry.isdcf.com/languages` (schema 1.0.1, 2026-03-03).
///
/// DCNC codes are used in the `<Language>` element of DCP subtitle reels
/// (SMPTE 428-7 and DLP InterOp CineCanvas). BCP-47 / RFC 5646 tags are used
/// in CPL metadata (e.g. `MainSubtitleLanguageList`).
public struct ISDCFLanguageEntry: Codable, Hashable {
    public let rfc5646Tag: String
    public let dcncTag: String?
    public let dcncLanguage: String
    public let use: [Use]
    public let obsoleteDCNCTags: [String]?
    public let comments: [String]?

    public enum Use: String, Codable, Hashable {
        case audio
        case text
        case sign
    }

    public var isTextCapable: Bool { use.contains(.text) }
    public var isAudioCapable: Bool { use.contains(.audio) }
}

/// In-memory snapshot of the ISDCF language registry, loaded from the bundled
/// `isdcf_languages.json` resource.
public enum ISDCFLanguageTable {
    private struct RegistryPayload: Decodable {
        let schemaVersion: String
        let isLatestData: Bool
        let lastModified: String
        let data: [ISDCFLanguageEntry]
    }

    /// Anchor class so we can resolve the resource bundle relative to the
    /// module that contains this code. When the library is statically linked
    /// into the app (SPM default), `Bundle(for: BundleToken.self)` returns
    /// `Bundle.main`, so we must also probe the SPM-generated resource bundle.
    private final class BundleToken {}

    /// Locate and read `isdcf_languages.json`. We try several strategies in
    /// order, never crashing if the resource is missing (graceful degradation
    /// to an empty table instead):
    ///
    /// 1. Load the SPM resource bundle and use its `url(forResource:)` API.
    ///    This mirrors what `Bundle.module` does internally but without the
    ///    `fatalError` if the bundle can't be loaded.
    ///
    /// 2. Direct filesystem search — probes known locations where the resource
    ///    bundle may live at runtime.
    private static func loadRegistryData() -> Data? {
        let resourceName = "isdcf_languages"
        let resourceExtension = "json"
        // SPM names a resource bundle "<PackageName>_<TargetName>.bundle", so
        // the prefix changes whenever the PACKAGE is renamed — and it was
        // hardcoded to "AlphaSub_" here. When the shared code moved into its
        // own package the bundles became "AlphaShared_…", this lookup found
        // nothing, and the table silently degraded to empty: every DCP export
        // lost its DCNC language tag (en-US no longer became "eus") with no
        // error logged anywhere. Only a test caught it.
        //
        // So match on the TARGET suffix, which is the stable half, and
        // discover the actual prefix from disk. The literal names stay as a
        // fast path for the common case.
        let targetSuffixes = ["_AlphaSubDCPNaming.bundle", "_AlphaSubLanguage.bundle"]
        var bundleNames = ["AlphaSub_AlphaSubDCPNaming.bundle", "AlphaSub_AlphaSubLanguage.bundle"]
        do {
            var searched: [URL] = [Bundle.main.bundleURL]
            if let r = Bundle.main.resourceURL { searched.append(r) }
            let token = Bundle(for: BundleToken.self)
            searched.append(token.bundleURL)
            if let r = token.resourceURL { searched.append(r) }
            // …and each of their PARENT directories. Under `swift test` the
            // resource bundle is a sibling of the .xctest bundle in
            // .build/<triple>/debug, not inside it, so scanning only the
            // bundles themselves finds nothing.
            searched.append(contentsOf: searched.map { $0.deletingLastPathComponent() })
            let fm = FileManager.default
            for dir in searched {
                guard let entries = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
                for e in entries where targetSuffixes.contains(where: { e.hasSuffix($0) }) {
                    if !bundleNames.contains(e) { bundleNames.append(e) }
                }
            }
        }

        // Strategy 1: Try to load the SPM resource bundle and use its
        // url(forResource:withExtension:) to find the JSON. This is what
        // Bundle.module does internally, but we avoid its fatalError guard.
        let resourceBundleDirs: [URL] = {
            var dirs: [URL] = []
            for bundleName in bundleNames {
                // Inside a packaged .app, the resource bundle sits alongside the
                // main bundle (Contents/MacOS/AlphaSub.app → sibling bundle).
                dirs.append(Bundle.main.bundleURL.appendingPathComponent(bundleName))
                // Inside a packaged .app, it may also be in Contents/Resources.
                if let resources = Bundle.main.resourceURL {
                    dirs.append(resources.appendingPathComponent(bundleName))
                }
                // The class's own bundle (same as main when statically linked, but
                // correct if ever dynamically linked).
                let token = Bundle(for: BundleToken.self)
                dirs.append(token.bundleURL.appendingPathComponent(bundleName))
                if let tokenResources = token.resourceURL {
                    dirs.append(tokenResources.appendingPathComponent(bundleName))
                }
            }
            return dirs
        }()

        for dir in resourceBundleDirs {
            if let bundle = Bundle(url: dir),
               let url = bundle.url(forResource: resourceName, withExtension: resourceExtension),
               let data = try? Data(contentsOf: url) {
                return data
            }
        }

        // Strategy 2: Direct filesystem search. The SPM debug build produces a
        // *shallow* bundle (JSON at root, no Info.plist) so Bundle(url:) may
        // return nil. The packaged .app uses a nested Contents/Resources layout.
        // We probe for the resource file directly on disk.
        let fm = FileManager.default
        let roots: [URL?] = [
            Bundle.main.resourceURL,
            Bundle.main.bundleURL,
            Bundle(for: BundleToken.self).resourceURL,
            Bundle(for: BundleToken.self).bundleURL,
            Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent(),
        ]
        var relativePaths: [String] = []
        for bundleName in bundleNames {
            relativePaths.append("\(bundleName)/\(resourceName).\(resourceExtension)")                    // shallow (swift build)
            relativePaths.append("\(bundleName)/Contents/Resources/\(resourceName).\(resourceExtension)") // nested (packaged .app)
        }
        relativePaths.append("\(resourceName).\(resourceExtension)")                                      // flat alongside binary
        for root in roots.compactMap({ $0 }) {
            for rel in relativePaths {
                let url = root.appendingPathComponent(rel)
                if fm.fileExists(atPath: url.path),
                   let data = try? Data(contentsOf: url) {
                    return data
                }
            }
        }

        // Strategy 3: Let the main bundle and our token bundle resolve it via
        // their standard resource APIs. This handles cases where the resource
        // is at the top level (not inside a nested .bundle directory).
        for bundle in [Bundle(for: BundleToken.self), Bundle.main] {
            if let res = bundle.url(forResource: resourceName, withExtension: resourceExtension),
               let data = try? Data(contentsOf: res) {
                return data
            }
        }

        return nil
    }

    /// Decoded registry, loaded and parsed exactly once.
    private static let payload: RegistryPayload? = {
        guard let data = loadRegistryData() else { return nil }
        do {
            return try JSONDecoder().decode(RegistryPayload.self, from: data)
        } catch {
            assertionFailure("Failed to decode isdcf_languages.json: \(error)")
            return nil
        }
    }()

    /// Raw registry rows.
    public static let entries: [ISDCFLanguageEntry] = payload?.data ?? []

    /// Date the bundled snapshot was published (from the registry's `lastModified`).
    public static let lastUpdated: Date? = {
        guard let payload else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: payload.lastModified)
    }()

    public static let schemaVersion: String? = payload?.schemaVersion

    // MARK: - Lookup indexes (built once)

    /// BCP-47 (lowercased) → all rows with that tag, in registry order.
    private static let byBCP47: [String: [ISDCFLanguageEntry]] = {
        Dictionary(grouping: entries) { $0.rfc5646Tag.lowercased() }
    }()

    /// DCNC tag (uppercased), including obsolete aliases → first matching row.
    private static let byDCNC: [String: ISDCFLanguageEntry] = {
        var map: [String: ISDCFLanguageEntry] = [:]
        for entry in entries {
            if let tag = entry.dcncTag?.uppercased(), map[tag] == nil { map[tag] = entry }
            for obsolete in entry.obsoleteDCNCTags ?? [] {
                let key = obsolete.uppercased()
                if map[key] == nil { map[key] = entry }
            }
        }
        return map
    }()

    // MARK: - Lookup

    /// Look up by BCP-47 (RFC 5646) tag. Case-insensitive on the primary subtag.
    /// If `textOnly` is true, prefers rows whose `use` includes `.text`; falls back
    /// to any row with that BCP-47 tag.
    public static func entry(forBCP47 tag: String, textOnly: Bool = true) -> ISDCFLanguageEntry? {
        guard let candidates = byBCP47[tag.lowercased()] else { return nil }
        if textOnly {
            return candidates.first(where: { $0.isTextCapable }) ?? candidates.first
        }
        return candidates.first
    }

    /// Look up by DCNC tag (e.g. `EN`, `EUS`, `ZHS`, `LAS`).
    /// Case-insensitive. Also matches rows where the tag appears in `obsoleteDCNCTags`.
    public static func entry(forDCNCTag tag: String) -> ISDCFLanguageEntry? {
        byDCNC[tag.uppercased()]
    }

    /// Return the DCNC tag for a BCP-47 input, or nil if no suitable match.
    /// Falls back to progressively shorter subtag variants (`en-US` → `en`).
    public static func dcnc(forBCP47 tag: String) -> String? {
        guard !tag.isEmpty else { return nil }
        if let direct = entry(forBCP47: tag) { return direct.dcncTag }
        // Progressive fallback: en-US → en, zh-Hant-TW → zh-TW → zh-Hant → zh
        var current = tag
        while let dash = current.lastIndex(of: "-") {
            current = String(current[..<dash])
            if let entry = entry(forBCP47: current) { return entry.dcncTag }
        }
        return nil
    }

    /// Return the BCP-47 tag for a DCNC input, or nil.
    /// Matches both current DCNC codes and obsoleted ones.
    public static func bcp47(forDCNCTag tag: String) -> String? {
        guard let entry = entry(forDCNCTag: tag) else { return nil }
        return entry.rfc5646Tag
    }

    /// All entries that can be used for subtitle text. Sorted by display name.
    public static var allTextLanguages: [ISDCFLanguageEntry] {
        entries
            .filter { $0.isTextCapable }
            .sorted { $0.dcncLanguage.localizedCaseInsensitiveCompare($1.dcncLanguage) == .orderedAscending }
    }

    /// All entries (text + audio + sign), for picker UI that needs every option.
    public static var allLanguages: [ISDCFLanguageEntry] {
        entries.sorted { $0.dcncLanguage.localizedCaseInsensitiveCompare($1.dcncLanguage) == .orderedAscending }
    }

    /// Whether a string looks like a known DCNC tag (case-insensitive).
    public static func isDCNCTag(_ s: String) -> Bool {
        !s.isEmpty && entry(forDCNCTag: s) != nil
    }

    /// Whether a string matches a known BCP-47 tag in the registry.
    public static func isKnownBCP47(_ s: String) -> Bool {
        !s.isEmpty && entry(forBCP47: s) != nil
    }

    /// Returns the lowercase primary language name for DLP InterOp CineCanvas.
    /// The CineCanvas `<Language>` element uses lowercase full names
    /// (e.g. "french", "english", "spanish") rather than DCNC tags.
    /// Falls back to the BCP-47 primary subtag if no match is found.
    public static func interOpLanguageName(for bcp47: String) -> String {
        guard let entry = entry(forBCP47: bcp47) else {
            let primary = bcp47.split(separator: "-").first?.lowercased() ?? bcp47.lowercased()
            return primary
        }
        let fullName = entry.dcncLanguage
        if let range = fullName.range(of: " - ") {
            return String(fullName[..<range.lowerBound]).lowercased()
        }
        if let dash = fullName.firstIndex(of: "-") {
            return String(fullName[..<dash]).lowercased()
        }
        return fullName.lowercased()
    }

    // MARK: - Special codes

    /// The ISDCF "no spoken/subtitle language" code (CTT only).
    public static let noLanguageDCNC = "XX"

    /// The ISDCF "undefined or unknown language" code. Per ISDCF Doc 7 this is
    /// the value that should appear in `<Language>` when the language is unknown.
    public static let undefinedDCNC = "und"
}
