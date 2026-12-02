import XCTest
import AlphaSubCore
import CryptoKit
import ASDCPBridge
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

final class DCPKDMTests: XCTestCase {

    private var dir: URL!
    private var recipDir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-kdm-signer-\(UUID().uuidString)")
        recipDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-kdm-recip-\(UUID().uuidString)")
        for d in [dir!, recipDir!] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
    }
    override func tearDown() {
        for d in [dir, recipDir] { if let d { try? FileManager.default.removeItem(at: d) } }
    }

    private func generateChain(into d: URL) throws -> DCPSigner {
        var err = [CChar](repeating: 0, count: 512)
        let status = d.path.withCString { dc in "AlphaSub".withCString { o in
            asdcpb_generate_signer_chain(dc, o, &err, 512) } }
        XCTAssertEqual(status, 0, String(cString: err))
        return DCPSigner(
            rootCert: d.appendingPathComponent("root.pem"),
            interCert: d.appendingPathComponent("intermediate.pem"),
            leafCert: d.appendingPathComponent("leaf.pem"),
            leafKey: d.appendingPathComponent("leaf.key"))
    }

    func testKDMStructureAndKeyRecovery() throws {
        let signer = try generateChain(into: dir)
        let recipient = try generateChain(into: recipDir)

        let cplID = UUID()
        let keyHex0 = "00112233445566778899aabbccddeeff"
        let keyHex1 = "ffeeddccbbaa99887766554433221100"
        let bundle = DCPKeyBundle(
            packageName: "TEST_FTR_KDM",
            contentTitle: "KDM Round Trip",
            createdISO8601: "2026-07-26T00:00:00Z",
            keys: [
                DCPKeyBundle.Key(keyType: "MDIK", keyID: UUID(), keyHex: keyHex0,
                                 cplID: cplID, assetID: UUID()),
                DCPKeyBundle.Key(keyType: "MDAK", keyID: UUID(), keyHex: keyHex1,
                                 cplID: cplID, assetID: UUID()),
            ])

        let before = Date(timeIntervalSince1970: 1_800_000_000)      // 2027
        let after = before.addingTimeInterval(60 * 60 * 24 * 30)     // +30 days
        let written = try DCPKDMGenerator.generate(
            bundle: bundle,
            recipientCertificate: recipient.leafCert,
            notBefore: before, notAfter: after,
            signer: signer, intoDirectory: dir)
        // Both keys share one CPL → one KDM.
        XCTAssertEqual(written.count, 1)
        let kdmURL = written[0]

        let xml = try String(contentsOf: kdmURL, encoding: .utf8)

        // ETM skeleton + both authenticated sections.
        XCTAssertTrue(xml.contains("DCinemaSecurityMessage"))
        XCTAssertTrue(xml.contains("Id=\"ID_AuthenticatedPublic\""))
        XCTAssertTrue(xml.contains("Id=\"ID_AuthenticatedPrivate\""))
        // Two references in the signature — one per authenticated section.
        XCTAssertTrue(xml.contains("URI=\"#ID_AuthenticatedPublic\""))
        XCTAssertTrue(xml.contains("URI=\"#ID_AuthenticatedPrivate\""))
        // KDM required extensions.
        XCTAssertTrue(xml.contains("KDMRequiredExtensions"))
        XCTAssertTrue(xml.contains("urn:uuid:\(cplID.uuidString.lowercased())"))
        XCTAssertTrue(xml.contains(DCPKDMGenerator.formatValidity(before)))
        XCTAssertTrue(xml.contains("rsa-oaep-mgf1p"))
        // One EncryptedKey and one TypedKeyId per content key.
        XCTAssertEqual(xml.components(separatedBy: "<enc:EncryptedKey>").count - 1, 2)
        XCTAssertEqual(xml.components(separatedBy: "<TypedKeyId>").count - 1, 2)
        XCTAssertTrue(xml.contains("MDIK") && xml.contains("MDAK"))
        // Signed — fully dsig-prefixed (EasyDCP keys cert extraction on it).
        XCTAssertTrue(xml.contains("<dsig:SignatureValue>"))
        XCTAssertTrue(xml.contains("<dsig:X509Certificate>"))
        XCTAssertTrue(xml.contains("<dsig:SignedInfo"))
        // 430-3 8.1: CipherValue base64 wrapped at <= 76 chars per line.
        let cipherRegex = try NSRegularExpression(pattern: "<enc:CipherValue>([\\s\\S]*?)</enc:CipherValue>")
        let ns = xml as NSString
        let matches = cipherRegex.matches(in: xml, range: NSRange(location: 0, length: ns.length))
        XCTAssertFalse(matches.isEmpty)
        for m in matches {
            let content = ns.substring(with: m.range(at: 1))
            for line in content.split(separator: "\n") {
                XCTAssertLessThanOrEqual(line.count, 76,
                    "CipherValue lines must be wrapped at 76 chars (SMPTE 430-3 8.1)")
            }
        }

        // Recover the first content key: decrypt CipherValue with the
        // recipient private key and validate the 430-1 138-byte block.
        guard let openssl = ["/opt/homebrew/bin/openssl", "/usr/bin/openssl"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("openssl not found")
        }
        let doc = try XMLDocument(contentsOf: kdmURL, options: [])
        let cipherNodes = try doc.nodes(forXPath: "//*[local-name()='CipherValue']")
        XCTAssertEqual(cipherNodes.count, 2)
        let firstB64 = (cipherNodes[0].stringValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cipher = try XCTUnwrap(Data(base64Encoded: firstB64, options: .ignoreUnknownCharacters))
        XCTAssertEqual(cipher.count, 256, "2048-bit RSA ciphertext")

        let cipherFile = dir.appendingPathComponent("c0.bin")
        let plainFile = dir.appendingPathComponent("p0.bin")
        try cipher.write(to: cipherFile)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: openssl)
        p.arguments = ["pkeyutl", "-decrypt", "-inkey", recipient.leafKey.path,
                       "-pkeyopt", "rsa_padding_mode:oaep",
                       "-in", cipherFile.path, "-out", plainFile.path]
        let perr = Pipe(); p.standardError = perr
        try p.run(); p.waitUntilExit()
        let etext = String(data: perr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(p.terminationStatus, 0, "decrypt failed: \(etext)")

        let block = try Data(contentsOf: plainFile)
        XCTAssertEqual(block.count, 138, "430-1 cipher block is 138 bytes")
        // Structure ID prefix.
        let structureID: [UInt8] = [0xf1,0xdc,0x12,0x44,0x60,0x16,0x9a,0x0e,
                                    0x85,0xbc,0x30,0x06,0x42,0xf8,0x66,0xab]
        XCTAssertEqual(Array(block.prefix(16)), structureID)
        // CPL id at offset 36.
        let cplBytes = Array(block[36..<52])
        let expectedCPL = uuidBytes(cplID)
        XCTAssertEqual(cplBytes, expectedCPL, "CPL id in block")
        // Key type at offset 52 ("MDIK").
        let ktBytes = Array(block[52..<56])
        XCTAssertEqual(ktBytes, Array("MDIK".utf8))
        // The AES key is the last 16 bytes.
        let keyBytes = Array(block.suffix(16))
        XCTAssertEqual(keyBytes, hexBytes(keyHex0), "recovered content key must match")

        // The two-reference detached signature must verify with xmlsec1 — this
        // proves our by-id subtree exclusive-c14n matches a reference impl.
        if let xmlsec = ["/opt/homebrew/bin/xmlsec1", "/usr/local/bin/xmlsec1"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            let v = Process()
            v.executableURL = URL(fileURLWithPath: xmlsec)
            v.arguments = ["--verify", "--insecure",
                           "--id-attr:Id", "AuthenticatedPublic",
                           "--id-attr:Id", "AuthenticatedPrivate",
                           kdmURL.path]
            let vo = Pipe(); v.standardOutput = vo; v.standardError = vo
            try v.run(); v.waitUntilExit()
            let vtext = String(data: vo.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTAssertEqual(v.terminationStatus, 0, "xmlsec1 KDM verify failed: \(vtext)")
            XCTAssertTrue(vtext.contains("OK"), vtext)
        }
    }

    /// Keys spanning two CPLs must yield TWO KDMs, each naming only its CPL.
    /// The formulation regression. Putting the RECIPIENT's thumbprint in the
    /// DeviceList is ISDCF Doc 5 "Transitional 1": deprecated, Interop-only,
    /// and "WILL NOT WORK on most DCI-compliant systems" — and because a
    /// DeviceList check failure rejects playback in ALL cases (Doc 5 §3.1), it
    /// fails at the booth rather than at export. What must ship is "Modified
    /// Transitional 1": the DCI assume-trust constant, base64(SHA-1("")).
    /// Addressing stays in Recipient, where it belongs.
    func testTheDeviceListIsModifiedTransitional1NotTheRecipientThumbprint() throws {
        let signer = try generateChain(into: dir)
        let recipient = try generateChain(into: recipDir)

        let cplID = UUID()
        let bundle = DCPKeyBundle(
            packageName: "TEST_FTR_TDL",
            contentTitle: "DeviceList formulation",
            createdISO8601: "2026-09-01T00:00:00Z",
            keys: [DCPKeyBundle.Key(keyType: "MDIK", keyID: UUID(),
                                    keyHex: "00112233445566778899aabbccddeeff",
                                    cplID: cplID, assetID: UUID())])
        let before = Date(timeIntervalSince1970: 1_800_000_000)
        let written = try DCPKDMGenerator.generate(
            bundle: bundle,
            recipientCertificate: recipient.leafCert,
            notBefore: before, notAfter: before.addingTimeInterval(86_400 * 30),
            signer: signer, intoDirectory: dir)
        let xml = try String(contentsOf: written[0], encoding: .utf8)

        XCTAssertTrue(xml.contains("<CertificateThumbprint>2jmj7l5rSw0yVb/vlWAYkK/YBwk=</CertificateThumbprint>"),
                      "DeviceList must carry the DCI assume-trust thumbprint")
        XCTAssertTrue(xml.contains("Assume Trust TDL"))

        // The recipient's own thumbprint must appear nowhere in the DeviceList.
        let recipDER = try DCPSigner.der(fromCertificatePEM:
            XCTUnwrap(DCPSigner.firstCertificatePEM(in:
                try String(contentsOf: recipient.leafCert, encoding: .utf8))))
        let recipThumb = Data(Insecure.SHA1.hash(data: recipDER)).base64EncodedString()
        XCTAssertFalse(xml.contains("<CertificateThumbprint>\(recipThumb)</CertificateThumbprint>"),
                       "Transitional 1 has come back")

        // Addressing is still present and still points at the recipient.
        XCTAssertTrue(xml.contains("<X509SubjectName>"))
        XCTAssertTrue(xml.contains("O=AlphaSub"), xml.prefix(400).description)
    }

    func testOneKDMPerCPL() throws {
        let signer = try generateChain(into: dir)
        let recipient = try generateChain(into: recipDir)
        let cplA = UUID(), cplB = UUID()
        let bundle = DCPKeyBundle(
            packageName: "TwoCPL", contentTitle: "Two CPLs",
            createdISO8601: "2026-07-26T00:00:00Z",
            keys: [
                DCPKeyBundle.Key(keyType: "MDIK", keyID: UUID(), keyHex: "00112233445566778899aabbccddeeff",
                                 cplID: cplA, assetID: UUID()),
                DCPKeyBundle.Key(keyType: "MDAK", keyID: UUID(), keyHex: "0f1e2d3c4b5a69788796a5b4c3d2e1f0",
                                 cplID: cplB, assetID: UUID()),
            ])
        let before = Date(timeIntervalSince1970: 1_800_000_000)
        let after = before.addingTimeInterval(86_400 * 30)
        let written = try DCPKDMGenerator.generate(
            bundle: bundle, recipientCertificate: recipient.leafCert,
            notBefore: before, notAfter: after, signer: signer, intoDirectory: dir)
        XCTAssertEqual(written.count, 2, "one KDM per CPL")
        // Each KDM names exactly its own CPL and carries one EncryptedKey.
        let texts = try written.map { try String(contentsOf: $0, encoding: .utf8) }
        XCTAssertTrue(texts.contains { $0.contains(cplA.uuidString.lowercased()) })
        XCTAssertTrue(texts.contains { $0.contains(cplB.uuidString.lowercased()) })
        for t in texts {
            XCTAssertEqual(t.components(separatedBy: "<enc:EncryptedKey>").count - 1, 1)
        }
    }

    private func uuidBytes(_ u: UUID) -> [UInt8] {
        let t = u.uuid
        return [t.0,t.1,t.2,t.3,t.4,t.5,t.6,t.7,t.8,t.9,t.10,t.11,t.12,t.13,t.14,t.15]
    }
    private func hexBytes(_ hex: String) -> [UInt8] {
        var out: [UInt8] = []
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            out.append(UInt8(hex[idx..<next], radix: 16)!)
            idx = next
        }
        return out
    }
}


