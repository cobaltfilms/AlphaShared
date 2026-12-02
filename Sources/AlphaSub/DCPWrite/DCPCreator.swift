import Foundation

// MARK: - Who wrote this package
//
// The `<Creator>` string stamped into every package XML (CPL, PKL, ASSETMAP),
// and mirrored into the MXF Identification set by `ASDCPBridge`'s
// `default_writer_info`. Product plus version, e.g. "AlphaDCP 1.0.0b12".
//
// Both halves are read from the running bundle at launch, so a version bump in
// the plist is the only edit a release needs. The old MXF Identification hard
// coded `ProductVersion = "1.0"`, which was wrong on every build ever shipped
// and silently so — nothing in the app displays it, only third-party tools
// dumping the MXF header.
//
// `Creator` names the software; `Issuer` names the facility. They are separate
// fields and this touches only the first.

public enum DCPCreator {

    /// Pure formatting, kept separate so it can be pinned by tests without a
    /// bundle. An empty or absent version degrades to the bare product name
    /// rather than emitting a dangling space.
    public static func string(product: String, version: String?) -> String {
        guard let version, !version.isEmpty else { return product }
        return "\(product) \(version)"
    }

    /// Which app is running. Mirrors `UpdateFeed.forRunningApp` — AlphaDCP is
    /// identified by bundle id, everything else (including the xctest host) is
    /// AlphaSUB.
    public static let product: String =
        Bundle.main.bundleIdentifier == "be.cobaltfilms.alphadcp" ? "AlphaDCP" : "AlphaSub"

    /// The running bundle's marketing version. Absent in a test bundle.
    public static let version: String? =
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String

    /// What goes in the XML. Computed once per launch.
    public static let current: String = string(product: product, version: version)

    /// The vendor, for the MXF Identification `CompanyName`. This is the
    /// company, not the product — the bundle identifiers (`be.cobaltfilms.*`)
    /// name the same vendor.
    public static let companyName = "Cobalt Films"
}
