import Foundation
import CryptoKit
import Security
import AlphaSubCore
import AlphaSubDCPRead
import ASDCPBridge

// MARK: - KDM parsing (SMPTE ST 430-1, wrapped in a 430-3 ETM)
//
// The exact inverse of `DCPKDMGenerator`: reads the KDM a distributor sends
// back, unwraps each RSA-OAEP cipher block with OUR signer leaf private key,
// and turns the recovered 138-byte 430-1 blocks into a `DCPKeyBundle` — so
// everything downstream (package import, playback decryption) works
// unchanged, exactly as if a `.keys.json` had been loaded.
//
// Three checks run BEFORE any decryption:
//   0. The ETM signature (`asdcpb_verify_etm_signature`): both reference
//      digests, the RSA signature, and the certificate chain the KDM carries,
//      from its signer to a self-signed root, valid at the KDM's IssueDate.
//      Everything below reads only the AuthenticatedPublic and
//      AuthenticatedPrivate that signature covers.
//   1. The addressing (`KDMRequiredExtensions/Recipient`) must name our
//      signer leaf — a KDM addressed to someone else can never decrypt here.
//      NOT the DeviceList: that is the Trusted Device List, and in every
//      current formulation it carries the DCI "assume trust" constant rather
//      than the recipient (ST 430-1 §6.3.6; ISDCF Doc 5 §1).
//   2. The validity window (`ContentKeysNotValidBefore/After`) must cover
//      now — an expired or not-yet-valid KDM says so by name.
// After decryption each cipher block must name, as its signer thumbprint,
// the certificate that signed the ETM, and every key goes through
// `DCPKeyBundle.validated()` like any other key file.
//
// What the signature does NOT establish: WHO signed. No list of trusted
// roots exists here — operators receive KDMs and DKDMs from many facilities —
// so a KDM signed by any self-consistent chain is accepted, and the signer
// and root are returned (`ParsedKDM.signer…`, `.root…`) for the operator to
// see. The signature proves the KDM is intact as its signer issued it; it
// does not prove its keys are a title's genuine keys. That is settled when
// they meet the essence (`DCPContentKeyResolver`).

public enum DCPKDMParser {

    public struct ParsedKDM {
        /// The recovered content keys, ready for `DCPPackageReader`.
        public var bundle: DCPKeyBundle
        /// The composition this KDM unlocks.
        public var cplID: UUID
        public var contentTitle: String
        /// The recipient certificate's X509SubjectName (who the KDM is for).
        public var recipientSubjectName: String
        public var notValidBefore: Date
        public var notValidAfter: Date
        /// The certificate that signed the KDM (RFC 2253 subject) and its
        /// thumbprint, base64(SHA-1(DER)).
        public var signerSubjectName: String = ""
        public var signerThumbprint: String = ""
        /// The self-signed root its chain ends in. Not checked against any
        /// list: shown so the operator can tell whose KDM this is.
        public var rootSubjectName: String = ""
        public var rootThumbprint: String = ""
        public var keyCount: Int { bundle.keys.count }
    }

    public enum KDMError: LocalizedError {
        case notAKDM
        case noKeys
        case wrongRecipient(kdmRecipient: String, ours: String)
        case notYetValid(from: Date, title: String)
        case expired(since: Date, title: String)
        case decryptFailed(String)
        case malformed(String)
        /// The ETM signature or the certificate chain it carries does not
        /// hold; the reason is the verifier's, in English.
        case signatureInvalid(String)

        public var errorDescription: String? {
            switch self {
            case .notAKDM:
                return String(localized: "That file isn't a readable KDM (SMPTE 430-1).")
            case .noKeys:
                return String(localized: "This KDM contains no content keys.")
            case .wrongRecipient(let kdmRecipient, let ours):
                return String(localized: "This KDM is addressed to a different certificate (\(kdmRecipient)). It was not issued to this installation's signer certificate (\(ours)) — its keys cannot be decrypted here.")
            case .notYetValid(let from, let title):
                return String(localized: "This KDM for “\(title)” is not yet valid — its content keys unlock on \(Self.dayFormatter.string(from: from)).")
            case .expired(let since, let title):
                return String(localized: "This KDM for “\(title)” has expired — its content keys stopped being valid on \(Self.dayFormatter.string(from: since)).")
            case .decryptFailed(let m):
                return String(localized: "A content key in this KDM could not be decrypted (\(m)).")
            case .malformed(let m):
                return String(localized: "This KDM is malformed: \(m)")
            case .signatureInvalid(let m):
                return String(localized: "This KDM's signature does not verify: \(m). Its keys were not kept.")
            }
        }

