import CryptoKit
import Foundation
import Security
import AlphaSubCore
import ASDCPBridge

// MARK: - DCP signer (certificate chain + CPL/PKL signing)
//
// A signer is a SMPTE 430-2 certificate chain (root → intermediate → leaf)
// plus the leaf's private key. AlphaSub generates a DCI-compliant self-signed
// chain on first use, stored under Application Support; the leaf signs each CPL
// and PKL with an enveloped XML digital signature (exclusive c14n, RSA-SHA256).
//
// A facility can instead IMPORT an externally-provided/registered signer
// (leaf key + chain in PEM) — see `importChain(from:)`. Once imported, the
// chain is left untouched (never regenerated). The self-signed org name can be
// rebranded via `regenerate(organization:)`.

public struct DCPSigner {
    public var rootCert: URL
    public var interCert: URL
    public var leafCert: URL
    public var leafKey: URL

    public enum SignerError: LocalizedError {
        case generationFailed(String)
        case signingFailed(String)
        case noPrivateKey
        case encryptedPrivateKey
        case noCertificate
        case importVerificationFailed(String)
        public var errorDescription: String? {
            switch self {
            case .generationFailed(let m):
                return String(localized: "Could not create the signing certificate. \(m)")
            case .signingFailed(let m):
                return String(localized: "Signing the DCP failed. \(m)")
            case .noPrivateKey:
                return String(localized: "No private key found. Include the signer's leaf private key (an unencrypted PEM) alongside the certificate chain.")
            case .encryptedPrivateKey:
                return String(localized: "The private key is passphrase-encrypted. Export an unencrypted PEM key (e.g. `openssl rsa -in enc.key -out plain.key`) and import that.")
            case .noCertificate:
                return String(localized: "No certificate found. Provide the signer's leaf certificate and its CA chain (PEM).")
            case .importVerificationFailed(let m):
                return String(localized: "The imported certificate could not sign a test document (key/certificate mismatch?). \(m)")
            }
        }
    }

    /// Overridable store location (tests point this at a temp dir so they
    /// never touch the user's real signer under Application Support).
    static var storeDirectoryOverride: URL?

    /// Directory holding the persisted signer chain.
    ///
    /// Owner-only (0700, files 0600): `leaf.key` signs every package this Mac
    /// writes. A store written before that rule (0755 / 0644) is repaired
    /// the first time it is used in a run.
    public static var storeDirectory: URL {
        let directory = storeDirectoryOverride
            ?? AppPaths.applicationSupportDirectory
                .appendingPathComponent("DCPSigner", isDirectory: true)
        PrivateFiles.repairOnce(directory)
        return directory
    }

    private static var versionFileURL: URL {
        storeDirectory.appendingPathComponent(".chain-version")
    }
    /// Present iff the chain was imported (not self-generated). Guards against
    /// `shared()` regenerating over a facility's imported signer.
    private static var importedMarkerURL: URL {
        storeDirectory.appendingPathComponent(".imported")
    }
    public static var isImported: Bool {
        FileManager.default.fileExists(atPath: importedMarkerURL.path)
    }

    /// Bumped whenever the chain format changes so stale chains regenerate.
    /// v3: DCI-compliant certs — PrintableString DN, PKCS#1 dnQualifier,
    /// role-free CA CommonNames (validated by ClairMeta).
    /// v4: ST 430-2 §6.2 rule 18 — one issue instant for the whole chain and
    /// nested lifetimes, so a child can never outlive its issuer. The three
    /// certificates used to stamp themselves from separate clock readings; a
    /// second boundary falling between them produced a chain that no rule-18
    /// validator accepts, and the chain is written once at install, so an
    /// unlucky one signs everything that machine exports. Reissued around the
    /// EXISTING keys, so the operator's KDM identity (the dnQualifier, which is
    /// a hash of the public key) is unchanged and KDMs already issued to them
    /// keep working.
    /// v5: AuthorityKeyIdentifier now carries AuthorityCertIssuer and
    /// AuthorityCertSerialNumber, not just the key hash. ST 430-2 §6.2 rule 14
    /// looks the issuer up by those fields; without them a Doremi rejects the
    /// show with DBCHECK_CERT_MISSING_AUTHORITYKEY, while every file validator
    /// passes the package because they only check the extension is present.
    /// v6: no certificate valid past 2037 (root 31 Dec, intermediate 30 Dec,
    /// leaf 29 Dec 2037 — easyDCP's own shape). v5 chains ran to 2041/2046,
    /// past the signed 32-bit time_t limit: ClairMeta warns, and Barco ICMPs
    /// are reported to reject such a CPL signature. Same keys again, so KDMs
    /// and DKDMs issued to this leaf keep working.
    /// v7: ten years at most (root 3649 days after issue, intermediate and
    /// leaf a day less each), still capped at 2037. ClairMeta 1.6 warns on any
    /// certificate ending more than ten years after the QC; v6's 2037 ends
    /// were eleven years out. Renewal (`renewalMargin`) keeps the chain from
    /// ever running short. Same keys and serials: KDMs and DKDMs still work.
    private static let chainVersion = "7"

