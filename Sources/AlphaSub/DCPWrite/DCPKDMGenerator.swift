import Foundation
import AlphaSubCore
import AlphaSubDCPRead
import ASDCPBridge

// MARK: - KDM generation (SMPTE 430-1)
//
// A KDM (Key Delivery Message) delivers the AES content keys of an encrypted
// DCP to one specific projector/SMS, valid for a bounded time window. The
// keys come from a `DCPKeyBundle` (the portable failsafe) so a KDM can be
// issued from any workstation, long after the DCP was authored, independent
// of the signer that created the package.
//
// Each key is packed into the 430-1 138-byte cipher block and RSA-OAEP
// wrapped to the recipient certificate's public key; the resulting ETM
// (430-3) is signed with our own signer chain.

public enum DCPKDMGenerator {
    public enum KDMError: LocalizedError {
        case noKeys
        case badRecipientCertificate
        case generationFailed(String)
        public var errorDescription: String? {
            switch self {
            case .noKeys:
                return String(localized: "This bundle has no content keys — the DCP is not encrypted, so no KDM is needed.")
            case .badRecipientCertificate:
                return String(localized: "The recipient certificate could not be read. Provide the projector/server's PEM certificate.")
            case .generationFailed(let m):
                return String(localized: "KDM generation failed. \(m)")
            }
        }
    }

    /// 25-char ISO 8601 with a numeric zone, as the 430-1 cipher block requires.
    /// Same spelling every other DCP timestamp uses — see `DCPIssueDate`.
    static func formatValidity(_ date: Date) -> String {
        DCPIssueDate.string(from: date)
    }

    /// Issues one KDM PER CPL in the bundle (a KDM targets a single
    /// composition), to the recipient certificate, valid across
    /// [notBefore, notAfter]. Writes each `<packageName>_KDM_<cpl>.xml` into
    /// `directory` and returns the written URLs.
    ///
    /// The bundle is validated first (`DCPKeyBundle.validated()`, which
    /// throws `DigestError.invalidEntry`): a KDM is signed with the
    /// operator's certificate, and nothing a key file says goes into one
    /// unchecked (security review 2026-12-02, M-1).
    @discardableResult
    public static func generate(bundle: DCPKeyBundle,
                                recipientCertificate: URL,
                                notBefore: Date,
                                notAfter: Date,
                                annotation: String? = nil,
                                signer: DCPSigner,
                                intoDirectory directory: URL) throws -> [URL] {
        guard !bundle.keys.isEmpty else { throw KDMError.noKeys }
        let bundle = try bundle.validated()
        guard FileManager.default.fileExists(atPath: recipientCertificate.path) else {
            throw KDMError.badRecipientCertificate
        }
        // Group keys by their owning CPL — one KDM per composition.
        var order: [String] = []
        var keysByCPL: [String: [DCPKeyBundle.Key]] = [:]
        for key in bundle.keys {
            if keysByCPL[key.cplID] == nil { order.append(key.cplID) }
            keysByCPL[key.cplID, default: []].append(key)
        }

        let before = formatValidity(notBefore)
        let after = formatValidity(notAfter)
        var written: [URL] = []
        for (index, cplID) in order.enumerated() {
            let keys = keysByCPL[cplID] ?? []
            let shortID = cplID.replacingOccurrences(of: "urn:uuid:", with: "").prefix(8)
            let suffix = order.count == 1 ? "" : "_\(index + 1)"
            let outURL = directory.appendingPathComponent(
                "\(bundle.packageName)_KDM\(suffix)_\(shortID).xml")
            try generateOne(
                cplID: cplID, keys: keys,
                contentTitle: bundle.contentTitle,
                annotation: annotation ?? "KDM — \(bundle.packageName)",
                recipientCertificate: recipientCertificate,
                before: before, after: after, signer: signer, to: outURL)
            written.append(outURL)
        }
        return written
    }

    // MARK: Batch

    /// What happened to one recipient.
    public struct BatchOutcome: Sendable {
        public let target: DCPKDMTargets.Target
        /// KDMs written for this recipient — one per composition in the bundle.
        public let written: [URL]
        /// Non-nil when this recipient produced nothing.
        public let failure: String?
    }

