import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// DCP readers refuse external entities and entity bombs (security review
/// 2026-12-01, M1 / DCP-H1). The confirmed attack was a CPL whose Issuer was
/// `&k;` with `k` the signer's `leaf.key`: the key's text came back as the
/// issuer, and from there into a rewritten CPL, a KDM title, a QC report.
///
/// TEST SAFETY: the `.bomb` payload has three levels of ten (10⁴ characters at
/// most), not the original eight (10⁸). Every reader below swallows a refusal
/// quietly, so a regressed guard would expand the original payload for
/// gigabytes in each of them and hang CI; the guard refuses any entity
/// declaration whatever its size, so the small one tests the same thing (the
/// full-size payload is checked, without parsing, in UntrustedXMLTests).
/// Run serially: `swift test --filter UntrustedXML`, no `--parallel`.
final class UntrustedDCPXMLTests: XCTestCase {

    private var dir: URL!
    private var secret: URL!
    private let secretText = "-----BEGIN PRIVATE KEY-----FAKEFAKEFAKE"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("untrusted-dcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        secret = dir.appendingPathComponent("leaf.key")
        try Data(secretText.utf8).write(to: secret)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private enum Payload: CaseIterable { case externalFile, relativeFile, bomb }

    private func doctype(_ root: String, _ payload: Payload) -> String {
        switch payload {
        case .externalFile:
            return "<!DOCTYPE \(root) [ <!ENTITY x SYSTEM \"\(secret.absoluteString)\"> ]>"
        case .relativeFile:
            // Resolved against the document's own folder when it was parsed
            // from its URL; the package sits beside the key in these tests.
            return "<!DOCTYPE \(root) [ <!ENTITY x SYSTEM \"../leaf.key\"> ]>"
        case .bomb:
            let levels = 3
            var s = "<!DOCTYPE \(root) [<!ENTITY a \"aaaaaaaaaa\">"
            var previous = "a"
            for i in 1...levels {
                s += "<!ENTITY b\(i) \"" + String(repeating: "&\(previous);", count: 10) + "\">"
                previous = "b\(i)"
            }
            return s + "<!ENTITY x \"&\(previous);\">]>"
        }
    }

    private let cplID = UUID()
    private let cplFile = "CPL_crafted.xml"

    private func assetMap(_ prolog: String = "", entity: Bool = false) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        \(prolog)
        <AssetMap xmlns="http://www.smpte-ra.org/schemas/429-9/2007/AM">
          <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id>
          <AnnotationText>\(entity ? "&x;" : "map")</AnnotationText>
          <AssetList><Asset><Id>urn:uuid:\(cplID.uuidString.lowercased())</Id>
            <ChunkList><Chunk><Path>\(cplFile)</Path></Chunk></ChunkList></Asset></AssetList>
        </AssetMap>
        """
    }

    private func cpl(_ prolog: String = "", entity: Bool = false) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        \(prolog)
        <CompositionPlaylist xmlns="http://www.smpte-ra.org/schemas/429-7/2006/CPL">
          <Id>urn:uuid:\(cplID.uuidString.lowercased())</Id>
          <Issuer>\(entity ? "&x;" : "Issuer")</Issuer>
          <ContentTitleText>Innocent_FTR-1_F_EN-XX_51_2K_20261201_SMPTE_OV</ContentTitleText>
          <ContentKind>feature</ContentKind>
          <ReelList><Reel><Id>urn:uuid:\(UUID().uuidString.lowercased())</Id><AssetList/></Reel></ReelList>
        </CompositionPlaylist>
        """
    }