        /// Dates in KDM errors are day-precision: the validity window is what
        /// matters, not the clock time. Public so the import confirmation
        /// formats the window the same way.
        public static let dayFormatter: DateFormatter = {
            let f = DateFormatter()
            f.dateStyle = .medium
            f.timeStyle = .short
            return f
        }()
    }

    /// The 430-1 cipher-block structure ID (ST 430-1 Table 6, fixed value) —
    /// the same constant the generator stamps into every block it builds.
    private static let structureID: [UInt8] = [
        0xf1, 0xdc, 0x12, 0x44, 0x60, 0x16, 0x9a, 0x0e,
        0x85, 0xbc, 0x30, 0x06, 0x42, 0xf8, 0x66, 0xab,
    ]

    /// Parses a KDM (`.xml` / `.kdm`) addressed to `signer` and returns its
    /// content keys as a bundle. `now` is injectable for testing the window.
    public static func parse(url: URL, signer: DCPSigner, now: Date = Date()) throws -> ParsedKDM {
        let data = try Data(contentsOf: url)
        // Only the two signed parts are read, by absolute path: the verifier
        // refuses a document whose root holds anything but one
        // AuthenticatedPublic, one AuthenticatedPrivate and one Signature, so
        // these are the elements the signature covers. A search anywhere in
        // the document (`//KDMRequiredExtensions`) would read a copy planted
        // outside them.
        let publicPath = "/*[local-name()='DCinemaSecurityMessage']/*[local-name()='AuthenticatedPublic']"
        let privatePath = "/*[local-name()='DCinemaSecurityMessage']/*[local-name()='AuthenticatedPrivate']"
        guard let doc = try? UntrustedXML.document(data: data),
              (try? doc.nodes(forXPath: "//*[local-name()='KDMRequiredExtensions']"))?.isEmpty == false
        else { throw KDMError.notAKDM }

        // 0. Signed, intact, by the chain it carries — before anything in it
        //    is believed. The certificates are checked at the IssueDate; one
        //    that cannot be read skips that check and refuses the KDM after.
        let issueText = (try? doc.nodes(forXPath: publicPath + "/*[local-name()='IssueDate']"))?
            .first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let issued = DCPIssueDate.parse(issueText)
        let signature = try verifySignature(data, issued: issued)
        guard issued != nil else { throw KDMError.malformed(String(localized: "no readable IssueDate")) }
        guard let extensions = try? doc.nodes(forXPath: publicPath
                + "/*[local-name()='RequiredExtensions']/*[local-name()='KDMRequiredExtensions']"),
              extensions.count == 1, let kdmExt = extensions.first
        else { throw KDMError.notAKDM }

        func text(_ local: String, under node: XMLNode? = nil) -> String? {
            let base = node.map { [$0] } ?? [doc]
            for b in base {
                if let n = (try? b.nodes(forXPath: ".//*[local-name()='\(local)']"))?.first {
                    let v = n.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let v, !v.isEmpty { return v }
                }
            }
            return nil
        }

        guard let cplText = text("CompositionPlaylistId", under: kdmExt),
              let cplID = uuid(fromURN: cplText)
        else { throw KDMError.malformed(String(localized: "no CompositionPlaylistId")) }
        let title = text("ContentTitleText", under: kdmExt)
            ?? url.deletingPathExtension().lastPathComponent
        let recipient = text("X509SubjectName", under: kdmExt) ?? "—"

        // 1. Addressed to us?
        //
        //    The Recipient element is the addressing; the DeviceList is not.
        //    Under "Modified Transitional 1" — what this app and every current
        //    tool issue — the DeviceList holds the DCI assume-trust constant,
        //    so matching our thumbprint against it would reject every valid
        //    KDM. Match on the recipient's dnQualifier instead: SMPTE 430-2
        //    makes it base64(SHA-1(RSAPublicKey DER)), which names one key
        //    pair and survives re-issue of the certificate around it.
        //
        //    Legacy "Transitional 1" KDMs (deprecated, but still in circulation
        //    from older tools) put the recipient's own thumbprint in the
        //    DeviceList and may carry no dnQualifier; those fall through to the
        //    thumbprint comparison so they keep opening.
        let ourIdentity = DCPSigner.currentIdentity()?.commonName
        if let theirs = dnQualifier(inSubjectName: recipient) {
            let ours = try ourDNQualifier(signer: signer)
            guard theirs == ours else {
                throw KDMError.wrongRecipient(kdmRecipient: recipient,
                                              ours: ourIdentity ?? ours)
            }
        } else {
            let thumbprints = ((try? kdmExt.nodes(forXPath: ".//*[local-name()='CertificateThumbprint']")) ?? [])
                .compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0 != assumeTrustThumbprint }
            if !thumbprints.isEmpty {
                let ours = try ourThumbprint(signer: signer)
                guard thumbprints.contains(ours) else {
                    throw KDMError.wrongRecipient(kdmRecipient: recipient,
                                                  ours: ourIdentity ?? ours)
                }
            }
        }

