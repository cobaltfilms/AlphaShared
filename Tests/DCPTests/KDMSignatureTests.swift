import XCTest
import CryptoKit
import Security
import AlphaSubCore
import ASDCPBridge
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// An incoming KDM's signature is verified before its keys are kept
/// (security review 2026-12-02, M-1): both reference digests, the RSA
/// signature over SignedInfo, and the certificate chain the KDM carries —
/// see `asdcpb_verify_etm_signature` for exactly what that covers and what
/// it does not. Certificate chains and KDMs are made by the tests, in a temp
/// folder.
final class KDMSignatureTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kdm-signature-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        DCPKeyBundle.keystoreDirectoryOverride = dir.appendingPathComponent("DCPKeys")
    }

    override func tearDown() {
        DCPKeyBundle.keystoreDirectoryOverride = nil
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private let packageName = "ExampleFilm_FTR-1_F_EN-XX_OV"
    private let genuineHex = "00112233445566778899aabbccddeeff"
    private let foreignHex = "ffffffffffffffffffffffffffffffff"

    private static func randomHex() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    private func generateChain(into d: URL, organization: String = "AlphaSub") throws -> DCPSigner {
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var err = [CChar](repeating: 0, count: 512)
        let status = d.path.withCString { dc in organization.withCString { o in
            asdcpb_generate_signer_chain(dc, o, &err, 512) } }
        XCTAssertEqual(status, 0, String(cString: err))
        return DCPSigner(rootCert: d.appendingPathComponent("root.pem"),
                         interCert: d.appendingPathComponent("intermediate.pem"),
                         leafCert: d.appendingPathComponent("leaf.pem"),
                         leafKey: d.appendingPathComponent("leaf.key"))
    }

    private func issueKDM(signer: DCPSigner, now: Date = Date()) throws -> (url: URL, keys: DCPKeyBundle) {
        let cpl = UUID()
        let bundle = DCPKeyBundle(packageName: packageName, contentTitle: "ExampleFilm", createdISO8601: "",
                                  keys: [.init(keyType: "MDIK", keyID: UUID(), keyHex: genuineHex, cplID: cpl, assetID: UUID()),
                                         .init(keyType: "MDAK", keyID: UUID(), keyHex: Self.randomHex(), cplID: cpl, assetID: UUID())])
        let out = dir.appendingPathComponent("kdm-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let url = try XCTUnwrap(try DCPKDMGenerator.generate(
            bundle: bundle, recipientCertificate: signer.leafCert,
            notBefore: now.addingTimeInterval(-3600), notAfter: now.addingTimeInterval(86_400),
            signer: signer, intoDirectory: out).first)
        return (url, bundle)
    }

    private func der(ofPEM url: URL) throws -> Data {
        let pem = try String(contentsOf: url, encoding: .utf8)
        return try DCPSigner.der(fromCertificatePEM: try XCTUnwrap(DCPSigner.firstCertificatePEM(in: pem)))
    }

    /// The TBSCertificate inside a DER certificate, walked here rather than
    /// through the bridge, so the thumbprint is checked independently.
    private func tbs(ofCertificateDER der: Data) -> Data {
        let b = [UInt8](der)
        var i = 0
        func header() -> Int {
            i += 1
            var len = Int(b[i]); i += 1
            if len & 0x80 != 0 {
                let n = len & 0x7f; len = 0
                for _ in 0..<n { len = (len << 8) | Int(b[i]); i += 1 }
            }
            return len
        }
        _ = header()
        let start = i
        let len = header()
        return Data(b[start..<(i + len)])
    }

    /// ST 430-2 thumbprint: base64(SHA-1(TBSCertificate)).
    private func thumbprint(ofPEM url: URL) throws -> String {
        Data(Insecure.SHA1.hash(data: tbs(ofCertificateDER: try der(ofPEM: url)))).base64EncodedString()
    }

    private func signatureRefusal(_ xml: String, signer: DCPSigner, _ file: StaticString = #filePath,
                                  line: UInt = #line) -> String? {
        let url = dir.appendingPathComponent("altered-\(UUID().uuidString).xml")
        do {
            try Data(xml.utf8).write(to: url)
            _ = try DCPKDMParser.parse(url: url, signer: signer)
            XCTFail("an altered KDM was accepted", file: file, line: line)
            return nil
        } catch DCPKDMParser.KDMError.signatureInvalid(let why) {
            return why
        } catch {
            XCTFail("expected signatureInvalid, got \(error)", file: file, line: line)
            return nil
        }
    }

    /// A KDM as issued is accepted, and says who signed it.
    func testAValidKDMIsAcceptedAndNamesItsSigner() throws {
        let signer = try generateChain(into: dir.appendingPathComponent("signer"))
        let (url, bundle) = try issueKDM(signer: signer)
        let parsed = try DCPKDMParser.parse(url: url, signer: signer)
        XCTAssertEqual(Set(parsed.bundle.keys.map(\.keyHex)), Set(bundle.keys.map(\.keyHex)))
        XCTAssertEqual(parsed.signerThumbprint, try thumbprint(ofPEM: signer.leafCert))
        XCTAssertEqual(parsed.rootThumbprint, try thumbprint(ofPEM: signer.rootCert))
        XCTAssertTrue(parsed.signerSubjectName.contains("CN=CS.AlphaSub.SMPTE.LEAF"), parsed.signerSubjectName)
        XCTAssertTrue(parsed.rootSubjectName.contains("CN=.AlphaSub.ROOT"), parsed.rootSubjectName)
    }

    /// The same KDM, re-signed by an independent implementation (xmlsec1)
    /// the way other KDM tools sign: `#WithComments` and exclusive c14n,
    /// with comments in the signed parts. Skipped when xmlsec1 is absent.
    func testAKDMSignedByAnotherImplementationIsAccepted() throws {
        guard let xmlsec = ["/opt/homebrew/bin/xmlsec1", "/usr/local/bin/xmlsec1", "/usr/bin/xmlsec1"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("xmlsec1 not installed")
        }
        let signer = try generateChain(into: dir.appendingPathComponent("signer"))
        let (url, bundle) = try issueKDM(signer: signer)
        let issued = try String(contentsOf: url, encoding: .utf8)
        let start = try XCTUnwrap(issued.range(of: "<dsig:Signature"))
        let end = try XCTUnwrap(issued.range(of: "</dsig:Signature>"))
        let variants: [(c14n: String, transform: String)] = [
            ("http://www.w3.org/TR/2001/REC-xml-c14n-20010315#WithComments", ""),
            ("http://www.w3.org/2001/10/xml-exc-c14n#",
             "<dsig:Transforms><dsig:Transform Algorithm=\"http://www.w3.org/2001/10/xml-exc-c14n#\"/></dsig:Transforms>"),
        ]
        for variant in variants {
            func reference(_ id: String) -> String {
                "<dsig:Reference URI=\"#\(id)\">\(variant.transform)"
                    + "<dsig:DigestMethod Algorithm=\"http://www.w3.org/2001/04/xmlenc#sha256\"/>"
                    + "<dsig:DigestValue/></dsig:Reference>"
            }
            let template = "<dsig:Signature xmlns:dsig=\"http://www.w3.org/2000/09/xmldsig#\"><dsig:SignedInfo>"
                + "<!-- signed comment -->"
                + "<dsig:CanonicalizationMethod Algorithm=\"\(variant.c14n)\"/>"
                + "<dsig:SignatureMethod Algorithm=\"http://www.w3.org/2001/04/xmldsig-more#rsa-sha256\"/>"
                + reference("ID_AuthenticatedPublic") + reference("ID_AuthenticatedPrivate")
                + "</dsig:SignedInfo><dsig:SignatureValue/><dsig:KeyInfo><dsig:X509Data/></dsig:KeyInfo>"
                + "</dsig:Signature>"
            var xml = issued
            xml.replaceSubrange(start.lowerBound..<end.upperBound, with: template)
            xml = xml.replacingOccurrences(of: "<MessageType>", with: "<!-- a comment --><MessageType>")
            let unsigned = dir.appendingPathComponent("template-\(UUID().uuidString).xml")
            let signed = dir.appendingPathComponent("xmlsec-\(UUID().uuidString).xml")
            try Data(xml.utf8).write(to: unsigned)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: xmlsec)
            // --lax-key-search: xmlsec1 1.3 otherwise wants a KeyName in
            // the template to pick the loaded key.
            p.arguments = ["--sign", "--lax-key-search",
                           "--privkey-pem", [signer.leafKey, signer.leafCert, signer.interCert, signer.rootCert]
                               .map(\.path).joined(separator: ","),
                           "--id-attr:Id", "AuthenticatedPublic", "--id-attr:Id", "AuthenticatedPrivate",
                           "--output", signed.path, unsigned.path]
            let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
            try p.run(); p.waitUntilExit()
            let log = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            guard p.terminationStatus == 0 else {
                XCTFail("xmlsec1 could not sign the template: \(log)")
                continue
            }

            let parsed = try DCPKDMParser.parse(url: signed, signer: signer)
            XCTAssertEqual(Set(parsed.bundle.keys.map(\.keyHex)), Set(bundle.keys.map(\.keyHex)), variant.c14n)
            XCTAssertEqual(parsed.signerThumbprint, try thumbprint(ofPEM: signer.leafCert))

            // And one changed character in a signed part still breaks it.
            let signedText = try String(contentsOf: signed, encoding: .utf8)
            let text = signedText.replacingOccurrences(of: "<!-- a comment -->", with: "<!-- a comment --> ")
            XCTAssertEqual(text.contains("<!-- a comment --> "), true)
            let why = signatureRefusal(text, signer: signer)
            XCTAssertTrue(why?.contains("AuthenticatedPublic") ?? false, why ?? "")

            // The comment in SignedInfo is signed under #WithComments and
            // only there: removing it breaks that variant alone.
            let uncommented = signedText.replacingOccurrences(of: "<!-- signed comment -->", with: "")
            XCTAssertNotEqual(uncommented, signedText)
            if variant.c14n.hasSuffix("#WithComments") {
                let why = signatureRefusal(uncommented, signer: signer)
                XCTAssertTrue(why?.contains("does not verify") ?? false, why ?? "")
            } else {
                let url = dir.appendingPathComponent("uncommented-\(UUID().uuidString).xml")
                try Data(uncommented.utf8).write(to: url)
                XCTAssertNoThrow(try DCPKDMParser.parse(url: url, signer: signer))
            }
        }
    }

    /// Altered, unsigned, re-wrapped or carrying someone else's chain: each
    /// is refused before a key is read.
    func testAKDMWithABrokenSignatureIsRefused() throws {
        let signer = try generateChain(into: dir.appendingPathComponent("signer"))
        let other = try generateChain(into: dir.appendingPathComponent("other"), organization: "DEMO")
        let (url, _) = try issueKDM(signer: signer)
        let issued = try String(contentsOf: url, encoding: .utf8)

        // A signed field changed.
        var why = signatureRefusal(issued.replacingOccurrences(
            of: "<ContentTitleText>ExampleFilm</ContentTitleText>",
            with: "<ContentTitleText>ExampleFilm2</ContentTitleText>"), signer: signer)
        XCTAssertTrue(why?.contains("AuthenticatedPublic") ?? false, why ?? "")

        // The signature value changed.
        let sv = try XCTUnwrap(issued.range(of: "<dsig:SignatureValue>"))
        var flipped = issued
        let i = sv.upperBound
        flipped.replaceSubrange(i...i, with: issued[i] == "A" ? "B" : "A")
        why = signatureRefusal(flipped, signer: signer)
        XCTAssertTrue(why?.contains("does not verify") ?? false, why ?? "")

        // No signature at all.
        let sigStart = try XCTUnwrap(issued.range(of: "<dsig:Signature"))
        let sigEnd = try XCTUnwrap(issued.range(of: "</dsig:Signature>"))
        var unsigned = issued
        unsigned.removeSubrange(sigStart.lowerBound..<sigEnd.upperBound)
        why = signatureRefusal(unsigned, signer: signer)
        XCTAssertTrue(why?.contains("not signed") ?? false, why ?? "")

        // Signature wrapping: a second, unsigned AuthenticatedPublic.
        let pubStart = try XCTUnwrap(issued.range(of: "<AuthenticatedPublic"))
        let pubEnd = try XCTUnwrap(issued.range(of: "</AuthenticatedPublic>"))
        let copy = String(issued[pubStart.lowerBound..<pubEnd.upperBound])
            .replacingOccurrences(of: "ID_AuthenticatedPublic", with: "ID_Other")
        var wrapped = issued
        wrapped.insert(contentsOf: copy, at: pubStart.lowerBound)
        why = signatureRefusal(wrapped, signer: signer)
        XCTAssertTrue(why?.contains("two") ?? false, why ?? "")

        // A second element claiming a signed Id.
        var duplicateID = issued
        duplicateID.insert(contentsOf: "<dsig:Object Id=\"ID_AuthenticatedPublic\"/>",
                           at: try XCTUnwrap(duplicateID.range(of: "</dsig:Signature>")).lowerBound)
        why = signatureRefusal(duplicateID, signer: signer)
        XCTAssertTrue(why?.contains("exactly one element") ?? false, why ?? "")

        // Someone else's (self-consistent) chain in KeyInfo.
        func keyInfo(_ s: DCPSigner) throws -> String {
            let out = dir.appendingPathComponent("ki-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let kdm = try XCTUnwrap(try DCPKDMGenerator.generate(
                bundle: DCPKeyBundle(packageName: "x", contentTitle: "x", createdISO8601: "",
                                     keys: [.init(keyID: UUID(), keyHex: genuineHex, cplID: UUID(), assetID: UUID())]),
                recipientCertificate: s.leafCert, notBefore: Date(), notAfter: Date().addingTimeInterval(60),
                signer: s, intoDirectory: out).first)
            let text = try String(contentsOf: kdm, encoding: .utf8)
            let a = try XCTUnwrap(text.range(of: "<dsig:KeyInfo")), b = try XCTUnwrap(text.range(of: "</dsig:KeyInfo>"))
            return String(text[a.lowerBound..<b.upperBound])
        }
        let ours = try keyInfo(signer), theirs = try keyInfo(other)
        why = signatureRefusal(issued.replacingOccurrences(of: ours, with: theirs), signer: signer)
        XCTAssertNotNil(why)

        // Our leaf with their intermediate and root: the chain does not hold.
        let ourBlocks = ours.components(separatedBy: "<dsig:X509Data>").dropFirst()
        let theirBlocks = theirs.components(separatedBy: "<dsig:X509Data>").dropFirst()
        XCTAssertEqual(ourBlocks.count, 3)
        let mixed = "<dsig:KeyInfo xmlns:dsig=\"http://www.w3.org/2000/09/xmldsig#\">"
            + ([ourBlocks.first!] + Array(theirBlocks.dropFirst()))
                .map { "<dsig:X509Data>" + $0.replacingOccurrences(of: "</dsig:KeyInfo>", with: "") }
                .joined() + "</dsig:KeyInfo>"
        why = signatureRefusal(issued.replacingOccurrences(of: ours, with: mixed), signer: signer)
        XCTAssertTrue(why?.contains("chain") ?? false, why ?? "")
    }

    /// What the signature does NOT prove: who signed. A KDM made by anyone
    /// with their own chain — to this Mac's certificate, which every DCP it
    /// signs carries — verifies; its root is reported so it can be seen.
    /// Whether its keys are a title's genuine ones is the essence's call.
    func testASelfConsistentForeignChainVerifiesButIsNamed() throws {
        let us = try generateChain(into: dir.appendingPathComponent("us"))
        let stranger = try generateChain(into: dir.appendingPathComponent("stranger"), organization: "DEMO")
        let cpl = UUID()
        let out = dir.appendingPathComponent("stranger-kdm")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let now = Date()
        let kdm = try XCTUnwrap(try DCPKDMGenerator.generate(
            bundle: DCPKeyBundle(packageName: packageName, contentTitle: "ExampleFilm", createdISO8601: "",
                                 keys: [.init(keyID: UUID(), keyHex: foreignHex, cplID: cpl, assetID: UUID())]),
            recipientCertificate: us.leafCert, notBefore: now.addingTimeInterval(-60),
            notAfter: now.addingTimeInterval(3600), signer: stranger, intoDirectory: out).first)
        let parsed = try DCPKDMParser.parse(url: kdm, signer: us, now: now)
        XCTAssertEqual(parsed.rootThumbprint, try thumbprint(ofPEM: stranger.rootCert))
        XCTAssertNotEqual(parsed.rootThumbprint, try thumbprint(ofPEM: us.rootCert))
        XCTAssertTrue(parsed.rootSubjectName.contains("DEMO"), parsed.rootSubjectName)
    }

    // MARK: - Review of the fix (2026-12-02): ported regression tests

    /// A KDM from `facility` to `recipient` carrying one MDIK key.
    private func issue(from facility: DCPSigner, to recipient: DCPSigner, keyID: UUID = UUID(),
                       keyHex: String? = nil, cpl: UUID = UUID(), title: String = "ExampleFilm",
                       notBefore: Date = Date().addingTimeInterval(-3600),
                       notAfter: Date = Date().addingTimeInterval(86_400)) throws -> URL {
        let out = dir.appendingPathComponent("issued-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        return try XCTUnwrap(try DCPKDMGenerator.generate(
            bundle: DCPKeyBundle(packageName: packageName, contentTitle: title, createdISO8601: "",
                                 keys: [.init(keyType: "MDIK", keyID: keyID, keyHex: keyHex ?? genuineHex,
                                              cplID: cpl, assetID: UUID())]),
            recipientCertificate: recipient.leafCert, notBefore: notBefore, notAfter: notAfter,
            signer: facility, intoDirectory: out).first)
    }

    private func element(_ name: String, in xml: String) throws -> Range<String.Index> {
        let open = try XCTUnwrap(xml.range(of: "<\(name)>")), close = try XCTUnwrap(xml.range(of: "</\(name)>"))
        return open.upperBound..<close.lowerBound
    }

    private func oaepDecrypt(_ b64: String, key: URL) throws -> Data {
        var err = [CChar](repeating: 0, count: 512)
        var plain = [UInt8](repeating: 0, count: 512)
        var n: Int32 = 0
        let status = key.path.withCString { k in b64.withCString { c in
            asdcpb_rsa_oaep_decrypt(k, c, &plain, 512, &n, &err, 512) } }
        XCTAssertEqual(status, 0, String(cString: err))
        return Data(plain[0..<Int(n)])
    }

    /// What anyone holding the recipient's PUBLIC certificate can do.
    private func oaepEncrypt(_ block: Data, to recipient: DCPSigner) throws -> String {
        let cert = try XCTUnwrap(SecCertificateCreateWithData(nil, try der(ofPEM: recipient.leafCert) as CFData))
        let key = try XCTUnwrap(SecCertificateCopyKey(cert))
        let out = SecKeyCreateEncryptedData(key, .rsaEncryptionOAEPSHA1, block as CFData, nil)
        return (try XCTUnwrap(out as Data?)).base64EncodedString()
    }

    /// Re-signs `xml` with xmlsec1 as ST 430-3 tools sign (no Transforms,
    /// `#WithComments`); nil when xmlsec1 is not installed.
    private func resign(_ xml: String, by signer: DCPSigner) throws -> URL? {
        guard let xmlsec = ["/opt/homebrew/bin/xmlsec1", "/usr/local/bin/xmlsec1", "/usr/bin/xmlsec1"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        let start = try XCTUnwrap(xml.range(of: "<dsig:Signature"))
        let end = try XCTUnwrap(xml.range(of: "</dsig:Signature>"))
        func reference(_ id: String) -> String {
            "<dsig:Reference URI=\"#\(id)\"><dsig:DigestMethod Algorithm=\"http://www.w3.org/2001/04/xmlenc#sha256\"/>"
                + "<dsig:DigestValue/></dsig:Reference>"
        }
        let template = "<dsig:Signature xmlns:dsig=\"http://www.w3.org/2000/09/xmldsig#\"><dsig:SignedInfo>"
            + "<dsig:CanonicalizationMethod Algorithm=\"http://www.w3.org/TR/2001/REC-xml-c14n-20010315#WithComments\"/>"
            + "<dsig:SignatureMethod Algorithm=\"http://www.w3.org/2001/04/xmldsig-more#rsa-sha256\"/>"
            + reference("ID_AuthenticatedPublic") + reference("ID_AuthenticatedPrivate")
            + "</dsig:SignedInfo><dsig:SignatureValue/><dsig:KeyInfo><dsig:X509Data/></dsig:KeyInfo></dsig:Signature>"
        var doc = xml
        doc.replaceSubrange(start.lowerBound..<end.upperBound, with: template)
        let unsigned = dir.appendingPathComponent("template-\(UUID().uuidString).xml")
        let signed = dir.appendingPathComponent("resigned-\(UUID().uuidString).xml")
        try Data(doc.utf8).write(to: unsigned)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: xmlsec)
        p.arguments = ["--sign", "--lax-key-search",
                       "--privkey-pem", [signer.leafKey, signer.leafCert, signer.interCert, signer.rootCert]
                           .map(\.path).joined(separator: ","),
                       "--id-attr:Id", "AuthenticatedPublic", "--id-attr:Id", "AuthenticatedPrivate",
                       "--output", signed.path, unsigned.path]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        try p.run(); p.waitUntilExit()
        let log = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(p.terminationStatus, 0, log)
        return signed
    }

    /// H-1. Cipher blocks name their signer by the ST 430-2 thumbprint
    /// (SHA-1 of the TBSCertificate, what libdcp and every other tool
    /// write); this package used to write SHA-1 of the whole certificate and
    /// to refuse the standard form.
    func testCipherBlocksCarryTheStandardSignerThumbprint() throws {
        let us = try generateChain(into: dir.appendingPathComponent("us"))
        let facility = try generateChain(into: dir.appendingPathComponent("facility"), organization: "DEMO")
        let kdm = try String(contentsOf: try issue(from: facility, to: us), encoding: .utf8)
        let block = try oaepDecrypt(String(kdm[try element("enc:CipherValue", in: kdm)]), key: us.leafKey)
        let signerDER = try der(ofPEM: facility.leafCert)
        XCTAssertEqual(Data(block[16..<36]), Data(Insecure.SHA1.hash(data: tbs(ofCertificateDER: signerDER))))
        XCTAssertEqual(DCPKDMParser.certificateThumbprints(der: signerDER)?.tbs,
                       try thumbprint(ofPEM: facility.leafCert))
    }

    /// H-1. Both thumbprint forms are accepted — the standard one from other
    /// tools, the whole-certificate one from KDMs this package issued before
    /// — and any other value is refused. Needs xmlsec1 to re-sign.
    func testBothSignerThumbprintFormsAreAcceptedAndNothingElse() throws {
        let us = try generateChain(into: dir.appendingPathComponent("us"))
        let facility = try generateChain(into: dir.appendingPathComponent("facility"), organization: "DEMO")
        let issued = try String(contentsOf: try issue(from: facility, to: us), encoding: .utf8)
        let cipherRange = try element("enc:CipherValue", in: issued)
        let block = try oaepDecrypt(String(issued[cipherRange]), key: us.leafKey)
        let signerDER = try der(ofPEM: facility.leafCert)
        func variant(_ thumbprint: Data) throws -> URL? {
            var b = block
            b.replaceSubrange(16..<36, with: thumbprint)
            var xml = issued
            xml.replaceSubrange(cipherRange, with: try oaepEncrypt(b, to: us))
            return try resign(xml, by: facility)
        }
        guard let standard = try variant(Data(Insecure.SHA1.hash(data: tbs(ofCertificateDER: signerDER)))) else {
            throw XCTSkip("xmlsec1 not installed")
        }
        XCTAssertEqual(try DCPKDMParser.parse(url: standard, signer: us).keyCount, 1)
        let legacy = try XCTUnwrap(try variant(Data(Insecure.SHA1.hash(data: signerDER))))
        XCTAssertEqual(try DCPKDMParser.parse(url: legacy, signer: us).keyCount, 1)
        let other = try XCTUnwrap(try variant(Data(repeating: 0x5A, count: 20)))
        XCTAssertThrowsError(try DCPKDMParser.parse(url: other, signer: us)) { error in
            guard case DCPKDMParser.KDMError.malformed = error else { return XCTFail("\(error)") }
        }
    }

    /// M-1 of the review. A comment is not signed (a #Id reference drops
    /// comments) but a DOM string value includes its text: a CipherValue,
    /// a title or a validity date could be changed under a signature that
    /// still verified. Only the signed octets are read now.
    func testACommentCannotChangeWhatIsRead() throws {
        let us = try generateChain(into: dir.appendingPathComponent("us"))
        let facility = try generateChain(into: dir.appendingPathComponent("facility"), organization: "DEMO")
        let cpl = UUID(), kid = UUID()
        let genuine = try String(contentsOf: try issue(from: facility, to: us, keyID: kid, cpl: cpl), encoding: .utf8)
        func parse(_ xml: String) throws -> DCPKDMParser.ParsedKDM {
            let url = dir.appendingPathComponent("edited-\(UUID().uuidString).xml")
            try Data(xml.utf8).write(to: url)
            return try DCPKDMParser.parse(url: url, signer: us)
        }

        // An attacker's block, built from public material only, in a comment
        // at the start of the genuine CipherValue.
        var block = Data([0xf1, 0xdc, 0x12, 0x44, 0x60, 0x16, 0x9a, 0x0e, 0x85, 0xbc, 0x30, 0x06, 0x42, 0xf8, 0x66, 0xab])
        block += Data(Insecure.SHA1.hash(data: tbs(ofCertificateDER: try der(ofPEM: facility.leafCert))))
        block += withUnsafeBytes(of: cpl.uuid) { Data($0) } + Data("MDIK".utf8) + withUnsafeBytes(of: kid.uuid) { Data($0) }
        block += Data(genuine[try element("ContentKeysNotValidBefore", in: genuine)].utf8)
        block += Data(genuine[try element("ContentKeysNotValidAfter", in: genuine)].utf8)
        block += Data(repeating: 0xA7, count: 16)
        XCTAssertEqual(block.count, 138)
        let injected = genuine.replacingOccurrences(
            of: "<enc:CipherValue>", with: "<enc:CipherValue><!--\(try oaepEncrypt(block, to: us))-->")
        XCTAssertEqual(try parse(injected).bundle.keys.map(\.keyHex), [genuineHex], "the signed key, not the comment's")

        // A title prefix, a value split by a comment, CDATA and a character
        // reference: all read as signed.
        for edit in ["<ContentTitleText><!--Another_Title_-->ExampleFilm", "<ContentTitleText>Example<!-- -->Film",
                     "<ContentTitleText>Exam<!--x-->ple<![CDATA[Fi]]>l&#109;"] {
            let xml = genuine.replacingOccurrences(of: "<ContentTitleText>ExampleFilm", with: edit)
            XCTAssertNotEqual(xml, genuine)
            let parsed = try parse(xml)
            XCTAssertEqual(parsed.contentTitle, "ExampleFilm")
            XCTAssertEqual(parsed.bundle.packageName, "ExampleFilm")
        }

        // An expired KDM stays expired.
        let now = Date()
        let expired = try String(contentsOf: try issue(from: facility, to: us, notBefore: now.addingTimeInterval(-7200),
                                                       notAfter: now.addingTimeInterval(-3600)), encoding: .utf8)
        let revived = expired.replacingOccurrences(of: "<ContentKeysNotValidAfter>", with: "<ContentKeysNotValidAfter><!--99-->")
        XCTAssertThrowsError(try parse(revived)) { error in
            guard case DCPKDMParser.KDMError.expired = error else { return XCTFail("\(error)") }
        }
    }

    /// Dates are ISO 8601 as KDMs write them and nothing around them: the
    /// lenient reader took "992026-…" for a year, so one inserted character
    /// moved a validity window by millennia.
    func testDatesAreReadStrictly() {
        let original = "2026-01-31T10:20:30+00:00"
        let base = DCPKDMParser.strictDate(original)
        XCTAssertNotNil(base)
        XCTAssertNotNil(DCPKDMParser.strictDate("2026-01-31T10:20:30Z"))
        XCTAssertNotNil(DCPKDMParser.strictDate("2026-01-31T10:20:30.250-05:00"))
        for bad in ["992026-01-31T10:20:30+00:00", "-72026-01-31T10:20:30+00:00", original + " ",
                    " " + original, original + "2099-01-01T00:00:00+00:00", "2026-01-31 10:20:30+00:00",
                    "2026-1-31T10:20:30+00:00", "2026-01-31T10:20:30", ""] {
            XCTAssertNil(DCPKDMParser.strictDate(bad), bad)
        }
        // No insertion of one or two characters anywhere moves it by a day.
        let chars = Array(original), alphabet = Array("0123456789-:+TZ. ")
        for at in 0...chars.count {
            var inserts = alphabet.map { String($0) }
            for a in alphabet { for b in alphabet { inserts.append(String([a, b])) } }
            for insert in inserts {
                let candidate = String(chars[..<at]) + insert + String(chars[at...])
                if let date = DCPKDMParser.strictDate(candidate), let base {
                    XCTAssertLessThan(abs(date.timeIntervalSince(base)), 86_400, candidate)
                }
            }
        }
    }

    /// The bridge's base64 refuses anything after the padding and any
    /// character outside the alphabet; it used to stop at the first '='.
    func testBase64IsReadStrictly() throws {
        let us = try generateChain(into: dir.appendingPathComponent("us"))
        func reason(_ b64: String) -> String {
            var err = [CChar](repeating: 0, count: 512)
            var plain = [UInt8](repeating: 0, count: 512)
            var n: Int32 = 0
            _ = us.leafKey.path.withCString { k in b64.withCString { c in
                asdcpb_rsa_oaep_decrypt(k, c, &plain, 512, &n, &err, 512) } }
            return String(cString: err)
        }
        let valid = Data(repeating: 1, count: 256).base64EncodedString()
        XCTAssertFalse(reason(valid).contains("base64"), "well-formed: fails later, at OAEP")
        XCTAssertFalse(reason(valid.prefix(76) + "\n" + valid.dropFirst(76)).contains("base64"), "wrapped lines are fine")
        for bad in [valid + "AAAA", valid + "=", "AAAA=AAA", "AA!A" + valid.dropFirst(4), "AAAAA", "AAA"] {
            XCTAssertTrue(reason(bad).contains("base64"), String(bad.suffix(12)))
        }
    }

    /// L-5. Serial numbers are only unique per issuer: another chain's leaf
    /// with the same serial in KeyInfo is told apart by issuer, and two
    /// certificates the Signer element cannot tell apart are refused.
    func testTheSignerCertificateTieBreakIsWellDefined() throws {
        let signer = try generateChain(into: dir.appendingPathComponent("signer"))
        let other = try generateChain(into: dir.appendingPathComponent("other"), organization: "DEMO")
        let issued = try String(contentsOf: issueKDM(signer: signer).url, encoding: .utf8)
        func firstX509Data(_ xml: String) throws -> String {
            let a = try XCTUnwrap(xml.range(of: "<dsig:X509Data>")), b = try XCTUnwrap(xml.range(of: "</dsig:X509Data>"))
            return String(xml[a.lowerBound..<b.upperBound])
        }
        let ourLeaf = try firstX509Data(issued)
        let theirLeaf = try firstX509Data(try String(contentsOf: issueKDM(signer: other).url, encoding: .utf8))
        func parse(_ xml: String) throws -> DCPKDMParser.ParsedKDM {
            let url = dir.appendingPathComponent("keyinfo-\(UUID().uuidString).xml")
            try Data(xml.utf8).write(to: url)
            return try DCPKDMParser.parse(url: url, signer: signer)
        }
        let sameSerial = issued.replacingOccurrences(of: ourLeaf, with: theirLeaf + ourLeaf)
        XCTAssertEqual(try parse(sameSerial).signerThumbprint, try thumbprint(ofPEM: signer.leafCert))
        let twice = issued.replacingOccurrences(of: ourLeaf, with: ourLeaf + ourLeaf)
        XCTAssertThrowsError(try parse(twice)) { error in
            guard case DCPKDMParser.KDMError.signatureInvalid(let why) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(why.contains("does not single one out"), why)
        }
    }

    /// L-5. A key type this app cannot place costs that key, not the KDM.
    func testAnUnknownKeyTypeSkipsThatKeyOnly() throws {
        let cpl = UUID()
        func block(_ type: String) -> Data {
            var b = Data([0xf1, 0xdc, 0x12, 0x44, 0x60, 0x16, 0x9a, 0x0e, 0x85, 0xbc, 0x30, 0x06, 0x42, 0xf8, 0x66, 0xab])
            b += Data(repeating: 0, count: 20) + withUnsafeBytes(of: cpl.uuid) { Data($0) } + Data(type.utf8)
            b += withUnsafeBytes(of: UUID().uuid) { Data($0) } + Data(String(repeating: "2026-01-01T00:00:00+00:00", count: 2).utf8)
            return b + Data(repeating: 0x11, count: 16)
        }
        let (keys, skipped) = try DCPKDMParser.keys(fromBlocks: [block("MDIK"), block("ZZZZ"), block("FMAK")],
                                                    expectedCPL: cpl)
        XCTAssertEqual(keys.map(\.keyType), ["MDIK", "FMAK"])
        XCTAssertEqual(skipped, ["ZZZZ"])
        XCTAssertThrowsError(try DCPKDMParser.keys(fromBlocks: [block("MDIK")], expectedCPL: UUID()),
                             "a block for another composition still refuses the KDM")
    }

    /// Signature-wrapping variants from the review: the signed part hidden in
    /// ds:Object behind a forged one, the forged one claiming the Id under
    /// another spelling, a look-alike in another namespace, a namespace
    /// added to the root. All refused.
    func testSignatureWrappingVariantsAreRefused() throws {
        let signer = try generateChain(into: dir.appendingPathComponent("signer"))
        let issued = try String(contentsOf: issueKDM(signer: signer).url, encoding: .utf8)
        let pubStart = try XCTUnwrap(issued.range(of: "<AuthenticatedPublic"))
        let pubEnd = try XCTUnwrap(issued.range(of: "</AuthenticatedPublic>"))
        let original = String(issued[pubStart.lowerBound..<pubEnd.upperBound])
        let forged = original.replacingOccurrences(of: "<ContentTitleText>ExampleFilm<", with: "<ContentTitleText>FORGED<")
        func hidden(_ replacement: String) -> String {
            var w = issued
            w.replaceSubrange(pubStart.lowerBound..<pubEnd.upperBound, with: replacement)
            return w.replacingOccurrences(of: "</dsig:Signature>", with: "<dsig:Object>" + original + "</dsig:Object></dsig:Signature>")
        }
        var variants = [
            hidden(forged.replacingOccurrences(of: "ID_AuthenticatedPublic", with: "ID_Forged")),
            hidden(forged),
            issued.replacingOccurrences(of: "<DCinemaSecurityMessage ", with: "<DCinemaSecurityMessage xmlns:zz=\"urn:zz\" "),
        ]
        for spelling in ["ID", "id", "xml:id"] {
            variants.append(hidden(forged.replacingOccurrences(of: "Id=\"ID_AuthenticatedPublic\"",
                                                               with: "\(spelling)=\"ID_AuthenticatedPublic\"")))
        }
        var lookalike = issued
        lookalike.insert(contentsOf: forged.replacingOccurrences(
            of: "<AuthenticatedPublic Id=\"ID_AuthenticatedPublic\"", with: "<AuthenticatedPublic xmlns=\"urn:other\" Id=\"x\""),
            at: pubStart.lowerBound)
        variants.append(lookalike)
        for (i, xml) in variants.enumerated() {
            let url = dir.appendingPathComponent("wrapped-\(i).xml")
            try Data(xml.utf8).write(to: url)
            XCTAssertThrowsError(try DCPKDMParser.parse(url: url, signer: signer), "variant \(i)") { error in
                guard case DCPKDMParser.KDMError.signatureInvalid = error else { return XCTFail("variant \(i): \(error)") }
            }
        }
    }

    /// The review's mutation run, deterministic and short: random byte
    /// edits, cuts, copies and token insertions. Nothing crashes, and every
    /// document still accepted yields exactly the signed content of the
    /// original — never anything an edit put there.
    func testMutatedKDMsNeverYieldAlteredContent() throws {
        let signer = try generateChain(into: dir.appendingPathComponent("signer"))
        let issued = Array(try Data(contentsOf: issueKDM(signer: signer).url))
        let reference = try DCPKDMParser.verifySignature(Data(issued), issued: nil)
        struct SplitMix: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }
        var rng = SplitMix(state: 0x4D31_5245_5649_4557)
        let tokens: [[UInt8]] = ["<!--", "-->", "<![CDATA[", "]]>", "&#0;", "&amp;", "=", "==", "\u{0}",
                                 "Id=\"ID_AuthenticatedPublic\"", "</AuthenticatedPublic>", "<dsig:SignedInfo>",
                                 "<dsig:X509Certificate>AAAA</dsig:X509Certificate>", "xmlns=\"\"",
                                 "http://www.w3.org/2001/10/xml-exc-c14n#WithComments"].map { Array($0.utf8) }
        var accepted = 0
        for _ in 0..<1_500 {
            var doc = issued
            for _ in 0..<Int.random(in: 1...3, using: &rng) {
                let at = Int.random(in: 0..<doc.count, using: &rng)
                switch Int.random(in: 0..<5, using: &rng) {
                case 0: doc[at] = UInt8.random(in: 0...255, using: &rng)
                case 1: doc.removeSubrange(at..<min(doc.count, at + Int.random(in: 1...200, using: &rng)))
                case 2:
                    let end = min(doc.count, at + Int.random(in: 1...400, using: &rng))
                    doc.insert(contentsOf: doc[at..<end], at: Int.random(in: 0..<doc.count, using: &rng))
                case 3: doc.insert(contentsOf: tokens[Int.random(in: 0..<tokens.count, using: &rng)], at: at)
                default: doc[at] = [UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "\""), UInt8(ascii: " ")][Int.random(in: 0..<4, using: &rng)]
                }
                if doc.isEmpty { doc = [0x3C] }
            }
            guard let facts = try? DCPKDMParser.verifySignature(Data(doc), issued: nil) else { continue }
            accepted += 1
            XCTAssertEqual(facts.publicPart.xmlString, reference.publicPart.xmlString)
            XCTAssertEqual(facts.privatePart.xmlString, reference.privatePart.xmlString)
            XCTAssertEqual(facts.signerThumbprint, reference.signerThumbprint)
        }
        XCTAssertLessThan(accepted, 1_500, "the run must reach the refusals")
    }
}
