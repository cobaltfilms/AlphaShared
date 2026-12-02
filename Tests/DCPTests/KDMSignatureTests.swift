import XCTest
import CryptoKit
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

    private func thumbprint(ofPEM url: URL) throws -> String {
        let pem = try String(contentsOf: url, encoding: .utf8)
        let der = try DCPSigner.der(fromCertificatePEM: try XCTUnwrap(DCPSigner.firstCertificatePEM(in: pem)))
        return Data(Insecure.SHA1.hash(data: der)).base64EncodedString()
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
}