    /// Issues KDMs for every recipient, into `directory`, named and foldered
    /// the way a cinema files them (`DCPKDMTargets.outputURL`).
    ///
    /// One recipient failing does not stop the others: a CERTS folder is a
    /// batch, and losing eleven screens because the twelfth has an unreadable
    /// certificate is not a service to anyone. Every outcome is returned.
    public static func generateBatch(bundle unvalidated: DCPKeyBundle,
                                     targets: [DCPKDMTargets.Target],
                                     notBefore: Date,
                                     notAfter: Date,
                                     annotation: String? = nil,
                                     signer: DCPSigner,
                                     intoDirectory directory: URL,
                                     progress: ((Int, Int) -> Void)? = nil) -> [BatchOutcome] {
        guard !unvalidated.keys.isEmpty else {
            return targets.map {
                BatchOutcome(target: $0, written: [],
                             failure: KDMError.noKeys.localizedDescription)
            }
        }
        let bundle: DCPKeyBundle
        do {
            bundle = try unvalidated.validated()
        } catch {
            return targets.map {
                BatchOutcome(target: $0, written: [], failure: error.localizedDescription)
            }
        }
        // One KDM per composition, so a multi-CPL package needs its CPLs told
        // apart in the filename; a single-CPL one carries no suffix at all.
        var order: [String] = []
        var keysByCPL: [String: [DCPKeyBundle.Key]] = [:]
        for key in bundle.keys {
            if keysByCPL[key.cplID] == nil { order.append(key.cplID) }
            keysByCPL[key.cplID, default: []].append(key)
        }
        let before = formatValidity(notBefore)
        let after = formatValidity(notAfter)

        var outcomes: [BatchOutcome] = []
        for (index, target) in targets.enumerated() {
            progress?(index, targets.count)
            var written: [URL] = []
            var failure: String?
            for cplID in order {
                let suffix = order.count == 1 ? nil
                    : String(cplID.replacingOccurrences(of: "urn:uuid:", with: "").prefix(8))
                let out = DCPKDMTargets.outputURL(for: target,
                                                   contentTitle: bundle.contentTitle,
                                                   cplSuffix: suffix,
                                                   in: directory)
                do {
                    try FileManager.default.createDirectory(
                        at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try generateOne(
                        cplID: cplID, keys: keysByCPL[cplID] ?? [],
                        contentTitle: bundle.contentTitle,
                        annotation: annotation ?? "KDM — \(bundle.packageName)",
                        recipientCertificate: target.certificate,
                        before: before, after: after, signer: signer, to: out)
                    written.append(out)
                } catch {
                    failure = error.localizedDescription
                    break
                }
            }
            outcomes.append(BatchOutcome(target: target, written: written, failure: failure))
        }
        progress?(targets.count, targets.count)
        return outcomes
    }

    private static func generateOne(cplID: String, keys: [DCPKeyBundle.Key],
                                    contentTitle: String, annotation: String,
                                    recipientCertificate: URL,
                                    before: String, after: String,
                                    signer: DCPSigner, to outputURL: URL) throws {
        var err = [CChar](repeating: 0, count: 512)
        // Keep every C string alive for the duration of the call.
        try withCStrings(keys.flatMap { [$0.keyType, $0.keyID, $0.keyHex] }) { keyStrings in
            var kdmKeys: [ASDCPBKDMKey] = []
            for i in keys.indices {
                kdmKeys.append(ASDCPBKDMKey(keyType: keyStrings[i*3],
                                            keyIdUUID: keyStrings[i*3 + 1],
                                            keyHex: keyStrings[i*3 + 2]))
            }
            let status = kdmKeys.withUnsafeBufferPointer { keysPtr -> Int32 in
                recipientCertificate.path.withCString { recipC in
                    signer.leafKey.path.withCString { keyC in
                        signer.leafCert.path.withCString { leafC in
                            signer.interCert.path.withCString { interC in
                                signer.rootCert.path.withCString { rootC in
                                    cplID.withCString { cplC in
                                        contentTitle.withCString { titleC in
                                            annotation.withCString { annC in
                                                before.withCString { beforeC in
                                                    after.withCString { afterC in
                                                        outputURL.path.withCString { outC in
                                                            asdcpb_generate_kdm(
                                                                recipC, keyC, leafC, interC, rootC,
                                                                cplC, titleC, annC, beforeC, afterC,
                                                                keysPtr.baseAddress, Int32(kdmKeys.count),
                                                                outC, &err, 512)
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            guard status == 0 else {
                throw KDMError.generationFailed(String(cString: err))
            }
        }
    }

    /// Holds C strings alive for the closure body — ASDCPBKDMKey stores raw
    /// `const char *` pointers, so the backing storage must outlive the call.
    private static func withCStrings<R>(_ strings: [String],
                                        _ body: ([UnsafePointer<CChar>]) throws -> R) rethrows -> R {
        func recurse(_ index: Int, _ acc: [UnsafePointer<CChar>]) throws -> R {
            if index == strings.count { return try body(acc) }
            return try strings[index].withCString { ptr in
                try recurse(index + 1, acc + [ptr])
            }
        }
        return try recurse(0, [])
    }
}
