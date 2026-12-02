import Foundation
import Security

// MARK: - Recipient certificate resolution
//
// KDM recipient certificates arrive in every shape: a bare .pem, a .crt, a
// .cert, a whole chain file, or a folder holding several of these (EasyDCP
// exports a `.cert.sha256.crt` leaf plus a `.chain.sha256.pem`). We accept any
// of them and produce a single-cert PEM (the recipient leaf) that the OpenSSL
// bridge reads with PEM_read_X509.

public enum DCPRecipientCertificate {
    public enum CertError: LocalizedError {
        case noCertificateFound
        case unreadable
        public var errorDescription: String? {
            switch self {
            case .noCertificateFound:
                return String(localized: "No X.509 certificate was found in that file or folder. Point at the projector/server certificate (PEM or DER).")
            case .unreadable:
                return String(localized: "The certificate file could not be read.")
            }
        }
    }

    /// Resolves a user selection (file or folder) to a normalized single-cert
    /// PEM on disk, returning its URL. The leaf certificate is chosen when a
    /// chain is present.
    public static func resolve(from url: URL) throws -> URL {
        let candidates = try candidateFiles(at: url)
        // Collect every certificate found across the candidates, remembering
        // which file each came from so we can prefer a dedicated leaf file.
        var certs: [(cert: SecCertificate, fromLeafLikeName: Bool)] = []
        for file in candidates {
            guard let data = try? Data(contentsOf: file) else { continue }
            let name = file.lastPathComponent.lowercased()
            let leafLike = !name.contains("chain") &&
                (name.contains(".crt") || name.contains("cert") || name.contains("leaf"))
            for cert in parseCertificates(data) {
                certs.append((cert, leafLike))
            }
        }
        guard !certs.isEmpty else { throw CertError.noCertificateFound }

        // Prefer a cert from a leaf-like filename; otherwise the leaf of the
        // chain (the one that is not a CA / not self-issued signer of others).
        let chosen = certs.first(where: { $0.fromLeafLikeName })?.cert
            ?? leafOfChain(certs.map(\.cert))

        let der = SecCertificateCopyData(chosen) as Data
        let pem = pemEncode(der)
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("kdm-recipient-\(UUID().uuidString).pem")
        try pem.write(to: out)
        return out
    }

    private static func candidateFiles(at url: URL) throws -> [URL] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw CertError.unreadable
        }
        if isDir.boolValue {
            let items = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: nil)) ?? []
            // Leaf-like names first so a dedicated .crt wins over a chain.
            return items.sorted { a, b in
                let an = a.lastPathComponent.lowercased()
                let bn = b.lastPathComponent.lowercased()
                return (!an.contains("chain") && an.contains("crt")) &&
                       !(!bn.contains("chain") && bn.contains("crt")) ? true : an < bn
            }
        }
        return [url]
    }

    /// Parses one or more certificates from PEM or DER bytes.
    static func parseCertificates(_ data: Data) -> [SecCertificate] {
        // DER: a single certificate.
        if let cert = SecCertificateCreateWithData(nil, data as CFData) {
            return [cert]
        }
        // PEM: possibly several BEGIN/END CERTIFICATE blocks.
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        var result: [SecCertificate] = []
        let pattern = "-----BEGIN CERTIFICATE-----([\\s\\S]*?)-----END CERTIFICATE-----"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range(at: 1), in: text) else { continue }
            let b64 = text[r].components(separatedBy: .whitespacesAndNewlines).joined()
            if let der = Data(base64Encoded: b64),
               let cert = SecCertificateCreateWithData(nil, der as CFData) {
                result.append(cert)
            }
        }
        return result
    }

    /// The leaf of a chain: the certificate that is not the issuer of any other
    /// certificate in the set (falls back to the first).
    private static func leafOfChain(_ certs: [SecCertificate]) -> SecCertificate {
        guard certs.count > 1 else { return certs[0] }
        let subjects = certs.map { subjectData($0) }
        for (i, cert) in certs.enumerated() {
            let issuer = issuerData(cert)
            let isIssuerOfAnother = subjects.enumerated().contains { j, subj in
                j != i && subj == issuer
            }
            // A leaf is never the issuer of another cert in the bundle.
            if !certs.enumerated().contains(where: { k, other in
                k != i && issuerData(other) == subjectData(cert)
            }) {
                _ = isIssuerOfAnother
                return cert
            }
        }
        return certs[0]
    }

    private static func subjectData(_ cert: SecCertificate) -> Data? {
        SecCertificateCopyNormalizedSubjectSequence(cert) as Data?
    }
    private static func issuerData(_ cert: SecCertificate) -> Data? {
        SecCertificateCopyNormalizedIssuerSequence(cert) as Data?
    }

    private static func pemEncode(_ der: Data) -> Data {
        let b64 = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return Data("-----BEGIN CERTIFICATE-----\n\(b64)\n-----END CERTIFICATE-----\n".utf8)
    }
}