        // 2. Validity window — the single most common real-world failure.
        guard let beforeText = text("ContentKeysNotValidBefore", under: kdmExt),
              let afterText = text("ContentKeysNotValidAfter", under: kdmExt),
              let notBefore = parseValidity(beforeText),
              let notAfter = parseValidity(afterText)
        else { throw KDMError.malformed(String(localized: "missing or unreadable validity window")) }
        if now < notBefore { throw KDMError.notYetValid(from: notBefore, title: title) }
        if now >= notAfter { throw KDMError.expired(since: notAfter, title: title) }

        // 3. Unwrap each EncryptedKey with our leaf private key.
        let cipherValues = (try? doc.nodes(forXPath: privatePath + "/*[local-name()='EncryptedKey']/*[local-name()='CipherData']/*[local-name()='CipherValue']")) ?? []
        guard !cipherValues.isEmpty else { throw KDMError.noKeys }

        let signerThumbprint = Data(base64Encoded: signature.signerThumbprint) ?? Data()
        var keys: [DCPKeyBundle.Key] = []
        for node in cipherValues {
            guard let b64 = node.stringValue else { continue }
            let block = try unwrap(cipherB64: b64, leafKey: signer.leafKey)
            // ST 430-1: each block names the certificate that signed the KDM.
            guard block[16..<36] == signerThumbprint else {
                throw KDMError.malformed(String(localized: "a cipher block names a signer other than the certificate that signed the KDM"))
            }
            keys.append(try key(from: block, expectedCPL: cplID))
        }
        guard !keys.isEmpty else { throw KDMError.noKeys }