    /// A one-CPL package folder under `dir`.
    private func package(assetMap: String, cpl: String) throws -> URL {
        let root = dir.appendingPathComponent("PKG-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(assetMap.utf8).write(to: root.appendingPathComponent("ASSETMAP.xml"))
        try Data(cpl.utf8).write(to: root.appendingPathComponent(cplFile))
        return root
    }

    // MARK: Package reader

    func testCleanPackageStillReads() throws {
        let root = try package(assetMap: assetMap(), cpl: cpl())
        let result = try DCPPackageReader.read(packageURL: root)
        XCTAssertEqual(result.composition.issuer, "Issuer")
    }

    func testReaderRefusesEntitiesInTheAssetMap() throws {
        for payload in Payload.allCases {
            let root = try package(assetMap: assetMap(doctype("AssetMap", payload), entity: true),
                                   cpl: cpl())
            XCTAssertThrowsError(try DCPPackageReader.read(packageURL: root), "\(payload)")
        }
    }

    func testReaderNeverReturnsKeyTextFromACraftedCPL() throws {
        for payload in Payload.allCases {
            let root = try package(assetMap: assetMap(),
                                   cpl: cpl(doctype("CompositionPlaylist", payload), entity: true))
            let start = Date()
            // The crafted CPL is skipped, so the package has none left.
            XCTAssertThrowsError(try DCPPackageReader.read(packageURL: root), "\(payload)") {
                guard case DCPPackageReader.ReadError.noCPL = $0 else {
                    return XCTFail("\(payload): \($0)")
                }
            }
            XCTAssertLessThan(Date().timeIntervalSince(start), 1, "\(payload)")
            XCTAssertTrue(DCPPackageReader.findCPLs(root: root, assetPaths: [:]).isEmpty)
            XCTAssertTrue(DCPPackageReader.parsePKLHashes(root: root, assetPaths: [:]).isEmpty)
        }
    }

    // MARK: Updater

    func testUpdaterDoesNotReadACraftedCPLOrPatchACraftedPKL() throws {
        for payload in Payload.allCases {
            let root = try package(assetMap: assetMap(),
                                   cpl: cpl(doctype("CompositionPlaylist", payload), entity: true))
            XCTAssertNil(try DCPPackageUpdater.locateCPL(id: cplID, in: root), "\(payload)")

            let assetID = UUID()
            let pkl = """
            <?xml version="1.0" encoding="UTF-8"?>
            \(doctype("PackingList", payload))
            <PackingList xmlns="http://www.smpte-ra.org/schemas/429-8/2007/PKL">
              <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id><AnnotationText>&x;</AnnotationText>
              <AssetList><Asset><Id>urn:uuid:\(assetID.uuidString.lowercased())</Id>
                <Hash>old</Hash><Size>1</Size></Asset></AssetList>
            </PackingList>
            """
            let pklURL = root.appendingPathComponent("PKL_crafted.xml")
            try Data(pkl.utf8).write(to: pklURL)
            let written = try DCPPackageUpdater.patchPKLs(root: root, assetID: assetID, hash: "new",
                                                          size: 2, signer: nil, scratch: dir)
            XCTAssertTrue(written.isEmpty, "\(payload)")
            XCTAssertEqual(try String(contentsOf: pklURL, encoding: .utf8), pkl, "left untouched")
            XCTAssertNil(DCPPackageUpdater.patchedInPlace(Data(pkl.utf8), assetID: assetID,
                                                          set: [("Hash", "new")]))
        }
    }

    // MARK: Key digests, KDMs, subtitle audit

    func testKeyDigestWithEntitiesIsRefused() throws {
        for payload in Payload.allCases {
            let digest = """
            <?xml version="1.0" encoding="UTF-8"?>
            \(doctype("DCPKeyDigest", payload))
            <DCPKeyDigest xmlns="\(DCPKeyBundle.digestNamespace)"><CompositionList><Composition>
              <Id>urn:uuid:\(cplID.uuidString.lowercased())</Id><ContentTitleText>&x;</ContentTitleText>
              <ReelList><Reel><Id>urn:uuid:\(UUID().uuidString.lowercased())</Id><MainPicture>
                <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id>
                <KeyId>urn:uuid:\(UUID().uuidString.lowercased())</KeyId>
                <Key>00112233445566778899aabbccddeeff</Key>
              </MainPicture></Reel></ReelList></Composition></CompositionList></DCPKeyDigest>
            """
            let url = dir.appendingPathComponent("crafted-\(payload).dcpdig")
            try Data(digest.utf8).write(to: url)
            XCTAssertThrowsError(try DCPKeyBundle.loadAny(from: url), "\(payload)")
        }
    }

    func testKDMWithEntitiesIsRefused() throws {
        let signer = DCPSigner(rootCert: dir.appendingPathComponent("root.pem"),
                               interCert: dir.appendingPathComponent("intermediate.pem"),
                               leafCert: dir.appendingPathComponent("leaf.pem"),
                               leafKey: secret)
        for payload in Payload.allCases {
            let kdm = """
            <?xml version="1.0" encoding="UTF-8"?>
            \(doctype("DCinemaSecurityMessage", payload))
            <DCinemaSecurityMessage xmlns="http://www.smpte-ra.org/schemas/430-3/2006/ETM">
              <AuthenticatedPublic><RequiredExtensions><KDMRequiredExtensions>
                <ContentTitleText>&x;</ContentTitleText>
              </KDMRequiredExtensions></RequiredExtensions></AuthenticatedPublic>
            </DCinemaSecurityMessage>
            """
            let url = dir.appendingPathComponent("crafted-\(payload).kdm.xml")
            try Data(kdm.utf8).write(to: url)
            XCTAssertThrowsError(try DCPKDMParser.parse(url: url, signer: signer), "\(payload)") {
                guard case DCPKDMParser.KDMError.notAKDM = $0 else {
                    return XCTFail("\(payload): \($0)")
                }
            }
        }
    }

    func testSubtitleAuditIgnoresEntityDocuments() {
        for payload in Payload.allCases {
            let xml = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            \(doctype("SubtitleReel", payload))
            <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2010/DCST">
              <SubtitleList><Font><Subtitle><Text>&x;</Text></Subtitle></Font></SubtitleList>
            </SubtitleReel>
            """.utf8)
            XCTAssertEqual(DCPSubtitleAssetAudit.documentText(xml), [], "\(payload)")
        }
    }
}
