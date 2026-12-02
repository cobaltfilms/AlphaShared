import Foundation
import Security
import AlphaSubCore

// MARK: - Who a batch of KDMs is for
//
// A cinema sends a CERTS folder, not a certificate: one directory per screen,
// each holding the device certificate, its chain, and the CA and root that
// signed it. Issuing keys for a chain meant picking one file at a time and
// naming the result by hand.
//
// This resolves a mixed pile of files and folders into the list of screens to
// issue for, and decides what each KDM is called. Pure and file-system-only —
// no signing, no UI — so the rules can be tested.

public enum DCPKDMTargets {

    /// One recipient: a certificate to issue for, and where it came from.
    public struct Target: Equatable, Sendable {
        /// The file the cinema sent, under the name the cinema gave it. The
        /// KDM is NAMED from this — `DCPRecipientCertificate.resolve` writes a
        /// normalised copy into a temporary directory, and naming a delivery
        /// from `kdm-recipient-9F2C….pem` would tell a projectionist nothing.
        public let sourceFile: URL
        /// The normalised single-certificate PEM the generator signs against.
        public let certificate: URL
        /// The folder it was found in, when the selection was a folder. Used to
        /// mirror the cinema's own structure in the output — easyDCP writes a
        /// subfolder per source folder, and a projectionist filing KDMs by
        /// screen relies on it.
        public let sourceFolder: URL?
        /// Display name for the log: the screen, as the cinema named it.
        public var label: String {
            sourceFolder.map { "\($0.lastPathComponent) — \(sourceFile.lastPathComponent)" }
                ?? sourceFile.lastPathComponent
        }

        public init(sourceFile: URL, certificate: URL, sourceFolder: URL? = nil) {
            self.sourceFile = sourceFile
            self.certificate = certificate
            self.sourceFolder = sourceFolder
        }
    }

    /// A file that was found and deliberately not used.
    public struct Skipped: Equatable, Sendable {
        public let file: URL
        public let reason: String

        public init(file: URL, reason: String) {
            self.file = file
            self.reason = reason
        }
    }

    public struct Resolution: Sendable {
        public var targets: [Target] = []
        public var skipped: [Skipped] = []

        public init(targets: [Target] = [], skipped: [Skipped] = []) {
            self.targets = targets
            self.skipped = skipped
        }
    }

    /// Extensions a certificate arrives under. Deliberately broad: cinemas ship
    /// `.pem`, `.crt`, `.cer` and bare `.chain` files, and a folder scan that
    /// only knew `.pem` would silently miss a screen.
    static let certificateExtensions: Set<String> = [
        "pem", "crt", "cer", "der", "chain", "cert", "p7b", "pkcs7",
    ]

    /// Resolve a mixed selection into the certificates to issue for.
    ///
    /// A FILE the operator named is used as given — they said so. A file found
    /// by scanning a FOLDER is filtered: certificate authorities are dropped
    /// (a KDM addressed to a CA unlocks nothing and is noise on the way to a
    /// projectionist), and two files resolving to the same device certificate —
    /// which is exactly what `X_cert.pem` and `X_chain.pem` do — are issued
    /// once. easyDCP writes all four; the difference is deliberate, and every
    /// omission is reported rather than silent.
    public static func resolve(selection: [URL], recursive: Bool) -> Resolution {
        var out = Resolution()
        var seenThumbprints = Set<Data>()

        for url in selection {
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            guard exists else {
                out.skipped.append(Skipped(file: url, reason: String(localized: "not found")))
                continue
            }

            if !isDirectory.boolValue {
                // Named explicitly: do as told, but still not twice.
                guard let resolved = try? DCPRecipientCertificate.resolve(from: url) else {
                    out.skipped.append(Skipped(file: url,
                                               reason: String(localized: "no certificate in this file")))
                    continue
                }
                if let print = thumbprint(of: resolved), !seenThumbprints.insert(print).inserted {
                    out.skipped.append(Skipped(file: url,
                                               reason: String(localized: "same certificate as one already listed")))
                    continue
                }
                out.targets.append(Target(sourceFile: url, certificate: resolved,
                                          sourceFolder: nil))
                continue
            }

            for file in certificateFiles(in: url, recursive: recursive) {
                guard let resolved = try? DCPRecipientCertificate.resolve(from: file) else {
                    out.skipped.append(Skipped(file: file,
                                               reason: String(localized: "no certificate in this file")))
                    continue
                }
                if isCertificateAuthority(resolved) {
                    out.skipped.append(Skipped(file: file,
                                               reason: String(localized: "certificate authority, not a projector")))
                    continue
                }
                guard let print = thumbprint(of: resolved) else {
                    out.skipped.append(Skipped(file: file,
                                               reason: String(localized: "unreadable certificate")))
                    continue
                }
                guard seenThumbprints.insert(print).inserted else {
                    out.skipped.append(Skipped(file: file,
                                               reason: String(localized: "same certificate as one already listed")))
                    continue
                }
                out.targets.append(Target(sourceFile: file, certificate: resolved,
                                          sourceFolder: file.deletingLastPathComponent()))
            }
        }
        return out
    }

