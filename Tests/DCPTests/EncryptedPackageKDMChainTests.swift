import XCTest
import AlphaSubCore
import AlphaSubFormats
import ASDCPBridge
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// The whole encrypted chain, unattended: write a real encrypted package,
/// issue a KDM from the keys the WRITER produced, parse it back, and unlock
/// the package with what came out.
///
/// Everything else in this area tests one hop. `DCPKDMParserTests` round-trips
/// a KDM, but from a bundle built by hand in the test — so it can pass while
/// the writer encrypts with keys that never reach the KDM. `DCPKDMTests`
/// checks the ETM's shape. The one test that ran the full chain,
/// `RegenEncryptedDCPTests`, is an env-var-gated developer tool that writes to
/// a hardcoded Desktop path, regenerates the app's signer chain, and needs a
/// 15 GB source OV — so in practice this seam was never exercised.
///
/// A subtitle-only OV makes it cheap: the encrypt-requires-rewrap rule only
/// applies when there IS a source composition (`DCPPackageWriter` §write), so
/// a package with no picture or sound encrypts with nothing to rewrap and
/// takes milliseconds.
final class EncryptedPackageKDMChainTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-enc-chain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // The writer's durable key copy goes to a keystore inside the temp
        // folder, never the operator's Application Support.
        DCPKeyBundle.keystoreDirectoryOverride = dir.appendingPathComponent("DCPKeys")
        registerAllFormats()
    }

    /// The package name is unique per run so a stale keystore entry from an
    /// earlier run can never satisfy a later one.
    private lazy var packageName =
        "EncChain_TST_S_FR-XX_INT_20_2K_ALS_20260813_ALS_SMPTE_OV_\(UUID().uuidString.prefix(8))"

    /// `DCPKeyBundle.write(besides:)` writes the sibling file AND a durable
    /// copy into the app's keystore. That second copy lives in the operator's
    /// Application Support, outside the temp dir — so it has to be swept up
    /// explicitly or every run of this test leaves a key file on their machine.
    private var keystoreCopies: [URL] {
        DCPKeyBundle.storedFiles(forPackage: packageName)
    }

    override func tearDown() {
        for url in keystoreCopies { try? FileManager.default.removeItem(at: url) }
        DCPKeyBundle.keystoreDirectoryOverride = nil
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    /// A signer chain in its own folder — never `DCPSigner.regenerate()`,
    /// which would replace the operator's stored chain and change the signer
    /// identity of every package they make afterwards.
    private func generateChain(into d: URL) throws -> DCPSigner {
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var err = [CChar](repeating: 0, count: 512)
        let status = d.path.withCString { dc in "AlphaSub".withCString { o in
            asdcpb_generate_signer_chain(dc, o, &err, 512) } }
        XCTAssertEqual(status, 0, String(cString: err))
        return DCPSigner(rootCert: d.appendingPathComponent("root.pem"),
                         interCert: d.appendingPathComponent("intermediate.pem"),
                         leafCert: d.appendingPathComponent("leaf.pem"),
                         leafKey: d.appendingPathComponent("leaf.key"))
    }

    private static func hexData(_ hex: String) -> Data {
        var out = Data()
        var i = hex.startIndex
        while let next = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex) {
            out.append(UInt8(hex[i..<next], radix: 16) ?? 0)
            i = next
        }
        return out
    }

    private func subtitleTrack() -> Track {
        var t = Track(name: "FR", language: LanguageCode("fr"))
        t.frameRate = .fps24
        t.subtitles = [
            Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(4, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Une mer tranquille")]),
        ]
        return t
    }

    private func writeEncryptedPackage(signer: DCPSigner)
        throws -> DCPPackageWriter.Result {
        let request = DCPPackageWriter.Request(
            packageName: packageName,
            contentKind: "test", standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "EncChain_FR",
                reels: [DCPPackageWriter.ReelSubtitles(track: subtitleTrack())])],
            frameRate: .fps24,
            metadata: DCPPackageWriter.CompositionMetadata(
                fullContentTitle: "EncChain",
                mainSoundConfig: "51/L,R,C,LFE,Ls,Rs",
                pictureWidth: 2048, pictureHeight: 858),
            signer: signer,
            encrypt: true)
        return try DCPPackageWriter.write(request, into: dir)
    }

    // MARK: The chain

    /// Write encrypted → issue a KDM from the writer's own keys → parse it
    /// back → the recovered key unlocks the package.
    ///
    /// The last hop is the one that matters: `DCPPackageReader` resolves the
    /// KeyIds the CPL declares against the bundle it is handed, so if the
    /// writer's key ids and the KDM's disagree, the read throws `.encrypted`.
    func testEncryptedPackageIsUnlockedByItsOwnKDM() throws {
        let signer = try generateChain(into: dir.appendingPathComponent("chain"))
        let result = try writeEncryptedPackage(signer: signer)

        // The writer persisted its keys beside the package. Without this file
        // the DCP is unrecoverable, so its absence is a hard failure.
        let keysURL = try XCTUnwrap(
            try FileManager.default
                .contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasSuffix(".dcpdig") },
            "the writer must persist a .dcpdig beside an encrypted package")
        let written = try DCPKeyBundle.loadAny(from: keysURL)
        XCTAssertFalse(written.keys.isEmpty)
        // Subtitles are MDSK — a wrong key type reaches the projector as a
        // KDM the server will not accept.
        XCTAssertEqual(Set(written.keys.map(\.keyType)), ["MDSK"])

        // Issue to ourselves: the leaf cert doubles as the recipient, which is
        // what `DCPKDMParserTests` does and is the only recipient we can also
        // decrypt as.
        let now = Date()
        let kdmDir = dir.appendingPathComponent("kdm")
        try FileManager.default.createDirectory(at: kdmDir, withIntermediateDirectories: true)
        let kdms = try DCPKDMGenerator.generate(
            bundle: written, recipientCertificate: signer.leafCert,
            notBefore: now.addingTimeInterval(-3600),
            notAfter: now.addingTimeInterval(86_400 * 30),
            signer: signer, intoDirectory: kdmDir)
        XCTAssertEqual(kdms.count, 1, "one KDM per CPL")

        let parsed = try DCPKDMParser.parse(url: kdms[0], signer: signer, now: now)
        XCTAssertEqual(parsed.keyCount, written.keys.count)

        // Every key the writer used comes back byte-identical, under the same
        // KeyId. This is the join the other tests never make.
        for key in written.keys {
            XCTAssertEqual(parsed.bundle.aesKey(forKeyID: key.keyID),
                           Self.hexData(key.keyHex),
                           "key \(key.keyID) did not survive the KDM")
        }

        // And the package actually opens with it.
        let reread = try DCPPackageReader.read(packageURL: result.packageURL,
                                               keyBundle: parsed.bundle)
        XCTAssertFalse(reread.compositions.isEmpty)
    }

    /// The CPL must declare KeyId AND Hash for every encrypted asset. easyDCP
    /// rejects an encrypted asset with no Hash, and a KeyId is what a server
    /// matches its KDM against.
    func testEncryptedCPLDeclaresKeyIdAndHash() throws {
        let signer = try generateChain(into: dir.appendingPathComponent("chain"))
        let result = try writeEncryptedPackage(signer: signer)

        let files = try FileManager.default
            .contentsOfDirectory(atPath: result.packageURL.path)
        let cplName = try XCTUnwrap(files.first { $0.hasSuffix("_CPL.xml") })
        let cpl = try String(
            contentsOf: result.packageURL.appendingPathComponent(cplName),
            encoding: .utf8)

        XCTAssertTrue(cpl.contains("<MainSubtitle>"), cplName)
        XCTAssertTrue(cpl.contains("<KeyId>"), "encrypted asset needs a KeyId")
        XCTAssertTrue(cpl.contains("<Hash>"), "encrypted asset needs a Hash")
    }

    /// Without the keys the package must refuse to open rather than yield
    /// garbage — the failure a projectionist sees when the KDM has not landed.
    func testEncryptedPackageWithoutKeysRefusesToOpen() throws {
        let signer = try generateChain(into: dir.appendingPathComponent("chain"))
        let result = try writeEncryptedPackage(signer: signer)

        // Both failsafes must go. The reader resolves keys from a sibling
        // .dcpdig *and* from the app keystore, and the writer populated
        // both — losing only one of them is not "keys lost".
        for url in try FileManager.default
            .contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        where url.lastPathComponent.hasSuffix(".dcpdig") {
            try FileManager.default.removeItem(at: url)
        }
        XCTAssertEqual(keystoreCopies.count, 1)
        for url in keystoreCopies { try FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(try DCPPackageReader.read(packageURL: result.packageURL)) { error in
            guard case DCPPackageReader.ReadError.encrypted = error else {
                return XCTFail("expected .encrypted, got \(error)")
            }
        }
    }
}
