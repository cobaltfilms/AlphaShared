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
        /// ST 430-2 thumbprint, base64(SHA-1(TBSCertificate)).
        public var signerSubjectName: String = ""
        public var signerThumbprint: String = ""
        /// The self-signed root its chain ends in. Not checked against any
        /// list: shown so the operator can tell whose KDM this is.
        public var rootSubjectName: String = ""
        public var rootThumbprint: String = ""
        /// Key types in the KDM that are none of `DCPKeyBundle.keyTypes`;
        /// those keys were skipped, the others kept.
        public var skippedKeyTypes: [String] = []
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
        guard let doc = try? UntrustedXML.document(data: data),
              (try? doc.nodes(forXPath: "//*[local-name()='KDMRequiredExtensions']"))?.isEmpty == false
        else { throw KDMError.notAKDM }

        // 0. Signed, intact, by the chain it carries — before anything in it
        //    is believed. Everything below is read from the octets the two
        //    reference digests were taken over (canonical XML, no comments),
        //    never from the document as parsed: a DOM string value includes
        //    comment text, which is not signed, so a comment inside a
        //    CipherValue or a date used to change what was read under a
        //    signature that still verified (review of M-1).
        //    The certificates are checked at the IssueDate, which is itself
        //    read from the signed octets — hence two passes.
        let unchecked = try verifySignature(data, issued: nil)
        let issueText = textAt(unchecked.publicPart, path: ["IssueDate"]) ?? ""
        guard let issued = strictDate(issueText) else {
            throw KDMError.malformed(String(localized: "no readable IssueDate"))
        }
        let signature = try verifySignature(data, issued: issued)
        let pub = signature.publicPart, priv = signature.privatePart

        guard let kdmExt = only(pub, path: ["RequiredExtensions", "KDMRequiredExtensions"]) else {
            throw KDMError.notAKDM
        }
        func field(_ local: String, under node: XMLElement) -> String? {
            Self.descendants(of: node, named: local).lazy
                .compactMap { Self.ownText($0) }.first { !$0.isEmpty }
        }

        guard let cplText = field("CompositionPlaylistId", under: kdmExt),
              let cplID = uuid(fromURN: cplText)
        else { throw KDMError.malformed(String(localized: "no CompositionPlaylistId")) }
        let title = field("ContentTitleText", under: kdmExt)
            ?? url.deletingPathExtension().lastPathComponent
        let recipient = field("X509SubjectName", under: kdmExt) ?? "—"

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
            let thumbprints = Self.descendants(of: kdmExt, named: "CertificateThumbprint")
                .compactMap { Self.ownText($0) }
                .filter { $0 != assumeTrustThumbprint }
            if !thumbprints.isEmpty {
                let ours = try ourThumbprints(signer: signer)
                guard !ours.isDisjoint(with: thumbprints) else {
                    throw KDMError.wrongRecipient(kdmRecipient: recipient,
                                                  ours: ourIdentity ?? ours.first ?? "—")
                }
            }
        }

        // 2. Validity window — the single most common real-world failure.
        //    Strict ISO 8601: a lenient parser read "992026-…" as a year.
        guard let beforeText = field("ContentKeysNotValidBefore", under: kdmExt),
              let afterText = field("ContentKeysNotValidAfter", under: kdmExt),
              let notBefore = strictDate(beforeText),
              let notAfter = strictDate(afterText)
        else { throw KDMError.malformed(String(localized: "missing or unreadable validity window")) }
        if now < notBefore { throw KDMError.notYetValid(from: notBefore, title: title) }
        if now >= notAfter { throw KDMError.expired(since: notAfter, title: title) }

        // 3. Unwrap each EncryptedKey with our leaf private key.
        let cipherValues = Self.children(of: priv, named: "EncryptedKey")
            .flatMap { Self.children(of: $0, named: "CipherData") }
            .flatMap { Self.children(of: $0, named: "CipherValue") }
        guard !cipherValues.isEmpty else { throw KDMError.noKeys }

        // ST 430-1: each block names the certificate that signed the KDM, by
        // its ST 430-2 thumbprint (SHA-1 of the TBSCertificate). KDMs this
        // package issued before carried SHA-1 of the whole certificate, which
        // is accepted too.
        let signerPrints = Set([signature.signerThumbprint, signature.signerCertificateDigest]
            .compactMap { Data(base64Encoded: $0) })
        var blocks: [Data] = []
        for node in cipherValues {
            let block = try unwrap(cipherB64: Self.ownText(node) ?? "", leafKey: signer.leafKey)
            guard signerPrints.contains(Data(block[16..<36])) else {
                throw KDMError.malformed(String(localized: "a cipher block names a signer other than the certificate that signed the KDM"))
            }
            blocks.append(block)
        }
        let (keys, skipped) = try Self.keys(fromBlocks: blocks, expectedCPL: cplID)
        guard !keys.isEmpty else { throw KDMError.noKeys }

        // The KDM carries KeyIds, not asset ids — the asset slot is filled
        // with the zero UUID. Every downstream resolution (`aesKey(forKeyID:)`,
        // the package reader's KeyId matching) works off the KeyId.
        let packageName = Self.keystoreSafeName(title, fallback: url.deletingPathExtension().lastPathComponent)
        // Checked like any other key file (security review 2026-12-02, M-1).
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
        parsed.skippedKeyTypes = skipped
        return parsed
    }

    /// The content keys in decrypted 430-1 blocks. A block whose key type is
    /// none of `DCPKeyBundle.keyTypes` is skipped and its type returned —
    /// one key this app cannot place does not cost the operator the others.
    /// Structure or CPL mismatches still refuse the whole KDM.
    static func keys(fromBlocks blocks: [Data], expectedCPL: UUID) throws
        -> (keys: [DCPKeyBundle.Key], skippedTypes: [String]) {
        var keys: [DCPKeyBundle.Key] = []
        var skipped: [String] = []
        for block in blocks {
            let key = try key(from: block, expectedCPL: expectedCPL)
            if DCPKeyBundle.keyTypes.contains(key.keyType) {
                keys.append(key)
            } else {
                skipped.append(DCPKeyBundle.xmlSafeText(key.keyType))
            }
        }
        return (keys, skipped)
    }

    // MARK: - Reading the signed octets

    /// Who signed a KDM whose signature verified, and what was signed.
    struct SignatureFacts {
        var signerSubject: String
        /// ST 430-2 thumbprint, base64(SHA-1(TBSCertificate)).
        var signerThumbprint: String
        /// base64(SHA-1(whole DER)) — the form KDMs from this package carried
        /// in their cipher blocks before the standard one.
        var signerCertificateDigest: String
        var rootSubject: String
        var rootThumbprint: String
        /// AuthenticatedPublic / AuthenticatedPrivate, parsed from the exact
        /// octets their reference digests covered.
        var publicPart: XMLElement
        var privatePart: XMLElement
    }

    /// Verifies the ETM signature of `data` — see `asdcpb_verify_etm_signature`
    /// for exactly what is checked. Certificates are checked at `issued`
    /// (not at all when nil).
    static func verifySignature(_ data: Data, issued: Date?) throws -> SignatureFacts {
        var err = [CChar](repeating: 0, count: 512)
        var result = ASDCPBETMVerification()
        let checkTime = issued.map { max(Int64($0.timeIntervalSince1970.rounded(.down)), 1) } ?? 0
        let status = data.withUnsafeBytes { raw -> Int32 in
            guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return 1 }
            return asdcpb_verify_etm_signature(base, Int32(clamping: raw.count), checkTime,
                                               &result, &err, Int32(err.count))
        }
        guard status == 0 else { throw KDMError.signatureInvalid(String(cString: err)) }
        defer { asdcpb_etm_verification_release(&result) }

        func string<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        func part(_ bytes: UnsafeMutablePointer<CChar>?, _ count: Int32, _ local: String) throws -> XMLElement {
            guard let bytes, count > 0 else { throw KDMError.notAKDM }
            let octets = Data(bytes: bytes, count: Int(count))
            guard let doc = try? UntrustedXML.document(data: octets),
                  let root = doc.rootElement(), root.localName == local
            else { throw KDMError.notAKDM }
            return root
        }
        return SignatureFacts(
            signerSubject: string(result.signerSubject),
            signerThumbprint: string(result.signerThumbprint),
            signerCertificateDigest: string(result.signerCertificateDigest),
            rootSubject: string(result.rootSubject),
            rootThumbprint: string(result.rootThumbprint),
            publicPart: try part(result.authenticatedPublic, result.authenticatedPublicLength,
                                 "AuthenticatedPublic"),
            privatePart: try part(result.authenticatedPrivate, result.authenticatedPrivateLength,
                                  "AuthenticatedPrivate"))
    }

    /// Child elements of `node` with local name `local`.
    static func children(of node: XMLElement, named local: String) -> [XMLElement] {
        (node.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName == local }
    }

    /// Descendant elements of `node` with local name `local`, document order.
    static func descendants(of node: XMLElement, named local: String) -> [XMLElement] {
        var out: [XMLElement] = []
        for child in (node.children ?? []).compactMap({ $0 as? XMLElement }) {
            if child.localName == local { out.append(child) }
            out += descendants(of: child, named: local)
        }
        return out
    }

    /// The one element at `path` under `node`; nil when absent or repeated.
    static func only(_ node: XMLElement, path: [String]) -> XMLElement? {
        var current = node
        for local in path {
            let matches = children(of: current, named: local)
            guard matches.count == 1 else { return nil }
            current = matches[0]
        }
        return current
    }

    static func textAt(_ node: XMLElement, path: [String]) -> String? {
        only(node, path: path).flatMap(ownText)
    }

    /// An element's own text: its text children only — never a comment's or
    /// a processing instruction's — trimmed.
    static func ownText(_ element: XMLElement) -> String? {
        let text = (element.children ?? [])
            .filter { $0.kind == .text }
            .compactMap(\.stringValue)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text
    }

    /// An xs:dateTime as KDMs write it — `YYYY-MM-DDThh:mm:ss`, optional
    /// fraction, then `Z` or `±hh:mm` — and nothing else, before or after.
    static func strictDate(_ text: String) -> Date? {
        let pattern = #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,9})?(Z|[+-]\d{2}:\d{2})$"#
        guard text.range(of: pattern, options: .regularExpression) != nil else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = text.contains(".")
            ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter.date(from: text)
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

    /// Our leaf's thumbprints, as a legacy Transitional 1 KDM's DeviceList may
    /// carry them for its recipient: the ST 430-2 form (SHA-1 of the
    /// TBSCertificate, what other tools write) and SHA-1 of the whole DER.
    private static func ourThumbprints(signer: DCPSigner) throws -> Set<String> {
        let pem = try String(contentsOf: signer.leafCert, encoding: .utf8)
        guard let leafPEM = DCPSigner.firstCertificatePEM(in: pem) else {
            throw KDMError.malformed(String(localized: "the signer leaf certificate could not be read"))
        }
        let der = try DCPSigner.der(fromCertificatePEM: leafPEM)
        let prints = certificateThumbprints(der: der)
        return Set([prints?.tbs, Data(Insecure.SHA1.hash(data: der)).base64EncodedString()].compactMap { $0 })
    }

    /// The ST 430-2 thumbprint and the whole-DER digest of a DER certificate.
    public static func certificateThumbprints(der: Data) -> (tbs: String, whole: String)? {
        var tbs = [CChar](repeating: 0, count: 64), whole = [CChar](repeating: 0, count: 64)
        let status = der.withUnsafeBytes { raw -> Int32 in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return 1 }
            return asdcpb_certificate_thumbprints(base, Int32(clamping: raw.count), &tbs, 64, &whole, 64)
        }
        guard status == 0 else { return nil }
        return (String(cString: tbs), String(cString: whole))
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