    /// Certificate-looking files inside `folder`, sorted so a run is repeatable.
    static func certificateFiles(in folder: URL, recursive: Bool) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        if recursive {
            guard let walker = fm.enumerator(at: folder,
                                             includingPropertiesForKeys: [.isRegularFileKey],
                                             options: [.skipsHiddenFiles]) else { return [] }
            for case let file as URL in walker
            where certificateExtensions.contains(file.pathExtension.lowercased()) {
                found.append(file)
            }
        } else {
            let entries = (try? fm.contentsOfDirectory(at: folder,
                                                       includingPropertiesForKeys: [.isRegularFileKey],
                                                       options: [.skipsHiddenFiles])) ?? []
            found = entries.filter { certificateExtensions.contains($0.pathExtension.lowercased()) }
        }
        return found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// True when this certificate is a CA — the Basic Constraints extension
    /// says so. Name-matching ("ROOT", "CA") would be a guess; this is the
    /// certificate's own statement about itself.
    static func isCertificateAuthority(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let cert = DCPRecipientCertificate.parseCertificates(data).first,
              let values = SecCertificateCopyValues(cert, [kSecOIDBasicConstraints] as CFArray, nil)
                as? [CFString: Any],
              let constraints = values[kSecOIDBasicConstraints] as? [CFString: Any],
              let entries = constraints[kSecPropertyKeyValue] as? [[CFString: Any]]
        else { return false }

        for entry in entries {
            guard let label = entry[kSecPropertyKeyLabel] as? String else { continue }
            // The label is localised by Security.framework, so match on the
            // value rather than the word: "Certificate Authority" → Yes/true.
            if label.lowercased().contains("certificate authority") {
                let value = entry[kSecPropertyKeyValue]
                if let flag = value as? Bool { return flag }
                if let text = value as? String {
                    let t = text.lowercased()
                    return t == "yes" || t == "true" || t == "1"
                }
            }
        }
        return false
    }

    static func thumbprint(of url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url),
              let cert = DCPRecipientCertificate.parseCertificates(data).first
        else { return nil }
        return SecCertificateCopyData(cert) as Data
    }

    // MARK: Naming

    /// Where one KDM is written, and what it is called.
    ///
    /// The shape easyDCP writes, because a cinema's filing already expects it:
    /// `<output>/<title>_<source folder>/KDM_<content title>@<certificate>.kdm.xml`.
    /// Ours used to be `<package>_KDM_<8 hex>.xml`, which names the film and
    /// the CPL but not the SCREEN — and a projectionist holding twelve of those
    /// cannot tell which booth each belongs to.
    ///
    /// `cplSuffix` distinguishes the CPLs of a multi-composition package, which
    /// a single content title cannot.
    public static func outputURL(for target: Target,
                                 contentTitle: String,
                                 cplSuffix: String? = nil,
                                 in directory: URL) -> URL {
        let title = sanitised(contentTitle)
        var folder = directory
        if let source = target.sourceFolder {
            // The film's name goes in FRONT of the cinema's. A facility issues
            // for the same cinema on every picture it delivers, so a folder
            // called only "SALLE 1" collides with the last film's the moment
            // two deliveries share an output directory — and the loser is
            // silently overwritten. The cinema's own name is kept intact
            // behind it, because that is the part a projectionist recognises.
            folder = directory.appendingPathComponent(
                "\(title)_\(source.lastPathComponent)", isDirectory: true)
        }
        let cert = target.sourceFile.lastPathComponent
        let suffix = cplSuffix.map { "_\(sanitised($0))" } ?? ""
        return folder.appendingPathComponent("KDM_\(title)\(suffix)@\(cert).kdm.xml")
    }

    /// Keeps a filename a filename: no separators, no leading dot.
    static func sanitised(_ text: String) -> String {
        var out = text.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while out.hasPrefix(".") { out.removeFirst() }
        return out.isEmpty ? "KDM" : out
    }
}
