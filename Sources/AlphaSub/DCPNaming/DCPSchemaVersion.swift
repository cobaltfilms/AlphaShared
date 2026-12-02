import Foundation
import AlphaSubCore

// MARK: - DCP Schema Version

/// SMPTE 428-7 schema versions AlphaSub can export.
///
/// - `v2007`: original, namespace `…/428-7/2007/DCST`. No `Direction`/
///   `Hposition` on `<Text>`, no `FadeUpTime`/`FadeDownTime`, `LoadFont ID`.
/// - `v2010`: namespace `…/428-7/2010/DCST`. Adds `Direction`/`Hposition` on
///   `<Text>`, adds `FadeUpTime`/`FadeDownTime` on `<Subtitle>`, `LoadFont Id`.
/// - `v2014`: namespace `…/428-7/2014/DCST`. Current, full feature set.
/// - `latest`: alias for `v2014`. The default and what most new DCPs use.
public enum DCPSchemaVersion: String, CaseIterable, Codable, Hashable {
    case v2007
    case v2010
    case v2014
    case latest

    public var displayName: String {
        switch self {
        case .v2007:   return "SMPTE 428-7:2007"
        case .v2010:   return "SMPTE 428-7:2010"
        case .v2014:   return "SMPTE 428-7:2014"
        case .latest:  return "Latest (2014)"
        }
    }

    public var namespaceURI: String {
        switch self {
        case .v2007:  return "http://www.smpte-ra.org/schemas/428-7/2007/DCST"
        case .v2010:  return "http://www.smpte-ra.org/schemas/428-7/2010/DCST"
        case .v2014:  return "http://www.smpte-ra.org/schemas/428-7/2014/DCST"
        case .latest: return "http://www.smpte-ra.org/schemas/428-7/2014/DCST"
        }
    }

    /// Whether `<Text>` should include `Direction` and `Hposition` attributes.
    public var supportsTextDirection: Bool {
        self != .v2007
    }

    /// Whether `<Subtitle>` should include `FadeUpTime` / `FadeDownTime`.
    public var supportsFadeTimes: Bool {
        self != .v2007
    }

    /// `<LoadFont>` attribute name: `ID` in 2007 AND 2014, `Id` in 2010 only.
    ///
    /// Must agree with the exporter's private copy in `DCPSMPTEFormat`, which
    /// was validated against an EasyDCP-accepted 2014 sample. This one said
    /// `Id` for 2014 — the spelling behind EasyDCP error 60003 ("attribute
    /// 'Id' is not allowed") — and only escaped shipping because nothing read
    /// it. `DCPSMPTELanguageTests.testExporterLoadFontAgreesWithDCPSchemaVersion`
    /// holds the two together.
    public var loadFontAttributeCase: String {
        self == .v2010 ? "Id" : "ID"
    }

    /// Resolve the version from `ExportOptions.extra["smpte_schema_version"]`.
    public static func fromExportOptions(_ options: ExportOptions?) -> DCPSchemaVersion {
        guard let raw = options?.extra["smpte_schema_version"], !raw.isEmpty else { return .latest }
        if let v = DCPSchemaVersion(rawValue: raw) { return v }
        if raw == "2007" { return .v2007 }
        if raw == "2010" { return .v2010 }
        if raw == "2014" { return .v2014 }
        if raw == "latest" { return .latest }
        return .latest
    }
}