    /// A self-signed chain whose leaf has less than this left is reissued, so
    /// a package signed today stays valid for at least five more years.
    static let renewalMargin: TimeInterval = 5 * 365 * 86_400

    /// Whether the leaf at `url` expires within `renewalMargin` of `now`.
    /// Unreadable means "renew": a broken chain is worse than a fresh one.
    static func leafNeedsRenewal(_ url: URL, now: Date = Date()) -> Bool {
        guard let end = notAfter(ofPEM: url) else { return true }
        return end.timeIntervalSince(now) < renewalMargin
    }

    static func notAfter(ofPEM url: URL) -> Date? {
        guard let data = try? Data(contentsOf: url),
              let cert = DCPRecipientCertificate.parseCertificates(data).first,
              let values = SecCertificateCopyValues(cert, [kSecOIDX509V1ValidityNotAfter] as CFArray, nil)
                as? [CFString: Any],
              let entry = values[kSecOIDX509V1ValidityNotAfter] as? [CFString: Any],
              let number = entry[kSecPropertyKeyValue] as? NSNumber
        else { return nil }
        return Date(timeIntervalSinceReferenceDate: number.doubleValue)
    }

    /// Whether the chain on disk predates this build's format. Numeric, so a
    /// chain written by a NEWER build is left alone instead of being
    /// downgraded by an older one that happens to run against the same store.
    static func needsRegeneration(stored: String?) -> Bool {
        guard let stored, let have = Int(stored) else { return true }
        return have < (Int(chainVersion) ?? 0)
    }

    /// Organization name baked into the self-signed chain's DN. Persisted so a
    /// rebrand (e.g. "Cobalt Films") survives format-version regenerations.
    private static let orgDefaultsKey = "dcpSignerOrganization"
    public static var organization: String {
        get { UserDefaults.standard.string(forKey: orgDefaultsKey) ?? "AlphaSub" }
        set { UserDefaults.standard.set(newValue, forKey: orgDefaultsKey) }
    }

    private static func signer(in dir: URL) -> DCPSigner {
        DCPSigner(
            rootCert: dir.appendingPathComponent("root.pem"),
            interCert: dir.appendingPathComponent("intermediate.pem"),
            leafCert: dir.appendingPathComponent("leaf.pem"),
            leafKey: dir.appendingPathComponent("leaf.key"))
    }

