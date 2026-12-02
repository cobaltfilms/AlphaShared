import XCTest
import AlphaSubCore
import ASDCPBridge
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// Round-trip and failure-mode tests for `DCPKDMParser` — the inverse of
/// `DCPKDMGenerator`. Every KDM here is generated against a real chain, then
/// parsed back; the strongest check available without a vendor-issued KDM.
final class DCPKDMParserTests: XCTestCase {

    private var dir: URL!
    private var otherDir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-kdm-parse-\(UUID().uuidString)")
        otherDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-kdm-other-\(UUID().uuidString)")
        for d in [dir!, otherDir!] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
    }
    override func tearDown() {
        for d in [dir, otherDir] { if let d { try? FileManager.default.removeItem(at: d) } }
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

    private let cplID = UUID()
    private let keyID0 = UUID()
    private let keyID1 = UUID()
    private let keyHex0 = "00112233445566778899aabbccddeeff"
    private let keyHex1 = "ffeeddccbbaa99887766554433221100"

    private func makeBundle() -> DCPKeyBundle {
        DCPKeyBundle(
            packageName: "PARSE_FTR_KDM",
            contentTitle: "KDM Parse Round Trip",
            createdISO8601: "2026-08-09T00:00:00Z",
            keys: [
                DCPKeyBundle.Key(keyType: "MDIK", keyID: keyID0, keyHex: keyHex0,
                                 cplID: cplID, assetID: UUID()),
                DCPKeyBundle.Key(keyType: "MDAK", keyID: keyID1, keyHex: keyHex1,
                                 cplID: cplID, assetID: UUID()),
            ])
    }

    /// Issues a KDM from `signer` to `recipientCert`, valid over [before, after].
    private func issueKDM(signer: DCPSigner, recipientCert: URL,
                          before: Date, after: Date) throws -> URL {
        let written = try DCPKDMGenerator.generate(
            bundle: makeBundle(),
            recipientCertificate: recipientCert,
            notBefore: before, notAfter: after,
            signer: signer, intoDirectory: dir)
        XCTAssertEqual(written.count, 1)
        return written[0]
    }

    // MARK: Round trip

    /// generate → parse must recover every key, keyed by its KeyId, plus the
    /// CPL and title — and the resulting bundle must answer the exact lookup
    /// the package reader performs.
    func testRoundTripRecoversKeys() throws {
        let us = try generateChain(into: dir)
        let now = Date()
        let kdmURL = try issueKDM(signer: us, recipientCert: us.leafCert,
                                  before: now.addingTimeInterval(-86_400),
                                  after: now.addingTimeInterval(86_400 * 30))

        let parsed = try DCPKDMParser.parse(url: kdmURL, signer: us, now: now)

        XCTAssertEqual(parsed.keyCount, 2)
        XCTAssertEqual(parsed.cplID, cplID)
        XCTAssertEqual(parsed.contentTitle, "KDM Parse Round Trip")
        XCTAssertEqual(parsed.bundle.aesKey(forKeyID: keyID0.uuidString), hexData(keyHex0))
        XCTAssertEqual(parsed.bundle.aesKey(forKeyID: keyID1.uuidString), hexData(keyHex1))
        // Key types survive the block (picture MDAK→sound).
        let types = Set(parsed.bundle.keys.map(\.keyType))
        XCTAssertEqual(types, ["MDIK", "MDAK"])
        // The recovered bundle passes the reader's resolution shape: every
        // key carries the KDM's CPL id.
        for key in parsed.bundle.keys {
            XCTAssertEqual(key.cplID, "urn:uuid:\(cplID.uuidString.lowercased())")
        }
    }

    // MARK: Reading the recipient out of a subject name

    /// A dnQualifier is base64, and RFC 2253 escapes `+` — so about half of all
    /// keys reach us as `dnQualifier=aa\\+bb=`. Reading that without unescaping
    /// matched for the other half, which looked like flakiness rather than a
    /// bug. Pinned with a fixed string so no key has to be lucky.
    func testTheRecipientDnQualifierIsUnescapedPerRFC2253() {
        let escaped = #"dnQualifier=6Ug8jLHPDw\+O3hCNmZ3nO\+z\+uW0=,CN=CS.AlphaSub.SMPTE.LEAF,OU=AlphaSub.LEAF,O=AlphaSub"#
        XCTAssertEqual(DCPKDMParser.dnQualifier(inSubjectName: escaped),
                       "6Ug8jLHPDw+O3hCNmZ3nO+z+uW0=")

        // Unescaped input is left exactly as it is.
        XCTAssertEqual(
            DCPKDMParser.dnQualifier(inSubjectName: "dnQualifier=abc123=,CN=X"),
            "abc123=")

        // An escaped comma belongs to the value, not to the next component.
        XCTAssertEqual(
            DCPKDMParser.dnQualifier(inSubjectName: #"CN=A\,B,dnQualifier=zz="#),
            "zz=")

        XCTAssertNil(DCPKDMParser.dnQualifier(inSubjectName: "CN=No qualifier here"))
    }

    // MARK: Addressed to someone else

    /// A KDM wrapped to ANOTHER certificate must be rejected by thumbprint —
    /// with the wrong-recipient error, not a decryption failure.
    func testWrongRecipientIsNamed() throws {
        let us = try generateChain(into: dir)
        let other = try generateChain(into: otherDir)
        let now = Date()
        let kdmURL = try issueKDM(signer: us, recipientCert: other.leafCert,
                                  before: now.addingTimeInterval(-86_400),
                                  after: now.addingTimeInterval(86_400))

        XCTAssertThrowsError(try DCPKDMParser.parse(url: kdmURL, signer: us, now: now)) { error in
            guard case DCPKDMParser.KDMError.wrongRecipient = error else {
                return XCTFail("expected wrongRecipient, got \(error)")
            }
        }
    }

    // MARK: Validity window

    func testExpiredKDMIsNamed() throws {
        let us = try generateChain(into: dir)
        let kdmURL = try issueKDM(signer: us, recipientCert: us.leafCert,
                                  before: Date(timeIntervalSince1970: 1_577_836_800),   // 2020-01-01
                                  after: Date(timeIntervalSince1970: 1_609_459_200))    // 2021-01-01
        XCTAssertThrowsError(try DCPKDMParser.parse(url: kdmURL, signer: us)) { error in
            guard case DCPKDMParser.KDMError.expired = error else {
                return XCTFail("expected expired, got \(error)")
            }
        }
    }

    func testNotYetValidKDMIsNamed() throws {
        let us = try generateChain(into: dir)
        let kdmURL = try issueKDM(signer: us, recipientCert: us.leafCert,
                                  before: Date(timeIntervalSince1970: 2_000_000_000),   // 2033
                                  after: Date(timeIntervalSince1970: 2_100_000_000))
        XCTAssertThrowsError(try DCPKDMParser.parse(url: kdmURL, signer: us)) { error in
            guard case DCPKDMParser.KDMError.notYetValid = error else {
                return XCTFail("expected notYetValid, got \(error)")
            }
        }
    }

    // MARK: Malformed input

    func testNonKDMIsRejected() throws {
        let us = try generateChain(into: dir)
        let notKDM = dir.appendingPathComponent("not-a-kdm.xml")
        try Data("<CompositionPlaylist xmlns=\"http://www.smpte-ra.org/schemas/429-7/2006/CPL\"><Id>urn:uuid:\(UUID().uuidString)</Id></CompositionPlaylist>".utf8)
            .write(to: notKDM)
        XCTAssertThrowsError(try DCPKDMParser.parse(url: notKDM, signer: us)) { error in
            guard case DCPKDMParser.KDMError.notAKDM = error else {
                return XCTFail("expected notAKDM, got \(error)")
            }
        }
    }

    /// A tampered CipherValue must be refused — never yield a silently wrong
    /// key. The AuthenticatedPrivate digest catches it now, before any
    /// decryption is attempted (it used to surface as an OAEP failure).
    func testTamperedCipherValueFails() throws {
        let us = try generateChain(into: dir)
        let now = Date()
        let kdmURL = try issueKDM(signer: us, recipientCert: us.leafCert,
                                  before: now.addingTimeInterval(-86_400),
                                  after: now.addingTimeInterval(86_400))
        var xml = try String(contentsOf: kdmURL, encoding: .utf8)
        // Flip the first character of the first CipherValue (A→B): the RSA
        // ciphertext changes, so OAEP's integrity check must reject it.
        guard let range = xml.range(of: "<enc:CipherValue>") else {
            return XCTFail("no CipherValue in generated KDM")
        }
        let idx = range.upperBound
        let old = xml[idx]
        let replacement: Character = old == "A" ? "B" : "A"
        xml.replaceSubrange(idx...idx, with: String(replacement))
        let tampered = dir.appendingPathComponent("tampered.xml")
        try Data(xml.utf8).write(to: tampered)

        XCTAssertThrowsError(try DCPKDMParser.parse(url: tampered, signer: us, now: now)) { error in
            guard case DCPKDMParser.KDMError.signatureInvalid(let why) = error else {
                return XCTFail("expected signatureInvalid, got \(error)")
            }
            XCTAssertTrue(why.contains("AuthenticatedPrivate"), why)
        }
    }

    private func hexData(_ hex: String) -> Data {
        var out = Data()
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            out.append(UInt8(hex[idx..<next], radix: 16)!)
            idx = next
        }
        return out
    }
}