extension DCPKDMTests {
    func testParseEasyDCPDigest() throws {
        // A real easyDCP digest of an encrypted feature (private fixture).
        let f = PrivateFixtures.fixture("easydcp-encrypted-feature.dcpdig").path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: f))
        let bundle = try DCPKeyBundle.fromDCPDig(data: Data(contentsOf: URL(fileURLWithPath: f)), fallbackName: "EncryptedFeature")
        XCTAssertGreaterThanOrEqual(bundle.keys.count, 2)
        let types = Set(bundle.keys.map(\.keyType))
        XCTAssertTrue(types.contains("MDIK") && types.contains("MDAK"))
        // all keys share the one composition; hex is 32 chars; urn-prefixed ids
        for k in bundle.keys {
            XCTAssertEqual(k.keyHex.count, 32)
            XCTAssertTrue(k.cplID.hasPrefix("urn:uuid:"))
            XCTAssertTrue(k.keyID.hasPrefix("urn:uuid:"))
        }
        // loadAny picks the XML parser by content
        let viaAny = try DCPKeyBundle.loadAny(from: URL(fileURLWithPath: f))
        XCTAssertEqual(viaAny.keys.count, bundle.keys.count)
    }
}

extension DCPKDMTests {
    /// Whether the deep inspection ran is said in the app and on the page —
    /// it is why one run counts fewer checks than another. The page's own
    /// tests are in DCPValidatorReportTests.
    func testQCReportDeepAnalysisLabel() {
        let ran = DCPValidator.Report(packageName: "X", deepAnalysisRan: true)
        let skipped = DCPValidator.Report(packageName: "X", deepAnalysisRan: false)
        XCTAssertTrue(ran.deepAnalysisLabel.contains("ran"))
        XCTAssertTrue(skipped.deepAnalysisLabel.contains("skipped"))
        XCTAssertTrue(ran.htmlReport(application: "AlphaDCP")
            .contains("<dt>Deep analysis</dt><dd>Yes</dd>"))
        XCTAssertTrue(skipped.htmlReport(application: "AlphaDCP")
            .contains("<dt>Deep analysis</dt><dd>No</dd>"))
    }
}