    /// Returns the persisted signer, generating a self-signed one on first use
    /// (or when the format version changes). An IMPORTED chain is returned
    /// as-is and never regenerated.
    public static func shared(organization org: String? = nil) throws -> DCPSigner {
        let dir = storeDirectory
        let signer = self.signer(in: dir)
        // An imported chain is authoritative — do not touch it.
        if isImported, FileManager.default.fileExists(atPath: signer.leafKey.path) {
            return signer
        }
        let currentVersion = (try? String(contentsOf: versionFileURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !FileManager.default.fileExists(atPath: signer.leafKey.path)
            || needsRegeneration(stored: currentVersion)
            || leafNeedsRenewal(signer.leafCert) {
            try generate(into: dir, organization: org ?? organization)
            try? Data(chainVersion.utf8).write(to: versionFileURL)
        }
        return signer
    }

    /// Regenerates a self-signed chain, optionally rebranding the org (e.g.
    /// "Cobalt Films"). Clears any imported chain.
    @discardableResult
    public static func regenerate(organization org: String? = nil) throws -> DCPSigner {
        let orgName = org ?? organization
        organization = orgName
        try? FileManager.default.removeItem(at: storeDirectory)
        try generate(into: storeDirectory, organization: orgName)
        try? Data(chainVersion.utf8).write(to: versionFileURL)
        return signer(in: storeDirectory)
    }

    private static func generate(into dir: URL, organization: String) throws {
        try PrivateFiles.ensureDirectory(dir)
        var err = [CChar](repeating: 0, count: 512)
        let status = dir.path.withCString { dirC in
            organization.withCString { orgC in
                asdcpb_generate_signer_chain(dirC, orgC, &err, 512)
            }
        }
        // The bridge creates its keys 0600; this catches anything else it
        // wrote and a chain regenerated over files from an older build.
        PrivateFiles.repair(dir)
        guard status == 0 else {
            throw SignerError.generationFailed(String(cString: err))
        }
    }

    // MARK: - Import an external / registered signer

    /// Imports a signer from PEM files (or a folder containing them): a leaf
    /// private key plus the certificate chain (leaf → intermediate → root, any
    /// order, in one or several files). Orders the chain, installs it at the
    /// canonical store paths, test-signs to prove the key matches the leaf, and
    /// marks the chain as imported so it is never regenerated.
    @discardableResult
    public static func importChain(from urls: [URL]) throws -> DCPSigner {
        // Expand any folders to their files.
        var files: [URL] = []
        for u in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                files += (try? FileManager.default.contentsOfDirectory(
                    at: u, includingPropertiesForKeys: nil)) ?? []
            } else {
                files.append(u)
            }
        }

        var privateKeyPEM: String?
        var certs: [SecCertificate] = []
        for f in files {
            guard let data = try? Data(contentsOf: f) else { continue }
            if let text = String(data: data, encoding: .utf8) {
                if text.contains("ENCRYPTED PRIVATE KEY") { throw SignerError.encryptedPrivateKey }
                if privateKeyPEM == nil, let key = extractPrivateKeyPEM(text) { privateKeyPEM = key }
            }
            certs += DCPRecipientCertificate.parseCertificates(data)
        }
        guard let keyPEM = privateKeyPEM else { throw SignerError.noPrivateKey }
        guard !certs.isEmpty else { throw SignerError.noCertificate }

        let ordered = orderChain(certs)   // leaf, [intermediate…], root

        // Install into a clean store.
        let dir = storeDirectory
        try? FileManager.default.removeItem(at: dir)
        try PrivateFiles.ensureDirectory(dir)
        let signer = self.signer(in: dir)

        try PrivateFiles.write(Data(keyPEM.utf8), to: signer.leafKey)
        try writeCertPEM(ordered[0], to: signer.leafCert)
        if ordered.count >= 3 {
            try writeCertPEM(ordered[1], to: signer.interCert)
            try writeCertPEM(ordered[ordered.count - 1], to: signer.rootCert)
        } else if ordered.count == 2 {
            // leaf + root, no intermediate (bridge treats a missing
            // intermediate as optional).
            try writeCertPEM(ordered[1], to: signer.rootCert)
        }

        // Prove the leaf key actually signs with the leaf cert.
        do { try signer.verifyCanSign() }
        catch { throw SignerError.importVerificationFailed((error as? LocalizedError)?.errorDescription ?? "\(error)") }

        try? Data("1".utf8).write(to: importedMarkerURL)
        try? FileManager.default.removeItem(at: versionFileURL)
        return signer
    }

    /// Reverts to a freshly generated self-signed chain (drops any import).
    @discardableResult
    public static func revertToSelfSigned() throws -> DCPSigner {
        // Clear the store first. The generator now re-issues certificates
        // around whatever keys it finds, which is what lets a certificate-format
        // fix keep an operator's KDMs valid — but the keys sitting here belong
        // to the IMPORTED facility chain we are reverting away from, and
        // carrying a facility's private key into a self-signed chain is exactly
        // what "revert" must not do.
        let fm = FileManager.default
        for name in ["root", "intermediate", "leaf"] {
            try? fm.removeItem(at: storeDirectory.appendingPathComponent(name + ".key"))
            try? fm.removeItem(at: storeDirectory.appendingPathComponent(name + ".pem"))
        }
        return try regenerate()
    }

