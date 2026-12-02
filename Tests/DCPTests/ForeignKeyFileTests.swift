import XCTest
import CommonCrypto
import AlphaSubCore
import AlphaSubFormats
import AlphaSubDCPPlayback
import ASDCPBridge
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// A foreign key file or KDM must not shadow a title's genuine content key
/// (security review 2026-12-02, M-1).
///
/// The KeyId, CPL id and package name of a title are public — they are in
/// its CPL — so anyone could hand an operator a key file naming them. One
/// with a trailing space on the KeyId was merged into the genuine keystore
/// file ahead of the real key; one with markup in `keyHex` broke that file or
/// injected an entry; an honest disagreement was settled by directory order;
/// and the same fields reached KDMs the operator signs. (The incoming KDM's
/// signature, never checked either, is `KDMSignatureTests`.) Everything here
/// is synthetic: keys, ids, packages and certificate chains are made by the
/// tests, in temp folders.
final class ForeignKeyFileTests: XCTestCase {

    private var dir: URL!
    private var store: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("foreign-keys-\(UUID().uuidString)")
        store = dir.appendingPathComponent("DCPKeys")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        DCPKeyBundle.keystoreDirectoryOverride = store
        registerAllFormats()
    }

    override func tearDown() {
        DCPKeyBundle.keystoreDirectoryOverride = nil
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    // MARK: Helpers

    private let packageName = "ExampleFilm_FTR-1_F_EN-XX_OV"
    private let genuineHex = "00112233445566778899aabbccddeeff"
    private let foreignHex = "ffffffffffffffffffffffffffffffff"

    private func urn(_ id: UUID) -> String { "urn:uuid:\(id.uuidString.lowercased())" }

    private static func randomHex() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    private static func hexData(_ hex: String) -> Data {
        var out = Data()
        var i = hex.startIndex
        while let next = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex), i < hex.endIndex {
            out.append(UInt8(hex[i..<next], radix: 16) ?? 0)
            i = next
        }
        return out
    }

    /// A `.keys.json` as someone else might write it, fields verbatim.
    private func foreignJSON(keyID: String, keyHex: String, cplID: String,
                             keyType: String = "MDIK", assetID: String? = nil,
                             name: String = "received.keys.json") throws -> URL {
        let key: [String: String] = [
            "keyType": keyType, "keyID": keyID, "keyHex": keyHex,
            "cplID": cplID, "assetID": assetID ?? urn(UUID()),
        ]
        let object: [String: Any] = [
            "formatVersion": 1, "packageName": packageName, "contentTitle": "ExampleFilm",
            "createdISO8601": "", "keys": [key],
        ]
        let url = dir.appendingPathComponent(name)
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        return url
    }

    private func refusal(_ body: () throws -> Any) -> DCPKeyBundle.EntryProblem? {
        do {
            _ = try body()
            return nil
        } catch DCPKeyBundle.DigestError.invalidEntry(_, let problem) {
            return problem
        } catch {
            XCTFail("expected invalidEntry, got \(error)")
            return nil
        }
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

    /// An encrypted subtitle-only package (no picture or sound to rewrap, so
    /// it takes milliseconds) and the key file the writer left beside it.
    private func writeEncryptedPackage() throws -> (package: URL, genuine: DCPKeyBundle) {
        let signer = try generateChain(into: dir.appendingPathComponent("chain"))
        var track = Track(name: "EN", language: LanguageCode("en"))
        track.frameRate = .fps24
        track.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                                    endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                                    textBlocks: [TextBlock(plainText: "A quiet sea")])]
        let out = dir.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let request = DCPPackageWriter.Request(
            packageName: packageName, contentKind: "test", standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "ExampleFilm_EN",
                reels: [DCPPackageWriter.ReelSubtitles(track: track)])],
            frameRate: .fps24,
            metadata: DCPPackageWriter.CompositionMetadata(
                fullContentTitle: "ExampleFilm", mainSoundConfig: "51/L,R,C,LFE,Ls,Rs",
                pictureWidth: 2048, pictureHeight: 858),
            signer: signer, encrypt: true)
        let result = try DCPPackageWriter.write(request, into: out)
        let digest = try XCTUnwrap(try FileManager.default
            .contentsOfDirectory(at: out, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "dcpdig" })
        return (result.packageURL, try DCPKeyBundle.loadAny(from: digest))
    }

    /// `bundle` with every key replaced by another value under the same ids.
    private func contradicting(_ bundle: DCPKeyBundle) -> DCPKeyBundle {
        var other = bundle
        other.keys = bundle.keys.map { var k = $0; k.keyHex = Self.randomHex(); return k }
        return other
    }

    // MARK: 1. Validation on load

    /// Attack B of the review: the genuine KeyId plus a trailing space. It
    /// was a different key to the conflict test and the same key to every
    /// reader, so it was merged into the genuine file AHEAD of the real key.
    /// Now it is the same KeyId: a conflict, stored aside, never merged.
    func testATrailingSpaceNoLongerHidesAConflict() throws {
        let cpl = UUID(), kid = UUID()
        let genuine = DCPKeyBundle(packageName: packageName, contentTitle: "ExampleFilm", createdISO8601: "",
                                   keys: [.init(keyID: kid, keyHex: genuineHex, cplID: cpl, assetID: UUID())])
        let genuineFile = try genuine.saveToKeystore()

        for spelling in [urn(kid) + " ", "URN:UUID:" + kid.uuidString.uppercased(), "\n" + urn(kid) + "\t"] {
            let foreign = try DCPKeyBundle.loadAny(from: foreignJSON(keyID: spelling, keyHex: foreignHex,
                                                                     cplID: urn(cpl)))
            XCTAssertEqual(foreign.keys[0].keyID, urn(kid), "ids are stored in one spelling")
            XCTAssertEqual(genuine.conflictingKeyIDs(with: foreign), [kid])
            XCTAssertEqual(foreign.conflictsWithKeystore(), [kid], "the caller can warn before storing")
            let stored = try foreign.saveToKeystore()
            XCTAssertNotEqual(stored, genuineFile, "a contradicting file is never merged into the genuine one")
        }
        let reread = try DCPKeyBundle.loadAny(from: genuineFile)
        XCTAssertEqual(reread.keys.map(\.keyHex), [genuineHex])
        XCTAssertEqual(DCPKeyBundle.keystoreConflicts(), [kid])
    }

    /// Attacks D and E: markup in `keyHex` — breaking the merged file, or
    /// injecting a second entry for the victim's KeyId. Refused on load, in
    /// either file format, and nothing reaches the keystore.
    func testMarkupInTheKeyIsRefused() throws {
        let cpl = UUID(), victim = UUID()
        let injected = "00000000000000000000000000000000</Key></MainPicture></Reel><Reel>"
            + "<Id>\(urn(UUID()))</Id><MainPicture><Id>\(urn(UUID()))</Id>"
            + "<KeyId>\(urn(victim))</KeyId><Key>eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
        for hex in ["</Key><oops", injected, genuineHex + "0", "0x" + genuineHex, String(repeating: "g", count: 32)] {
            let file = try foreignJSON(keyID: urn(UUID()), keyHex: hex, cplID: urn(cpl))
            XCTAssertEqual(refusal { try DCPKeyBundle.loadAny(from: file) }, .notAnAESKey, hex)
            XCTAssertEqual(refusal { try DCPKeyBundle.load(from: file) }, .notAnAESKey, hex)
        }

        // A digest whose Key decodes to 32 characters of markup.
        let markup = "&lt;/Key&gt;&lt;Key&gt;" + String(repeating: "a", count: 21)
        let digest = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCPKeyDigest xmlns="\(DCPKeyBundle.digestNamespace)"><CompositionList><Composition>
        <Id>\(urn(cpl))</Id><ReelList><Reel><Id>\(urn(UUID()))</Id><MainPicture>
        <Id>\(urn(UUID()))</Id><KeyId>\(urn(victim))</KeyId><Key>\(markup)</Key>
        </MainPicture></Reel></ReelList></Composition></CompositionList></DCPKeyDigest>
        """
        let url = dir.appendingPathComponent("received.dcpdig")
        try Data(digest.utf8).write(to: url)
        XCTAssertEqual(refusal { try DCPKeyBundle.loadAny(from: url) }, .notAnAESKey)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.path))
    }

    /// Every id is a UUID after trimming, every key type a 430-1 type, and a
    /// file may not give one KeyId two values. The first bad entry refuses
    /// the whole file; nothing is trimmed down to the entries that parsed.
    func testEveryFieldIsChecked() throws {
        let cpl = UUID()
        let cases: [(URL, DCPKeyBundle.EntryProblem)] = [
            (try foreignJSON(keyID: urn(UUID()) + "x", keyHex: genuineHex, cplID: urn(cpl), name: "a.keys.json"),
             .notAUUID(field: "KeyId")),
            (try foreignJSON(keyID: urn(UUID()) + "</KeyId><X/>", keyHex: genuineHex, cplID: urn(cpl), name: "b.keys.json"),
             .notAUUID(field: "KeyId")),
            (try foreignJSON(keyID: urn(UUID()), keyHex: genuineHex, cplID: "not-a-cpl", name: "c.keys.json"),
             .notAUUID(field: "CPL id")),
            (try foreignJSON(keyID: urn(UUID()), keyHex: genuineHex, cplID: urn(cpl), assetID: "", name: "d.keys.json"),
             .notAUUID(field: "asset id")),
            (try foreignJSON(keyID: urn(UUID()), keyHex: genuineHex, cplID: urn(cpl), keyType: "MDIK</KeyType>",
                             name: "e.keys.json"),
             .unknownKeyType("MDIK</KeyType>")),
        ]
        for (url, expected) in cases {
            XCTAssertEqual(refusal { try DCPKeyBundle.loadAny(from: url) }, expected, url.lastPathComponent)
        }

        let kid = UUID()
        let twice = DCPKeyBundle(packageName: packageName, contentTitle: "", createdISO8601: "", keys: [
            .init(keyID: kid, keyHex: genuineHex, cplID: cpl, assetID: UUID()),
            .init(keyID: kid, keyHex: foreignHex, cplID: cpl, assetID: UUID()),
        ])
        XCTAssertEqual(refusal { try twice.validated() }, .twoValues(keyID: kid))
        // The same key under two compositions (an OV and its VF) is fine.
        var shared = twice
        shared.keys[1].keyHex = genuineHex
        shared.keys[1].cplID = urn(UUID())
        XCTAssertNoThrow(try shared.validated())
        // Every type this package or a KDM uses is accepted.
        for type in ["MDIK", "MDAK", "MDSK", "MDEK", "FMIK", "FMAK"] {
            let ok = DCPKeyBundle(packageName: "x", contentTitle: "", createdISO8601: "",
                                  keys: [.init(keyType: type, keyID: UUID(), keyHex: genuineHex,
                                               cplID: cpl, assetID: UUID())])
            XCTAssertNoThrow(try ok.validated(), type)
        }
    }

    /// A file the stricter reader now refuses — here one already poisoned
    /// the old way, the genuine key and a foreign one under one KeyId — must
    /// not vanish from the store list: it is listed as refused, with the
    /// reason, its keys are never used, and it can be deleted. A readable
    /// file another one contradicts is flagged.
    func testRefusedStoreFilesAreListedAndCanBeDeleted() throws {
        let cpl = UUID(), kid = UUID()
        let genuine = DCPKeyBundle(packageName: packageName, contentTitle: "ExampleFilm", createdISO8601: "",
                                   keys: [.init(keyID: kid, keyHex: genuineHex, cplID: cpl, assetID: UUID())])
        let genuineFile = try genuine.saveToKeystore()
        var foreign = genuine
        foreign.keys[0].keyHex = Self.randomHex()
        let foreignFile = try foreign.saveToKeystore()

        func asset(_ hex: String) -> String {
            "<Reel><Id>\(urn(UUID()))</Id><MainPicture><Id>\(urn(UUID()))</Id>"
                + "<KeyId>\(urn(kid)) </KeyId><Key>\(hex)</Key></MainPicture></Reel>"
        }
        let poisoned = store.appendingPathComponent("\(packageName)_poisoned.dcpdig")
        try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <DCPKeyDigest xmlns="\(DCPKeyBundle.digestNamespace)"><CompositionList><Composition>
        <Id>\(urn(cpl))</Id><ReelList>\(asset(foreignHex))\(asset(genuineHex))</ReelList>
        </Composition></CompositionList></DCPKeyDigest>
        """.utf8).write(to: poisoned)
        let invalid = store.appendingPathComponent("broken.keys.json")
        try FileManager.default.copyItem(
            at: try foreignJSON(keyID: urn(UUID()), keyHex: "</Key>", cplID: urn(cpl)), to: invalid)

        let listed = DCPKeyBundle.keystoreContents()
        XCTAssertEqual(Set(listed.map(\.url.lastPathComponent)),
                       Set([genuineFile, foreignFile, poisoned, invalid].map(\.lastPathComponent)))
        let byName = Dictionary(uniqueKeysWithValues: listed.map { ($0.url.lastPathComponent, $0) })
        let refusedPoisoned = try XCTUnwrap(byName[poisoned.lastPathComponent])
        XCTAssertTrue(refusedPoisoned.isRefused)
        XCTAssertNil(refusedPoisoned.bundle)
        XCTAssertEqual(refusedPoisoned.refusal,
                       DCPKeyBundle.DigestError.invalidEntry(index: 2, problem: .twoValues(keyID: kid))
                           .localizedDescription)
        XCTAssertEqual(refusedPoisoned.packageName, "\(packageName)_poisoned")
        let refusedJSON = try XCTUnwrap(byName[invalid.lastPathComponent])
        XCTAssertEqual(refusedJSON.refusal,
                       DCPKeyBundle.DigestError.invalidEntry(index: 1, problem: .notAnAESKey).localizedDescription)
        for file in [genuineFile, foreignFile] {
            let entry = try XCTUnwrap(byName[file.lastPathComponent])
            XCTAssertNil(entry.refusal)
            XCTAssertEqual(entry.conflictingKeyIDs, [kid], file.lastPathComponent)
        }

        // A refused file's keys are never used.
        XCTAssertEqual(DCPKeyBundle.allStored().count, 2)
        XCTAssertEqual(Set(DCPContentKeyResolver.candidateKeys(in: DCPKeyBundle.allStored())[kid] ?? []),
                       [Self.hexData(genuineHex), Self.hexData(foreign.keys[0].keyHex)])

        // Deleting works for refused files; nothing outside the store goes.
        try DCPKeyBundle.removeStoredFile(at: poisoned)
        try DCPKeyBundle.removeStoredFile(at: invalid)
        XCTAssertFalse(FileManager.default.fileExists(atPath: poisoned.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: invalid.path))
        XCTAssertEqual(DCPKeyBundle.keystoreContents().count, 2)
        let outside = dir.appendingPathComponent("received.keys.json")
        XCTAssertThrowsError(try DCPKeyBundle.removeStoredFile(at: outside))
        XCTAssertThrowsError(try DCPKeyBundle.removeStoredFile(
            at: store.appendingPathComponent("../received.keys.json")))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))

        // Deleting the foreign file clears the conflict flag.
        try DCPKeyBundle.removeStoredFile(at: foreignFile)
        XCTAssertEqual(DCPKeyBundle.keystoreContents().map(\.conflictingKeyIDs), [[]])
    }

    // MARK: 2. Escaping on write

    /// A bundle built in code is not validated until it is written, so the
    /// digest writer escapes every value — ids and key included — and drops
    /// characters XML cannot carry. Storing such a bundle is refused.
    func testEveryFieldIsEscapedWhenWritten() throws {
        let hostile = "</Key><Injected/>&\u{1}"
        var bundle = DCPKeyBundle(packageName: packageName, contentTitle: hostile, createdISO8601: "",
                                  keys: [.init(keyID: UUID(), keyHex: genuineHex, cplID: UUID(), assetID: UUID(),
                                               reelID: UUID(), annotationText: hostile, cplName: hostile)])
        bundle.keys[0].keyHex = hostile
        bundle.keys[0].keyID = hostile
        bundle.keys[0].cplID = hostile
        bundle.keys[0].assetID = hostile
        bundle.keys[0].reelID = hostile
        for flavour in [DCPKeyBundle.DigestFlavour.native, .easyDCPCompatible] {
            let xml = bundle.dcpDigXML(flavour: flavour)
            let doc = try UntrustedXML.document(data: Data(xml.utf8))
            XCTAssertEqual(try doc.nodes(forXPath: "//*[local-name()='Injected']").count, 0)
            XCTAssertEqual(try doc.nodes(forXPath: "//*[local-name()='Key']").count, 1)
            XCTAssertEqual(try doc.nodes(forXPath: "//*[local-name()='Key']").first?.stringValue,
                           "</key><injected/>&", "escaped, not interpreted; the control character dropped")
        }
        XCTAssertThrowsError(try bundle.saveToKeystore())
        XCTAssertThrowsError(try bundle.write(besides: dir.appendingPathComponent("pkg")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.path))
    }

    // MARK: 3. The bridge parses UUIDs to the end of the string

    /// `uuid_to_bytes` stopped after 32 hex digits and the KDM builder then
    /// wrote the caller's original string — trailing markup included — into
    /// a document signed with the operator's key.
    func testTheKDMBuilderRefusesAnythingButExactValues() throws {
        let signer = try generateChain(into: dir.appendingPathComponent("signer"))
        let cpl = urn(UUID()), kid = urn(UUID())
        func issue(cplID: String = "", keyType: String = "MDIK", keyID: String = "", keyHex: String = "",
                   before: String = "2026-01-01T00:00:00+00:00") -> (Int32, String) {
            let out = dir.appendingPathComponent("raw-\(UUID().uuidString).xml")
            var err = [CChar](repeating: 0, count: 512)
            let cplID = cplID.isEmpty ? cpl : cplID
            let keyID = keyID.isEmpty ? kid : keyID
            let keyHex = keyHex.isEmpty ? genuineHex : keyHex
            let status = keyType.withCString { kt in keyID.withCString { ki in keyHex.withCString { kh in
                var key = ASDCPBKDMKey(keyType: kt, keyIdUUID: ki, keyHex: kh)
                return asdcpb_generate_kdm(signer.leafCert.path, signer.leafKey.path, signer.leafCert.path,
                                           signer.interCert.path, signer.rootCert.path, cplID, "ExampleFilm",
                                           "", before, "2027-01-01T00:00:00+00:00", &key, 1,
                                           out.path, &err, 512)
            } } }
            return (status, String(cString: err))
        }
        XCTAssertEqual(issue().0, 0, issue().1)
        XCTAssertEqual(issue(keyID: kid.uppercased()).0, 0, "case and prefix are spelling")
        XCTAssertEqual(issue(keyID: String(kid.dropFirst(9))).0, 0)
        XCTAssertEqual(issue(keyID: String(kid.dropFirst(9)).replacingOccurrences(of: "-", with: "")).0, 0)
        for bad in [kid + "</KeyId><Injected/>", kid + " ", " " + kid, kid + "0",
                    "urn:uuid:" + String(kid.dropFirst(9)).replacingOccurrences(of: "-", with: "-") + "-",
                    String(kid.dropFirst(9).dropLast(1)) + "-0"] {
            XCTAssertNotEqual(issue(keyID: bad).0, 0, bad)
        }
        XCTAssertNotEqual(issue(cplID: cpl + "</CompositionPlaylistId><Injected/>").0, 0)
        XCTAssertNotEqual(issue(keyHex: genuineHex + "</Key>").0, 0)
        XCTAssertNotEqual(issue(keyHex: String(genuineHex.dropLast())).0, 0)
        XCTAssertNotEqual(issue(keyType: "MDIK</KeyType><Injected/>").0, 0)
        XCTAssertNotEqual(issue(keyType: "XXXX").0, 0)
        XCTAssertNotEqual(issue(before: "2026-01-01T00:00:00+00<0>").0, 0)
    }

    // MARK: 4. Disagreeing key files are settled by the essence

    /// The check value under the right key, not under a wrong one.
    func testTheEssenceTellsTheRightKeyFromAWrongOne() throws {
        let (package, genuine) = try writeEncryptedPackage()
        let mxf = try XCTUnwrap(try FileManager.default
            .contentsOfDirectory(at: package, includingPropertiesForKeys: nil)
            .first { $0.pathExtension.lowercased() == "mxf" })
        let right = try XCTUnwrap(genuine.aesKey(forKeyID: genuine.keys[0].keyID))
        XCTAssertEqual(DCPEssenceDecryptor.keyOpens(fileAt: mxf, key: right), true)
        XCTAssertEqual(DCPEssenceDecryptor.keyOpens(fileAt: mxf, key: Self.hexData(foreignHex)), false)
        XCTAssertNil(DCPEssenceDecryptor.keyOpens(fileAt: package.appendingPathComponent("ASSETMAP.xml"),
                                                  key: right))
    }

    /// Attack A: an honest disagreement — same KeyId, another value. The
    /// package reader used to take whichever bundle came first; the foreign
    /// one is given first here, explicitly AND from the keystore, and the
    /// genuine key still wins because it is the one that opens the essence.
    func testAnHonestConflictIsSettledByTheEssence() throws {
        let (package, genuine) = try writeEncryptedPackage()
        let foreign = contradicting(genuine)
        _ = try foreign.saveToKeystore()

        let read = try DCPPackageReader.read(packageURL: package, keyBundle: foreign)
        for key in genuine.keys {
            let kid = try XCTUnwrap(DCPKeyBundle.canonicalUUID(key.keyID))
            XCTAssertEqual(read.contentKeys[kid], Self.hexData(key.keyHex))
        }
        let resolution = DCPContentKeyResolver.resolve(for: read.compositions, bundles: [foreign, genuine])
        XCTAssertEqual(resolution.settledByEssence.count, genuine.keys.count)
        XCTAssertTrue(resolution.conflicts.isEmpty)
        XCTAssertFalse(read.tracks.isEmpty, "the subtitles decrypted with the settled key")
    }

    /// With no essence to ask, a disagreement is reported, not guessed.
    func testAConflictTheEssenceCannotSettleIsReported() throws {
        let (package, genuine) = try writeEncryptedPackage()
        let foreign = contradicting(genuine)
        for url in try FileManager.default.contentsOfDirectory(at: package, includingPropertiesForKeys: nil)
        where url.pathExtension.lowercased() == "mxf" {
            try FileManager.default.removeItem(at: url)
        }
        XCTAssertThrowsError(try DCPPackageReader.read(packageURL: package, keyBundle: foreign)) { error in
            guard case DCPPackageReader.ReadError.conflictingKeys(let n, _) = error else {
                return XCTFail("expected conflictingKeys, got \(error)")
            }
            XCTAssertEqual(n, genuine.keys.count)
        }

        let kid = UUID()
        let resolution = DCPContentKeyResolver.resolve(
            needed: [kid],
            bundles: [genuine, foreign].map { bundle in
                var b = bundle
                b.keys = [.init(keyID: kid, keyHex: bundle.keys[0].keyHex, cplID: UUID(), assetID: UUID())]
                return b
            })
        XCTAssertEqual(resolution.conflicts, [kid])
        XCTAssertNil(resolution.keys[kid], "never the first one")
    }

    // MARK: 5. KDMs issued from the store

    /// Nothing a key file says can add an element to a KDM the operator
    /// signs: a hostile file is refused on load, a hostile bundle built in
    /// code is refused by the generator, and free text is escaped.
    func testAnIssuedKDMCarriesNoInjectedElement() throws {
        let signer = try generateChain(into: dir.appendingPathComponent("signer"))
        let out = dir.appendingPathComponent("kdm")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let now = Date()
        func issue(_ bundle: DCPKeyBundle) throws -> [URL] {
            try DCPKDMGenerator.generate(bundle: bundle, recipientCertificate: signer.leafCert,
                                         notBefore: now.addingTimeInterval(-3600),
                                         notAfter: now.addingTimeInterval(86_400),
                                         signer: signer, intoDirectory: out)
        }

        let file = try foreignJSON(keyID: urn(UUID()), keyHex: "</Key><Injected/>", cplID: urn(UUID()))
        XCTAssertThrowsError(try DCPKeyBundle.loadAny(from: file))

        let cpl = UUID()
        let clean = DCPKeyBundle.Key(keyID: UUID(), keyHex: genuineHex, cplID: cpl, assetID: UUID())
        for field in [\DCPKeyBundle.Key.keyType, \.keyID, \.keyHex, \.cplID] {
            var key = clean
            key[keyPath: field] += "</KeyId><Injected/>"
            let bundle = DCPKeyBundle(packageName: packageName, contentTitle: "ExampleFilm",
                                      createdISO8601: "", keys: [key])
            XCTAssertThrowsError(try issue(bundle), "\(field)")
            let batch = DCPKDMGenerator.generateBatch(
                bundle: bundle, targets: [DCPKDMTargets.Target(sourceFile: signer.leafCert, certificate: signer.leafCert)],
                notBefore: now, notAfter: now.addingTimeInterval(3600), signer: signer, intoDirectory: out)
            XCTAssertNotNil(batch.first?.failure, "\(field)")
            XCTAssertTrue(batch.first?.written.isEmpty ?? false)
        }

        let title = "ExampleFilm </ContentTitleText><Injected/> & co"
        let kdm = try XCTUnwrap(try issue(DCPKeyBundle(packageName: packageName, contentTitle: title,
                                                       createdISO8601: "", keys: [clean])).first)
        let doc = try UntrustedXML.document(contentsOf: kdm)
        XCTAssertEqual(try doc.nodes(forXPath: "//*[local-name()='Injected']").count, 0)
        XCTAssertEqual(try doc.nodes(forXPath: "//*[local-name()='TypedKeyId']").count, 1)
        let parsed = try DCPKDMParser.parse(url: kdm, signer: signer, now: now)
        XCTAssertEqual(parsed.contentTitle, title)
        XCTAssertEqual(parsed.bundle.keys.map(\.keyID), [clean.keyID])
    }

    // MARK: - Review of the fix (2026-12-02): ported regression tests

    private func removeGenuineCopies(beside package: URL) throws {
        for url in try FileManager.default.contentsOfDirectory(at: package.deletingLastPathComponent(),
                                                               includingPropertiesForKeys: nil)
        where url.pathExtension == "dcpdig" { try FileManager.default.removeItem(at: url) }
        try? FileManager.default.removeItem(at: store)
    }

    private func removeTrackFiles(of package: URL) throws {
        for url in try FileManager.default.contentsOfDirectory(at: package, includingPropertiesForKeys: nil)
        where url.pathExtension.lowercased() == "mxf" { try FileManager.default.removeItem(at: url) }
    }

    /// Every key file the store lists, as the sheet shows it — to compare
    /// before and after reading a package.
    private func storeListing() -> [String] {
        DCPKeyBundle.keystoreContents().map {
            "\($0.url.lastPathComponent)|\($0.refusal ?? "")|\($0.conflictingKeyIDs.count)|\($0.salvagedKeyCount)"
        }
    }

    /// L-1, as revised in round 2. When key files disagree and one value
    /// opens the package's track file, the read says which file's value did
    /// not — for this package, with no advice — and the store list is
    /// unchanged (it states the disagreement, never which side is right).
    func testARealDisagreementNamesTheValueThatDidNotOpenThisPackage() throws {
        let (package, genuine) = try writeEncryptedPackage()
        let foreignFile = try contradicting(genuine).saveToKeystore()
        let before = storeListing()
        let read = try DCPPackageReader.read(packageURL: package)
        XCTAssertEqual(read.keyFilesNotOpeningThisPackage.map(\.lastPathComponent), [foreignFile.lastPathComponent])
        let disagreement = try XCTUnwrap(read.keyDisagreements.first)
        XCTAssertEqual(read.keyDisagreements.count, genuine.keys.count)
        XCTAssertFalse(disagreement.opening.isEmpty)
        XCTAssertFalse(disagreement.opening.contains { $0.lastPathComponent == foreignFile.lastPathComponent })
        XCTAssertEqual(storeListing(), before)
        XCTAssertTrue(DCPKeyBundle.keystoreContents().allSatisfy { $0.conflictingKeyIDs.count == genuine.keys.count },
                      "both stored files carry the same, neutral conflict note")
    }

    /// The error a reader raises when nothing opens a package: names the
    /// package, blames no file, advises nothing.
    private func assertNothingOpens(_ package: URL, count: Int, sparing files: [URL],
                                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try DCPPackageReader.read(packageURL: package), file: file, line: line) { error in
            guard case DCPPackageReader.ReadError.keysDoNotOpenPackage(let n, let name) = error else {
                return XCTFail("expected keysDoNotOpenPackage, got \(error)", file: file, line: line)
            }
            XCTAssertEqual(n, count, file: file, line: line)
            XCTAssertTrue(name.contains(package.lastPathComponent) && name.contains("CPL urn:uuid:"), name,
                          file: file, line: line)
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("nothing was changed"), message, file: file, line: line)
            XCTAssertFalse(message.lowercased().contains("delete"), message, file: file, line: line)
            for spared in files {
                XCTAssertFalse(message.contains(spared.lastPathComponent), message, file: file, line: line)
            }
        }
    }

    /// L-1. A lone value is tested too when the essence can answer: a foreign
    /// key left after the genuine file was deleted is not used — and the
    /// file is not blamed. With no essence to ask, a lone value is used as
    /// it always was.
    func testALoneValueThatDoesNotOpenThePackageIsNotUsedAndNotBlamed() throws {
        let (package, genuine) = try writeEncryptedPackage()
        try removeGenuineCopies(beside: package)
        let foreignFile = try contradicting(genuine).saveToKeystore()
        assertNothingOpens(package, count: genuine.keys.count, sparing: [foreignFile])
        let kid = UUID()
        let lone = DCPContentKeyResolver.resolve(needed: [kid], bundles: [DCPKeyBundle(
            packageName: "x", contentTitle: "", createdISO8601: "",
            keys: [.init(keyID: kid, keyHex: foreignHex, cplID: UUID(), assetID: UUID())])])
        XCTAssertEqual(lone.keys[kid], Self.hexData(foreignHex))
        XCTAssertEqual(lone.essenceUnavailable, [kid])
    }

    /// Round 2, N-1. The package handed to the operator is not
    /// authenticated. A crafted one whose CPL reuses a title's public KeyId,
    /// with essence under another key, must not turn the app against the
    /// title's genuine key file — with or without the attacker's own key
    /// beside it — nor change how the store looks.
    func testACraftedPackageCannotTurnTheAppAgainstAGenuineKeyFile() throws {
        let (crafted, craftedKeys) = try writeEncryptedPackage()
        let attackerFile = try XCTUnwrap(try FileManager.default
            .contentsOfDirectory(at: crafted.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "dcpdig" })
        try? FileManager.default.removeItem(at: store)
        var genuine = craftedKeys                       // the same public KeyIds and CPL id…
        genuine.packageName = "GenuineMaster_FTR-1_F_EN-XX_OV"
        genuine.contentTitle = "GenuineMaster"
        genuine.keys = craftedKeys.keys.map { var k = $0; k.keyHex = genuineHex; return k }   // …the master's key
        let genuineFile = try genuine.saveToKeystore()
        let before = storeListing()

        // (a) No key shipped with it.
        let aside = dir.appendingPathComponent("aside.bin")
        try FileManager.default.moveItem(at: attackerFile, to: aside)
        assertNothingOpens(crafted, count: craftedKeys.keys.count, sparing: [genuineFile])
        XCTAssertEqual(storeListing(), before)

        // (b) The attacker's key beside it: the crafted package opens with
        // the attacker's key, the genuine file is only said not to open THIS
        // package, and the store looks exactly as before.
        try FileManager.default.moveItem(at: aside, to: attackerFile)
        let read = try DCPPackageReader.read(packageURL: crafted)
        XCTAssertEqual(read.keyFilesNotOpeningThisPackage.map(\.lastPathComponent), [genuineFile.lastPathComponent])
        XCTAssertEqual(storeListing(), before)
        XCTAssertTrue(DCPKeyBundle.keystoreContents().allSatisfy { $0.conflictingKeyIDs.isEmpty && $0.refusal == nil })
    }

    /// Round 2, N-4. No attacker: the genuine package and its keys, and one
    /// flipped bit in the encrypted check value of a track file (a bad
    /// copy). Nothing opens, no key file is blamed, nothing changes.
    func testAFlippedBitInATrackFileBlamesNoKeyFile() throws {
        let (package, genuine) = try writeEncryptedPackage()
        XCTAssertNoThrow(try DCPPackageReader.read(packageURL: package))
        let keyFiles = try FileManager.default.contentsOfDirectory(at: package.deletingLastPathComponent(),
                                                                   includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "dcpdig" } + DCPKeyBundle.keystoreContents().map(\.url)
        XCTAssertEqual(keyFiles.count, 2, "beside the package and in the store")
        let before = storeListing()
        let mxf = try XCTUnwrap(try FileManager.default.contentsOfDirectory(at: package, includingPropertiesForKeys: nil)
            .first { $0.pathExtension.lowercased() == "mxf" })
        var bytes = try Data(contentsOf: mxf)
        let head = try XCTUnwrap(DCPEssenceDecryptor.firstEncryptedTripletHead(in: mxf))
        let at = try XCTUnwrap(bytes.range(of: head.prefix(100))).lowerBound + 90
        bytes[at] ^= 0x01
        try bytes.write(to: mxf)
        assertNothingOpens(package, count: genuine.keys.count, sparing: keyFiles)
        XCTAssertEqual(storeListing(), before)
    }

    /// A one-triplet stand-in for a track file, its check value encrypted
    /// under `key`, after `leadingKLVs` fill items.
    private func fakeTrackFile(key: Data, leadingKLVs: Int = 0, name: String) throws -> URL {
        func ber4(_ n: Int) -> [UInt8] { [0x83, UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)] }
        let iv = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let plain = Data("CHUKCHUKCHUKCHUK".utf8) + Data(repeating: 0xAB, count: 16)
        var out = [UInt8](repeating: 0, count: plain.count + 16)
        var moved = 0
        let status = plain.withUnsafeBytes { d in key.withUnsafeBytes { k in iv.withUnsafeBytes { v in
            CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), 0, k.baseAddress, key.count,
                    v.baseAddress, d.baseAddress, plain.count, &out, out.count, &moved) } } }
        XCTAssertEqual(status, Int32(kCCSuccess))
        var value: [UInt8] = []
        value += ber4(16) + [UInt8](repeating: 0x11, count: 16)
        value += ber4(8) + [UInt8](repeating: 0, count: 8)
        value += ber4(16) + [UInt8](repeating: 0x22, count: 16)
        value += ber4(8) + [0, 0, 0, 0, 0, 0, 0, 16]
        let esv = [UInt8](iv) + out[0..<moved]
        value += ber4(esv.count) + esv
        var file: [UInt8] = []
        let fill: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x01, 0x01, 0x01, 0x02, 0x03, 0x01, 0x02, 0x10, 0x01, 0x00, 0x00, 0x00]
        for _ in 0..<leadingKLVs { file += fill + [0x00] }
        file += [0x06, 0x0E, 0x2B, 0x34, 0x02, 0x04, 0x01, 0x07, 0x0D, 0x01, 0x03, 0x01, 0x02, 0x7E, 0x01, 0x00]
        file += ber4(value.count) + value
        let url = dir.appendingPathComponent(name)
        try Data(file).write(to: url)
        return url
    }

    /// L-5. The scan stops after `DCPEssenceDecryptor.defaultScanLimit` KLV
    /// items, and then says it could not tell rather than guessing.
    func testTheEssenceScanLimitIsReported() throws {
        let genuine = Self.hexData(genuineHex)
        let kid = UUID()
        func bundle(_ hex: String) -> DCPKeyBundle {
            DCPKeyBundle(packageName: "x", contentTitle: "", createdISO8601: "",
                         keys: [.init(keyID: kid, keyHex: hex, cplID: UUID(), assetID: UUID())])
        }
        let near = try fakeTrackFile(key: genuine, name: "near.mxf")
        var r = DCPContentKeyResolver.resolve(needed: [kid], bundles: [bundle(foreignHex), bundle(genuineHex)],
                                              essence: [kid: [near]])
        XCTAssertEqual(r.keys[kid], genuine)
        XCTAssertEqual(r.settledByEssence, [kid])
        let far = try fakeTrackFile(key: genuine, leadingKLVs: DCPEssenceDecryptor.defaultScanLimit + 1, name: "far.mxf")
        r = DCPContentKeyResolver.resolve(needed: [kid], bundles: [bundle(foreignHex), bundle(genuineHex)],
                                          essence: [kid: [far]])
        XCTAssertNil(r.keys[kid])
        XCTAssertEqual(r.conflicts, [kid])
        XCTAssertEqual(r.essenceUnavailable, [kid])
        XCTAssertTrue(DCPPackageReader.ReadError.conflictingKeys(count: 1, files: [])
            .localizedDescription.contains("20,000"))
    }

    /// L-2. A file that contradicts nothing is still never merged into a
    /// stored one: it used to replace the genuine file's title and InterOp
    /// flag, drop its reel id and add its own key.
    func testAForeignFileIsNeverMergedIntoAStoredOne() throws {
        let cpl = UUID(), reel = UUID(), kid = UUID()
        let genuine = DCPKeyBundle(packageName: packageName, contentTitle: "ExampleFilm", createdISO8601: "",
                                   keys: [.init(keyID: kid, keyHex: genuineHex, cplID: cpl, assetID: UUID(),
                                                reelID: reel, cplName: "ExampleFilm")], isInterop: false)
        let stored = try genuine.saveToKeystore()
        let before = try String(contentsOf: stored, encoding: .utf8)
        let foreign = DCPKeyBundle(packageName: packageName, contentTitle: "Another Title", createdISO8601: "",
                                   keys: [.init(keyID: UUID(), keyHex: foreignHex, cplID: cpl, assetID: UUID(),
                                                reelID: reel, cplName: "Another Title")], isInterop: true)
        XCTAssertTrue(genuine.conflictingKeyIDs(with: foreign).isEmpty, "it contradicts nothing")
        let landed = try foreign.saveToKeystore()
        XCTAssertNotEqual(landed, stored)
        XCTAssertEqual(try String(contentsOf: stored, encoding: .utf8), before, "the genuine file is untouched")
        let back = try DCPKeyBundle.loadAny(from: stored)
        XCTAssertEqual(back.keys.count, 1)
        XCTAssertEqual(back.contentTitle, "ExampleFilm")
        XCTAssertEqual(back.isInterop, false)
        XCTAssertEqual(back.keys[0].reelID, urn(reel))
        XCTAssertEqual(try genuine.saveToKeystore(), stored, "resaving what is stored is a no-op")
    }

    /// L-3. Auxiliary-data and forensic-marking keys survive the store with
    /// their types; they used to come back as picture keys or be lost.
    func testEveryAcceptedKeyTypeSurvivesTheStore() throws {
        let cpl = UUID()
        let zero = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        let types = ["MDIK", "MDAK", "MDSK", "MDEK", "FMIK", "FMAK"]
        let keys = types.enumerated().map { i, type in
            DCPKeyBundle.Key(keyType: type, keyID: UUID(), keyHex: String(repeating: String(i + 1), count: 32),
                             cplID: cpl, assetID: zero)
        }
        let bundle = DCPKeyBundle(packageName: packageName, contentTitle: "ExampleFilm", createdISO8601: "", keys: keys)
        let url = try bundle.saveToKeystore()
        for round in 0..<2 {
            let back = try DCPKeyBundle.loadAny(from: url)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: back.keys.map { ($0.keyID, $0.keyType) }),
                           Dictionary(uniqueKeysWithValues: keys.map { ($0.keyID, $0.keyType) }), "round \(round)")
            for key in keys { XCTAssertNotNil(back.aesKey(forKeyID: key.keyID)) }
            XCTAssertEqual(try back.saveToKeystore(), url)
        }
        let easy = try DCPKeyBundle.fromDCPDig(data: Data(bundle.dcpDigXML(flavour: .easyDCPCompatible).utf8),
                                               fallbackName: "x")
        XCTAssertEqual(Set(easy.keys.map(\.keyType)), ["MDIK", "MDAK", "MDSK"],
                       "the easyDCP copy carries the types its format has")
    }

    /// A keystore digest as the writer produced it before validation: the
    /// key text written as given, so markup in it became markup.
    private func oldStyleDigest(cpl: UUID, entries: [(keyID: String, key: String)]) -> String {
        let reels = entries.map { entry in
            "<Reel><Id>\(urn(UUID()))</Id><MainSubtitle><Id>\(urn(UUID()))</Id>"
                + "<KeyId>\(entry.keyID)</KeyId><Key>\(entry.key)</Key></MainSubtitle></Reel>"
        }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCPKeyDigest xmlns="\(DCPKeyBundle.digestNamespace)"><CompositionList><Composition>
        <Id>\(urn(cpl))</Id><ReelList>\(reels)</ReelList></Composition></CompositionList></DCPKeyDigest>
        """
    }

    /// L-4. A store poisoned before the fix (attacks B, D and E of the audit)
    /// holds the genuine key in a file the reader now refuses. Its keys are
    /// salvaged as candidates the essence must confirm: the package opens
    /// with the genuine key, the foreign one is never used, and without the
    /// essence nothing untested is used.
    func testAStorePoisonedBeforeTheFixStillOpensItsPackage() throws {
        let (package, genuine) = try writeEncryptedPackage()
        XCTAssertEqual(genuine.keys.count, 1)
        let key = genuine.keys[0]
        let kid = try XCTUnwrap(DCPKeyBundle.canonicalUUID(key.keyID))
        let cpl = try XCTUnwrap(DCPKeyBundle.canonicalUUID(key.cplID))
        try removeGenuineCopies(beside: package)
        let injected = String(repeating: "0", count: 32) + "</Key></MainSubtitle></Reel><Reel><Id>\(urn(UUID()))</Id>"
            + "<MainSubtitle><Id>\(urn(UUID()))</Id><KeyId>\(urn(kid))</KeyId><Key>" + String(repeating: "e", count: 32)
        let scenarios: [(String, [(keyID: String, key: String)])] = [
            ("B-trailing-space", [(urn(kid) + " ", foreignHex), (urn(kid), key.keyHex)]),
            ("D-markup-in-key", [(urn(kid), key.keyHex), (urn(UUID()), "</Key><oops")]),
            ("E-inject-entry", [(urn(UUID()), injected), (urn(kid), key.keyHex)]),
        ]
        for (name, entries) in scenarios {
            try? FileManager.default.removeItem(at: store)
            try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
            let poisoned = store.appendingPathComponent("\(packageName)_\(cpl.uuidString.lowercased()).dcpdig")
            try Data(oldStyleDigest(cpl: cpl, entries: entries).utf8).write(to: poisoned)
            let listed = try XCTUnwrap(DCPKeyBundle.keystoreContents().first, name)
            XCTAssertTrue(listed.isRefused, name)
            XCTAssertGreaterThan(listed.salvagedKeyCount, 0, name)
            XCTAssertTrue(DCPKeyBundle.allStored().isEmpty, "\(name): a refused file's keys are not plain keys")

            let read = try DCPPackageReader.read(packageURL: package)
            XCTAssertEqual(read.contentKeys[kid], Self.hexData(key.keyHex), name)
            XCTAssertFalse(read.tracks.isEmpty, name)
        }

        // Without the essence, salvaged keys are not used untested: one
        // value (D) is as good as missing, two (B) are a conflict.
        try removeTrackFiles(of: package)
        try? FileManager.default.removeItem(at: store)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try Data(oldStyleDigest(cpl: cpl, entries: scenarios[1].1).utf8)
            .write(to: store.appendingPathComponent("\(packageName)_poisoned.dcpdig"))
        XCTAssertThrowsError(try DCPPackageReader.read(packageURL: package)) { error in
            guard case DCPPackageReader.ReadError.encrypted = error else { return XCTFail("\(error)") }
        }
        try? FileManager.default.removeItem(at: store)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try Data(oldStyleDigest(cpl: cpl, entries: scenarios[0].1).utf8)
            .write(to: store.appendingPathComponent("\(packageName)_poisoned.dcpdig"))
        XCTAssertThrowsError(try DCPPackageReader.read(packageURL: package)) { error in
            guard case DCPPackageReader.ReadError.conflictingKeys(1, let files) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(files.map(\.lastPathComponent), ["\(packageName)_poisoned.dcpdig"])
        }
    }

    /// L-5. A digest asset with a KeyId but no Key (or a Key but no KeyId)
    /// is skipped as it always was; the rest of the file is kept.
    func testADigestAssetWithoutItsKeyIsSkipped() throws {
        let cpl = UUID(), kid = UUID()
        let digest = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DCPKeyDigest xmlns="\(DCPKeyBundle.digestNamespace)"><CompositionList><Composition>
        <Id>\(urn(cpl))</Id><ReelList><Reel><Id>\(urn(UUID()))</Id>
        <MainPicture><Id>\(urn(UUID()))</Id><KeyId>\(urn(UUID()))</KeyId></MainPicture>
        <MainSound><Id>\(urn(UUID()))</Id><Key>\(foreignHex)</Key></MainSound>
        <MainSubtitle><Id>\(urn(UUID()))</Id><KeyId>\(urn(kid))</KeyId><Key>\(genuineHex)</Key></MainSubtitle>
        </Reel></ReelList></Composition></CompositionList></DCPKeyDigest>
        """
        let bundle = try DCPKeyBundle.fromDCPDig(data: Data(digest.utf8), fallbackName: "x")
        XCTAssertEqual(bundle.keys.map(\.keyID), [urn(kid)])
        XCTAssertEqual(bundle.keys.map(\.keyType), ["MDSK"])
    }

    /// Deleting from the store list removes a key file or a link — never a
    /// directory named like a key file, never what a link points to.
    func testRemovalLeavesDirectoriesAndLinkTargetsAlone() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: store, withIntermediateDirectories: true)
        let outside = dir.appendingPathComponent("outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let victim = outside.appendingPathComponent("victim.dcpdig")
        try Data("keep".utf8).write(to: victim)

        let folder = store.appendingPathComponent("folder.dcpdig")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertFalse(DCPKeyBundle.keystoreContents().contains { $0.url.lastPathComponent == "folder.dcpdig" })
        XCTAssertThrowsError(try DCPKeyBundle.removeStoredFile(at: folder))
        XCTAssertTrue(fm.fileExists(atPath: folder.path))

        let link = store.appendingPathComponent("link.dcpdig")
        try fm.createSymbolicLink(at: link, withDestinationURL: victim)
        XCTAssertTrue(DCPKeyBundle.keystoreContents().contains { $0.url.lastPathComponent == "link.dcpdig" })
        try DCPKeyBundle.removeStoredFile(at: link)
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: link.path))
        XCTAssertTrue(fm.fileExists(atPath: victim.path))

        let dirLink = store.appendingPathComponent("out.dcpdig")
        try fm.createSymbolicLink(at: dirLink, withDestinationURL: outside)
        try DCPKeyBundle.removeStoredFile(at: dirLink)
        XCTAssertTrue(fm.fileExists(atPath: victim.path))
        XCTAssertThrowsError(try DCPKeyBundle.removeStoredFile(at: store.appendingPathComponent("../outside/victim.dcpdig")))
        XCTAssertTrue(fm.fileExists(atPath: victim.path))
    }
}