        // The KDM carries KeyIds, not asset ids — the asset slot is filled
        // with the zero UUID. Every downstream resolution (`aesKey(forKeyID:)`,
        // the package reader's KeyId matching) works off the KeyId.
        let packageName = Self.keystoreSafeName(title, fallback: url.deletingPathExtension().lastPathComponent)
        // Checked like any other key file (security review 2026-12-02, M-1):
        // the KeyIds and keys come out of fixed-size binary fields, but the
        // key type is four bytes the sender chose.
        let bundle: DCPKeyBundle
        do {
            bundle = try DCPKeyBundle(packageName: packageName, contentTitle: title,
                                      createdISO8601: issueText, keys: keys).validated()
        } catch let DCPKeyBundle.DigestError.invalidEntry(_, problem) {
            throw KDMError.malformed(problem.localizedDescription)
        }
        var parsed = ParsedKDM(bundle: bundle, cplID: cplID, contentTitle: bundle.contentTitle,
                               recipientSubjectName: recipient,
                               notValidBefore: notBefore, notValidAfter: notAfter)
        parsed.signerSubjectName = signature.signerSubject
        parsed.signerThumbprint = signature.signerThumbprint
        parsed.rootSubjectName = signature.rootSubject
        parsed.rootThumbprint = signature.rootThumbprint
        return parsed
    }

    /// Who signed a KDM whose signature verified.
    struct SignatureFacts {
        var signerSubject: String
        var signerThumbprint: String
        var rootSubject: String
        var rootThumbprint: String
    }

    /// Verifies the ETM signature of `data` — see `asdcpb_verify_etm_signature`
    /// for exactly what is checked. Certificates are checked at `issued`.
    static func verifySignature(_ data: Data, issued: Date?) throws -> SignatureFacts {
        var err = [CChar](repeating: 0, count: 512)
        var signerSubject = [CChar](repeating: 0, count: 1024)
        var signerThumb = [CChar](repeating: 0, count: 64)
        var rootSubject = [CChar](repeating: 0, count: 1024)
        var rootThumb = [CChar](repeating: 0, count: 64)
        let checkTime = issued.map { max(Int64($0.timeIntervalSince1970.rounded(.down)), 1) } ?? 0
        let status = data.withUnsafeBytes { raw -> Int32 in
            guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return 1 }
            return asdcpb_verify_etm_signature(base, Int32(clamping: raw.count), checkTime,
                                               &signerSubject, Int32(signerSubject.count),
                                               &signerThumb, Int32(signerThumb.count),
                                               &rootSubject, Int32(rootSubject.count),
                                               &rootThumb, Int32(rootThumb.count),
                                               &err, Int32(err.count))
        }
        guard status == 0 else { throw KDMError.signatureInvalid(String(cString: err)) }
        return SignatureFacts(signerSubject: String(cString: signerSubject),
                              signerThumbprint: String(cString: signerThumb),
                              rootSubject: String(cString: rootSubject),
                              rootThumbprint: String(cString: rootThumb))
    }

    /// True when the file looks like a KDM (vs a `.keys.json` / `.dcpdig`) —
    /// used by the import prompt to pick the right loader.
    public static func looksLikeKDM(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { return false }
        return text.contains("KDMRequiredExtensions")
    }

    // MARK: - Cipher block

    /// RSA-OAEP unwraps one CipherValue with our leaf private key and returns
    /// the 138-byte 430-1 block.
    private static func unwrap(cipherB64: String, leafKey: URL) throws -> Data {
        var err = [CChar](repeating: 0, count: 512)
        var plain = [UInt8](repeating: 0, count: 512)
        var plainLen: Int32 = 0
        let status = leafKey.path.withCString { keyC in
            cipherB64.withCString { b64C in
                asdcpb_rsa_oaep_decrypt(keyC, b64C, &plain, Int32(plain.count), &plainLen, &err, 512)
            }
        }
        guard status == 0 else { throw KDMError.decryptFailed(String(cString: err)) }
        guard plainLen == 138 else {
            // String(plainLen), not plainLen: interpolating the Int32 would
            // make the runtime key "%d" while the extractor emits "%@" — the
            // string would stay English forever.
            throw KDMError.malformed(String(localized: "cipher block is \(String(plainLen)) bytes, expected 138"))
        }
        return Data(plain[0..<Int(plainLen)])
    }

    /// Reads one 138-byte 430-1 cipher block (the mirror of the layout
    /// `DCPKDMGenerator` builds): structure ID, signer thumbprint, CPL id,
    /// key type, KeyId, 2 × 25-char validity, 16-byte key.
    private static func key(from block: Data, expectedCPL: UUID) throws -> DCPKeyBundle.Key {
        guard Array(block[0..<16]) == structureID else {
            throw KDMError.malformed(String(localized: "unknown cipher-block structure ID"))
        }
        let cplID = uuid(fromBytes: block[36..<52])
        guard cplID == expectedCPL else {
            throw KDMError.malformed(String(localized: "a cipher block's CPL id doesn't match the KDM's CompositionPlaylistId"))
        }
        // Checked against the 430-1 types by `validated()`, as from any file.
        let keyType = String(decoding: block[52..<56], as: UTF8.self)
        let keyID = uuid(fromBytes: block[56..<72])
        let keyHex = block[122..<138].map { String(format: "%02x", $0) }.joined()
        return DCPKeyBundle.Key(keyType: keyType,
                                keyID: keyID, keyHex: keyHex,
                                cplID: expectedCPL,
                                assetID: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!)
    }

    // MARK: - Helpers

    /// The DCI "assume trust" thumbprint — base64(SHA-1(zero-length input)).
    /// A DeviceList holding only this places no device restriction at all, so
    /// it says nothing about who the KDM is addressed to.
    static let assumeTrustThumbprint = "2jmj7l5rSw0yVb/vlWAYkK/YBwk="

    /// The `dnQualifier=` value out of an RFC 2253 subject name. SMPTE 430-2
    /// requires it on every cinema certificate and it is the field that
    /// identifies the key pair.
    ///
    /// The value is base64, and RFC 2253 escapes `+ , ; < > " \\` with a
    /// backslash — so roughly half of all keys arrive as
    /// `dnQualifier=6Ug8jLHPDw\+O3hCNmZ3nO\+z\+uW0=`. Comparing that against a
    /// freshly computed digest fails for exactly those keys and matches for the
    /// rest, which reads as flakiness rather than as a bug. Unescape while
    /// splitting, so an escaped comma cannot end a component either.
    static func dnQualifier(inSubjectName subject: String) -> String? {
        var components: [String] = []
        var current = ""
        var escaped = false
        for character in subject {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "," {
                components.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        components.append(current)

        for component in components {
            let trimmed = component.trimmingCharacters(in: .whitespaces)
            guard trimmed.lowercased().hasPrefix("dnqualifier=") else { continue }
            let value = String(trimmed.dropFirst("dnQualifier=".count))
                .trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        return nil
    }

    /// Our leaf's dnQualifier, recomputed rather than read out of the subject:
    /// base64(SHA-1( DER of the PKCS#1 RSAPublicKey )). `SecKeyCopyExternal-
    /// Representation` yields exactly that encoding for an RSA key, which is
    /// what the generator's OpenSSL `i2d_PublicKey` writes.
    private static func ourDNQualifier(signer: DCPSigner) throws -> String {
        let pem = try String(contentsOf: signer.leafCert, encoding: .utf8)
        guard let leafPEM = DCPSigner.firstCertificatePEM(in: pem) else {
            throw KDMError.malformed(String(localized: "the signer leaf certificate could not be read"))
        }
        let der = try DCPSigner.der(fromCertificatePEM: leafPEM)
        guard let cert = SecCertificateCreateWithData(nil, der as CFData),
              let key = SecCertificateCopyKey(cert),
              let raw = SecKeyCopyExternalRepresentation(key, nil) as Data?
        else {
            throw KDMError.malformed(String(localized: "the signer leaf public key could not be read"))
        }
        return Data(Insecure.SHA1.hash(data: raw)).base64EncodedString()
    }

    /// base64(SHA-1(DER of the signer leaf certificate)) — the value a legacy
    /// Transitional 1 KDM's DeviceList carries for its recipient.
    private static func ourThumbprint(signer: DCPSigner) throws -> String {
        let pem = try String(contentsOf: signer.leafCert, encoding: .utf8)
        guard let leafPEM = DCPSigner.firstCertificatePEM(in: pem) else {
            throw KDMError.malformed(String(localized: "the signer leaf certificate could not be read"))
        }
        let der = try DCPSigner.der(fromCertificatePEM: leafPEM)
        return Data(Insecure.SHA1.hash(data: der)).base64EncodedString()
    }

    /// "2026-01-01T00:00:00+00:00" — the 25-char form 430-1 fixes. Read
    /// leniently all the same: a KDM issued by another tool may carry `Z` or
    /// fractional seconds, and those must not silently parse as nil.
    private static func parseValidity(_ text: String) -> Date? {
        DCPIssueDate.parse(text)
    }

    private static func uuid(fromURN text: String) -> UUID? {
        var v = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.lowercased().hasPrefix("urn:uuid:") { v = String(v.dropFirst(9)) }
        return UUID(uuidString: v)
    }

    private static func uuid(fromBytes bytes: Data) -> UUID {
        UUID(uuid: (bytes[bytes.startIndex], bytes[bytes.startIndex+1], bytes[bytes.startIndex+2],
                    bytes[bytes.startIndex+3], bytes[bytes.startIndex+4], bytes[bytes.startIndex+5],
                    bytes[bytes.startIndex+6], bytes[bytes.startIndex+7], bytes[bytes.startIndex+8],
                    bytes[bytes.startIndex+9], bytes[bytes.startIndex+10], bytes[bytes.startIndex+11],
                    bytes[bytes.startIndex+12], bytes[bytes.startIndex+13], bytes[bytes.startIndex+14],
                    bytes[bytes.startIndex+15]))
    }

    /// A KDM's content title becomes the keystore filename — strip anything
    /// that is not filename-safe.
    private static func keystoreSafeName(_ title: String, fallback: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = String(title.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
            .split(separator: "-").joined(separator: "-")
        return cleaned.isEmpty ? fallback : cleaned
    }
}