    /// Extracts the first PEM private-key block (PKCS#1 `RSA PRIVATE KEY` or
    /// PKCS#8 `PRIVATE KEY`) from `text`.
    private static func extractPrivateKeyPEM(_ text: String) -> String? {
        let pattern = "-----BEGIN (?:RSA |EC )?PRIVATE KEY-----[\\s\\S]*?-----END (?:RSA |EC )?PRIVATE KEY-----"
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range, in: text) else { return nil }
        return String(text[r]) + "\n"
    }

    /// Orders a certificate set as leaf → intermediate(s) → root using the
    /// subject/issuer graph. Leaf = not the issuer of any other cert; root =
    /// self-issued (subject == issuer).
    private static func orderChain(_ certs: [SecCertificate]) -> [SecCertificate] {
        guard certs.count > 1 else { return certs }
        func subject(_ c: SecCertificate) -> Data? { SecCertificateCopyNormalizedSubjectSequence(c) as Data? }
        func issuer(_ c: SecCertificate) -> Data? { SecCertificateCopyNormalizedIssuerSequence(c) as Data? }
        let subjects = certs.map(subject)
        // Leaf: its subject is not any other cert's issuer.
        let leafIdx = certs.indices.first { i in
            !certs.indices.contains { j in j != i && issuer(certs[j]) == subjects[i] }
        } ?? 0
        var result = [certs[leafIdx]]
        var remaining = certs.enumerated().filter { $0.offset != leafIdx }.map(\.element)
        // Walk up: next cert is the issuer of the last appended.
        while let last = result.last, !remaining.isEmpty {
            if let nextIdx = remaining.firstIndex(where: { subject($0) == issuer(last) }) {
                result.append(remaining.remove(at: nextIdx))
            } else { break }
        }
        result += remaining   // any leftovers (unexpected) appended as-is
        return result
    }

    private static func writeCertPEM(_ cert: SecCertificate, to url: URL) throws {
        let der = SecCertificateCopyData(cert) as Data
        let b64 = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        let pem = "-----BEGIN CERTIFICATE-----\n\(b64)\n-----END CERTIFICATE-----\n"
        try pem.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Signs a throwaway document to confirm the leaf key + cert are usable.
    public func verifyCanSign() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-signtest-\(UUID().uuidString).xml")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("<TestDoc xmlns=\"urn:alphasub:signtest\"><Id>x</Id></TestDoc>".utf8).write(to: tmp)
        try sign(xml: tmp)
    }

    // MARK: - Certificate export (for external KDM generation)

    /// Exports the signer's LEAF certificate so a third party can issue a KDM
    /// addressed to this AlphaSub "recipient device": `<baseName>.pem` (PEM
    /// text) and `<baseName>.crt` (DER). The private key is NEVER exported.
    /// Returns the written file URLs.
    @discardableResult
    public func exportLeafCertificate(toDirectory dir: URL,
                                      baseName: String = "AlphaSub-DCP-Signer") throws -> [URL] {
        let pemText = try String(contentsOf: leafCert, encoding: .utf8)
        guard pemText.contains("BEGIN CERTIFICATE") else { throw SignerError.noCertificate }

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let pemURL = dir.appendingPathComponent(baseName + ".pem")
        let crtURL = dir.appendingPathComponent(baseName + ".crt")

        // .pem — the leaf certificate block only (strip any extra chain certs).
        let leafPEM = Self.firstCertificatePEM(in: pemText) ?? pemText
        try leafPEM.write(to: pemURL, atomically: true, encoding: .utf8)
        // .crt — DER encoding of the same certificate.
        try Self.der(fromCertificatePEM: leafPEM).write(to: crtURL)
        return [pemURL, crtURL]
    }

    /// Exports the signer's ROOT certificate — the file a cinema imports to
    /// trust every KDM this facility signs. A server needs the trust ANCHOR,
    /// not the leaf that did the signing: it validates the chain upwards, and
    /// a leaf whose issuer it has never heard of anchors nothing.
    ///
    /// The private key is never exported, and never has to be: trust travels
    /// on the public half alone.
    @discardableResult
    public func exportRootCertificate(toDirectory dir: URL,
                                      baseName: String) throws -> URL {
        let pemText = try String(contentsOf: rootCert, encoding: .utf8)
        guard let rootPEM = Self.firstCertificatePEM(in: pemText) else {
            throw SignerError.noCertificate
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(baseName + ".pem")
        try rootPEM.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// SHA-1 of the root certificate's DER, colon-separated uppercase — the
    /// spelling `openssl x509 -fingerprint` prints, so a projectionist can
    /// check the attachment against a value read out over the phone.
    public var rootFingerprintSHA1: String? {
        guard let text = try? String(contentsOf: rootCert, encoding: .utf8),
              let pem = Self.firstCertificatePEM(in: text),
              let der = try? Self.der(fromCertificatePEM: pem) else { return nil }
        return Insecure.SHA1.hash(data: der)
            .map { String(format: "%02X", $0) }
            .joined(separator: ":")
    }

    /// A filename stem for the exported root, built from the facility name:
    /// "Cobalt Films" → "cobalt-films-root". A projectionist filing a dozen of
    /// these needs to see whose root it is without opening it.
    public static func rootCertificateBaseName(organization org: String? = nil) -> String {
        let name = (org ?? organization)
        var slug = ""
        var lastWasDash = false
        for ch in name.lowercased() {
            if ch.isLetter || ch.isNumber {
                slug.append(ch)
                lastWasDash = false
            } else if !lastWasDash, !slug.isEmpty {
                slug.append("-")
                lastWasDash = true
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        return (slug.isEmpty ? "signer" : slug) + "-root"
    }

    /// The first `-----BEGIN CERTIFICATE-----…END CERTIFICATE-----` block.
    static func firstCertificatePEM(in pem: String) -> String? {
        guard let start = pem.range(of: "-----BEGIN CERTIFICATE-----"),
              let end = pem.range(of: "-----END CERTIFICATE-----",
                                  range: start.upperBound..<pem.endIndex)
        else { return nil }
        return String(pem[start.lowerBound..<end.upperBound]) + "\n"
    }

    /// Decodes a PEM certificate block to DER bytes.
    static func der(fromCertificatePEM pem: String) throws -> Data {
        let body = pem
            .replacingOccurrences(of: "-----BEGIN CERTIFICATE-----", with: "")
            .replacingOccurrences(of: "-----END CERTIFICATE-----", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard let der = Data(base64Encoded: body), !der.isEmpty else {
            throw SignerError.noCertificate
        }
        return der
    }

    // MARK: - Identity (for display)

    public struct Identity: Sendable {
        public var commonName: String
        public var isImported: Bool
        public var notAfter: Date?
    }

    /// The installed signer's leaf identity, for showing in the UI.
    public static func currentIdentity() -> Identity? {
        let leaf = storeDirectory.appendingPathComponent("leaf.pem")
        guard let data = try? Data(contentsOf: leaf),
              let cert = DCPRecipientCertificate.parseCertificates(data).first else { return nil }
        let cn = (SecCertificateCopySubjectSummary(cert) as String?) ?? "—"
        var notAfter: Date?
        let keys = [kSecOIDX509V1ValidityNotAfter] as CFArray
        if let values = SecCertificateCopyValues(cert, keys, nil) as? [CFString: Any],
           let entry = values[kSecOIDX509V1ValidityNotAfter] as? [CFString: Any],
           let interval = entry[kSecPropertyKeyValue] as? Double {
            // Security returns the value as seconds since the reference date.
            notAfter = Date(timeIntervalSinceReferenceDate: interval)
        }
        return Identity(commonName: cn, isImported: isImported, notAfter: notAfter)
    }

    /// Signs an XML file in place (CPL or PKL), appending Signer + Signature.
    /// InterOp documents are signed RSA-SHA1, SMPTE ones RSA-SHA256.
    public func sign(xml url: URL, interop: Bool = false) throws {
        var err = [CChar](repeating: 0, count: 512)
        let status = url.path.withCString { xmlC in
            leafKey.path.withCString { keyC in
                leafCert.path.withCString { leafC in
                    interCert.path.withCString { interC in
                        rootCert.path.withCString { rootC in
                            asdcpb_sign_xml_ex(xmlC, keyC, leafC, interC, rootC, xmlC, interop ? 1 : 0, &err, 512)
                        }
                    }
                }
            }
        }
        guard status == 0 else {
            throw SignerError.signingFailed(String(cString: err))
        }
    }
}
