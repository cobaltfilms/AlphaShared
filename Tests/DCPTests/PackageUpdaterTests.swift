import XCTest
import AlphaSubCore
@testable import AlphaSubDCPWrite

// MARK: - Updating a package in place
//
// A correction that touches nothing but XML should go back into the package it
// came from, keeping its identity, rather than producing a second package that
// has to be re-delivered. The danger is the opposite: an "update" that quietly
// wrote over a delivered package when the project no longer describes it.
//
// So there are two halves here — the rule that refuses, and the patch that
// keeps the PKL and ASSETMAP honest about a CPL whose bytes just changed.

final class PackageUpdaterEligibilityTests: XCTestCase {

    private func situation(_ mutate: (inout DCPPackageUpdater.Situation) -> Void = { _ in })
        -> DCPPackageUpdater.Situation {
        var s = DCPPackageUpdater.Situation(
            packageURL: URL(fileURLWithPath: "/tmp/FILM_FTR_S_EN-XX_2K_SMPTE_OV"),
            packageIsWritable: true)
        mutate(&s)
        return s
    }

    func testAWritablePackageWithOnlyMetadataChangesCanBeUpdated() {
        XCTAssertTrue(DCPPackageUpdater.eligibility(situation()).canUpdate)
    }

    func testAProjectThatWasNeverOpenedFromAPackageCannot() {
        let e = DCPPackageUpdater.eligibility(situation { $0.packageURL = nil })
        XCTAssertFalse(e.canUpdate)
        XCTAssertTrue(e.blockers.contains { $0.contains("Export it instead") },
                      "the blocker has to name what to do instead")
    }

    func testAReadOnlyPackageCannot() {
        let e = DCPPackageUpdater.eligibility(situation { $0.packageIsWritable = false })
        XCTAssertFalse(e.canUpdate)
        XCTAssertTrue(e.blockers.contains { $0.lowercased().contains("permission")
                                            || $0.lowercased().contains("read-only") })
    }

    /// The one that matters: an update must never be a silent half-export.
    func testChangedEssenceIsRefused() {
        let e = DCPPackageUpdater.eligibility(situation { $0.essenceWouldChange = true })
        XCTAssertFalse(e.canUpdate)
        XCTAssertTrue(e.blockers.contains { $0.contains("full export") })
    }

    func testAChangedReelListIsRefused() {
        XCTAssertFalse(DCPPackageUpdater.eligibility(situation { $0.reelStructureChanged = true }).canUpdate)
    }

    /// The name is the package's identity; renaming one is a new delivery.
    func testARenamedCompositionIsRefused() {
        XCTAssertFalse(DCPPackageUpdater.eligibility(situation { $0.cplNameChanged = true }).canUpdate)
    }

    /// Rewriting a signed package's XML without a certificate would leave it
    /// unsigned — a downgrade nobody asked for and most servers reject.
    func testASignedPackageWithNoCertificateIsRefused() {
        let e = DCPPackageUpdater.eligibility(situation {
            $0.packageIsSigned = true
            $0.signerAvailable = false
        })
        XCTAssertFalse(e.canUpdate)
        XCTAssertTrue(e.blockers.contains { $0.contains("unsigned") })
    }

    func testASignedPackageWithACertificateIsFine() {
        XCTAssertTrue(DCPPackageUpdater.eligibility(situation {
            $0.packageIsSigned = true
            $0.signerAvailable = true
        }).canUpdate)
    }

    func testEveryBlockerIsReported() {
        let e = DCPPackageUpdater.eligibility(situation {
            $0.essenceWouldChange = true
            $0.reelStructureChanged = true
            $0.cplNameChanged = true
        })
        XCTAssertEqual(e.blockers.count, 3, "an operator fixes what they are told about")
    }
}

// MARK: - The patch itself

final class PackageUpdaterWriteTests: XCTestCase {

    private var root: URL!
    private let cplID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-pkgupd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let cpl = """
        <?xml version="1.0" encoding="UTF-8"?>
        <CompositionPlaylist xmlns="http://www.smpte-ra.org/schemas/429-7/2006/CPL">
          <Id>urn:uuid:\(cplID.uuidString.lowercased())</Id>
          <ContentTitleText>FILM_FTR_S_EN-XX_2K_SMPTE_OV</ContentTitleText>
        </CompositionPlaylist>
        """
        try cpl.write(to: root.appendingPathComponent("cpl.xml"), atomically: true, encoding: .utf8)

        let pkl = """
        <?xml version="1.0" encoding="UTF-8"?>
        <PackingList xmlns="http://www.smpte-ra.org/schemas/429-8/2007/PKL">
          <Id>urn:uuid:11111111-1111-1111-1111-111111111111</Id>
          <AssetList>
            <Asset>
              <Id>urn:uuid:\(cplID.uuidString.lowercased())</Id>
              <Hash>OLDHASHOLDHASHOLDHASHOLDHAS=</Hash>
              <Size>10</Size>
            </Asset>
            <Asset>
              <Id>urn:uuid:22222222-2222-2222-2222-222222222222</Id>
              <Hash>PICTUREHASHPICTUREHASHPICTU=</Hash>
              <Size>987654321</Size>
            </Asset>
          </AssetList>
        </PackingList>
        """
        try pkl.write(to: root.appendingPathComponent("pkl.xml"), atomically: true, encoding: .utf8)

        let map = """
        <?xml version="1.0" encoding="UTF-8"?>
        <AssetMap xmlns="http://www.smpte-ra.org/schemas/429-9/2007/AM">
          <Id>urn:uuid:33333333-3333-3333-3333-333333333333</Id>
          <AssetList>
            <Asset>
              <Id>urn:uuid:\(cplID.uuidString.lowercased())</Id>
              <ChunkList><Chunk><Path>cpl.xml</Path><Length>10</Length></Chunk></ChunkList>
            </Asset>
          </AssetList>
        </AssetMap>
        """
        try map.write(to: root.appendingPathComponent("ASSETMAP.xml"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func newCPL() -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <CompositionPlaylist xmlns="http://www.smpte-ra.org/schemas/429-7/2006/CPL">
          <Id>urn:uuid:\(cplID.uuidString.lowercased())</Id>
          <ContentTitleText>FILM_FTR_S_EN-XX_2K_SMPTE_OV</ContentTitleText>
          <Issuer>Cobalt Films</Issuer>
        </CompositionPlaylist>
        """.utf8)
    }

    func testTheCPLIsRewrittenInPlaceAndKeepsItsID() throws {
        let result = try DCPPackageUpdater.update(
            packageURL: root,
            cpls: [DCPPackageUpdater.CPLUpdate(cplID: cplID, xml: newCPL())])

        let written = try String(contentsOf: root.appendingPathComponent("cpl.xml"), encoding: .utf8)
        XCTAssertTrue(written.contains("Cobalt Films"), "the new CPL was written")
        XCTAssertTrue(written.contains(cplID.uuidString.lowercased()),
                      "an update that changed the CPL's Id would be a new package")
        XCTAssertTrue(result.updated.contains { $0.lastPathComponent == "cpl.xml" })
    }

    func testThePKLLearnsTheNewHashAndSize() throws {
        try DCPPackageUpdater.update(
            packageURL: root,
            cpls: [DCPPackageUpdater.CPLUpdate(cplID: cplID, xml: newCPL())])

        let pkl = try String(contentsOf: root.appendingPathComponent("pkl.xml"), encoding: .utf8)
        XCTAssertFalse(pkl.contains("OLDHASHOLDHASHOLDHASHOLDHAS="),
                       "a PKL still claiming the old hash fails every validator")
        XCTAssertFalse(pkl.contains("<Size>10</Size>"))
        XCTAssertTrue(pkl.contains("PICTUREHASHPICTUREHASHPICTU="),
                      "the essence entries are left exactly as they were — nothing was re-hashed")
        XCTAssertTrue(pkl.contains("987654321"))
    }

    func testTheAssetMapLearnsTheNewLength() throws {
        try DCPPackageUpdater.update(
            packageURL: root,
            cpls: [DCPPackageUpdater.CPLUpdate(cplID: cplID, xml: newCPL())])

        let map = try String(contentsOf: root.appendingPathComponent("ASSETMAP.xml"), encoding: .utf8)
        XCTAssertFalse(map.contains("<Length>10</Length>"))
        let size = (try FileManager.default.attributesOfItem(
            atPath: root.appendingPathComponent("cpl.xml").path)[.size] as? Int) ?? 0
        XCTAssertTrue(map.contains("<Length>\(size)</Length>"))
    }

    func testAMissingCPLIsAnErrorRatherThanASilentNoOp() {
        XCTAssertThrowsError(
            try DCPPackageUpdater.update(
                packageURL: root,
                cpls: [DCPPackageUpdater.CPLUpdate(cplID: UUID(), xml: newCPL())])
        )
    }

    func testAFolderWithNoAssetMapIsRefused() throws {
        let empty = root.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertThrowsError(
            try DCPPackageUpdater.update(
                packageURL: empty,
                cpls: [DCPPackageUpdater.CPLUpdate(cplID: cplID, xml: newCPL())])
        )
    }
}

// MARK: - Someone else's package, left as it was found
//
// A feature exported by a grading suite, then updated: the package came back
// "Failed" from easyDCP. The PKL had been parsed and written back out — a
// different size from the one the ASSETMAP went on stating, and declared
// `standalone="yes"` along with the ASSETMAP. Nothing about the essence was
// wrong; the three XML files no longer described each other.
//
// The fixture is shaped like that exporter's files: four-space indentation, a
// declaration with no `standalone`, a PKL that ends with a newline and an
// ASSETMAP that does not, and the PKL listed in the ASSETMAP with its Length.

final class PackageUpdaterFidelityTests: XCTestCase {

    private var root: URL!
    private let cplID = UUID(uuidString: "2ac518e1-378c-4828-9397-b58612fdd39b")!
    private let pklID = UUID(uuidString: "82a2d041-825b-4bb9-99d6-d16b71dc2a8f")!
    private let pictureID = UUID(uuidString: "4a2a4a1d-0153-4d72-8098-4d31628dd52c")!

    private var cplURL: URL { root.appendingPathComponent("CPL_film.xml") }
    private var pklURL: URL { root.appendingPathComponent("PKL_film.xml") }
    private var mapURL: URL { root.appendingPathComponent("ASSETMAP.xml") }

    private func urn(_ id: UUID) -> String { "urn:uuid:" + id.uuidString.lowercased() }

    private func originalPKL(declaration: String = #"<?xml version="1.0" encoding="UTF-8"?>"#) -> String {
        """
        \(declaration)
        <PackingList xmlns="http://www.smpte-ra.org/schemas/429-8/2007/PKL">
            <Id>\(urn(pklID))</Id>
            <AnnotationText>FILM_FTR_F-137_EN-XX_51_2K_SMPTE_OV</AnnotationText>
            <IssueDate>2026-10-02T09:14:41</IssueDate>
            <Issuer>A Grading Suite</Issuer>
            <Creator>A Grading Suite 21.1 &amp; Friends</Creator>
            <AssetList>
                <Asset>
                    <Id>\(urn(pictureID))</Id>
                    <AnnotationText>VIDEO.mxf</AnnotationText>
                    <Hash>SMdhnhgEOrvmAW5AEcUEN2zS0RA=</Hash>
                    <Size>48213965312</Size>
                    <Type>application/mxf</Type>
                </Asset>
                <Asset>
                    <Id>\(urn(cplID))</Id>
                    <AnnotationText>FILM_FTR_F-137_EN-XX_51_2K_SMPTE_OV</AnnotationText>
                    <Hash>OLDHASHOLDHASHOLDHASHOLDHAS=</Hash>
                    <Size>10</Size>
                    <Type>text/xml</Type>
                </Asset>
            </AssetList>
        </PackingList>

        """
    }

    private func originalMap(pklLength: Int,
                             declaration: String = #"<?xml version="1.0" encoding="UTF-8"?>"#) -> String {
        """
        \(declaration)
        <AssetMap xmlns="http://www.smpte-ra.org/schemas/429-9/2007/AM">
            <Id>urn:uuid:c1dd0c67-21ec-48c4-a315-d6b17855ce5c</Id>
            <VolumeCount>1</VolumeCount>
            <AssetList>
                <Asset>
                    <Id>\(urn(pictureID))</Id>
                    <ChunkList>
                        <Chunk>
                            <Path>VIDEO.mxf</Path>
                            <VolumeIndex>1</VolumeIndex>
                            <Offset>0</Offset>
                            <Length>48213965312</Length>
                        </Chunk>
                    </ChunkList>
                </Asset>
                <Asset>
                    <Id>\(urn(cplID))</Id>
                    <ChunkList>
                        <Chunk>
                            <Path>CPL_film.xml</Path>
                            <VolumeIndex>1</VolumeIndex>
                            <Offset>0</Offset>
                            <Length>10</Length>
                        </Chunk>
                    </ChunkList>
                </Asset>
                <Asset>
                    <Id>\(urn(pklID))</Id>
                    <PackingList>true</PackingList>
                    <ChunkList>
                        <Chunk>
                            <Path>PKL_film.xml</Path>
                            <VolumeIndex>1</VolumeIndex>
                            <Offset>0</Offset>
                            <Length>\(pklLength)</Length>
                        </Chunk>
                    </ChunkList>
                </Asset>
            </AssetList>
        </AssetMap>
        """
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-pkgfid-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <CompositionPlaylist xmlns="http://www.smpte-ra.org/schemas/429-7/2006/CPL">
          <Id>\(urn(cplID))</Id>
        </CompositionPlaylist>

        """.utf8).write(to: cplURL)
        let pkl = Data(originalPKL().utf8)
        try pkl.write(to: pklURL)
        try Data(originalMap(pklLength: pkl.count).utf8).write(to: mapURL)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func update() throws {
        // No final newline, as the CPL builder hands it over.
        let cpl = """
        <?xml version="1.0" encoding="UTF-8" standalone="no"?>
        <CompositionPlaylist xmlns="http://www.smpte-ra.org/schemas/429-7/2006/CPL">
          <Id>\(urn(cplID))</Id>
          <Issuer>A Grading Suite</Issuer>
          <Creator>AlphaDCP</Creator>
        </CompositionPlaylist>
        """
        try DCPPackageUpdater.update(
            packageURL: root,
            cpls: [DCPPackageUpdater.CPLUpdate(cplID: cplID, xml: Data(cpl.utf8))])
    }

    private func size(_ url: URL) throws -> Int {
        try Data(contentsOf: url).count
    }

    /// The length the ASSETMAP states for the asset `id`.
    private func statedLength(of id: UUID) throws -> Int? {
        let doc = try XMLDocument(contentsOf: mapURL, options: [])
        guard let root = doc.rootElement(),
              let asset = DCPPackageUpdater.assetElement(withID: id, in: root) else { return nil }
        return DCPPackageUpdater.descendants(of: asset, local: "Length").first?.stringValue.flatMap(Int.init)
    }

    private func changedLines(_ before: String, _ after: String) -> [String] {
        let old = before.components(separatedBy: "\n"), new = after.components(separatedBy: "\n")
        guard old.count == new.count else { return ["line count \(old.count) → \(new.count)"] }
        return zip(old, new).filter { $0 != $1 }.map { $1.trimmingCharacters(in: .whitespaces) }
    }

    /// The defect itself: the PKL changes size when its CPL entry is patched,
    /// and the ASSETMAP has to say so.
    func testTheAssetMapStatesTheSizeOfThePKLItJustRewrote() throws {
        try update()
        XCTAssertNotEqual(try size(pklURL), originalPKL().utf8.count,
                          "the fixture has to exercise a PKL whose size moves")
        XCTAssertEqual(try statedLength(of: pklID), try size(pklURL),
                       "easyDCP: 'altered after the package was created' — size on disk against the ASSETMAP")
        XCTAssertEqual(try statedLength(of: cplID), try size(cplURL))
        XCTAssertEqual(try statedLength(of: pictureID), 48213965312, "essence entries are not touched")
    }

    func testThePKLChangesOnTwoLinesAndNowhereElse() throws {
        try update()
        let pkl = try String(contentsOf: pklURL, encoding: .utf8)
        let changed = changedLines(originalPKL(), pkl)
        XCTAssertEqual(changed.count, 2, "only the CPL's Hash and Size: \(changed)")
        XCTAssertTrue(changed.contains { $0.hasPrefix("<Hash>") })
        XCTAssertTrue(changed.contains { $0 == "<Size>\((try? size(cplURL)) ?? -1)</Size>" })
        XCTAssertTrue(pkl.contains("21.1 &amp; Friends"), "escaping is left as written")
    }

    func testNoDocumentIsDeclaredStandalone() throws {
        try update()
        for url in [pklURL, mapURL] {
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertTrue(text.hasPrefix(#"<?xml version="1.0" encoding="UTF-8"?>"#),
                          "\(url.lastPathComponent) keeps the declaration it came with")
            XCTAssertFalse(text.contains("standalone=\"yes\""),
                           "easyDCP: if the declaration contains standalone, it shall be 'no'")
        }
    }

    func testTheAssetMapChangesOnItsTwoLengthsAndNowhereElse() throws {
        let before = try String(contentsOf: mapURL, encoding: .utf8)
        try update()
        let after = try String(contentsOf: mapURL, encoding: .utf8)
        let changed = changedLines(before, after)
        XCTAssertEqual(changed.count, 2, "the CPL's Length and the PKL's: \(changed)")
        XCTAssertTrue(changed.allSatisfy { $0.hasPrefix("<Length>") })
        XCTAssertFalse(after.hasSuffix("\n"), "it ended without a newline and still does")
    }

    func testEveryFileEndsTheWayItDid() throws {
        try update()
        XCTAssertTrue(try String(contentsOf: pklURL, encoding: .utf8).hasSuffix("</PackingList>\n"))
        XCTAssertTrue(try String(contentsOf: cplURL, encoding: .utf8).hasSuffix("</CompositionPlaylist>\n"),
                      "the CPL is ours to write, and easyDCP warns about one without a final newline")
    }

    /// A package the old updater already went through: PKL and ASSETMAP
    /// declared standalone, the PKL's length stale. Updating again repairs it.
    func testAPackageDamagedByAnEarlierUpdateIsRepaired() throws {
        let declared = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"#
        try Data(originalPKL(declaration: declared).utf8).write(to: pklURL)
        try Data(originalMap(pklLength: 1600, declaration: declared).utf8).write(to: mapURL)

        try update()

        for url in [pklURL, mapURL] {
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertTrue(text.hasPrefix(#"<?xml version="1.0" encoding="UTF-8" standalone="no"?>"#),
                          "\(url.lastPathComponent): \(text.prefix(60))")
        }
        XCTAssertEqual(try statedLength(of: pklID), try size(pklURL))
    }

    /// Prefixed elements are the same elements.
    func testAPrefixedPKLIsPatchedInPlaceToo() throws {
        let prefixed = originalPKL()
            .replacingOccurrences(of: "<PackingList xmlns=", with: "<pkl:PackingList xmlns:pkl=")
            .replacingOccurrences(of: "</", with: "</pkl:")
            .replacingOccurrences(of: "<(?=[A-Z])", with: "<pkl:", options: .regularExpression)
            .replacingOccurrences(of: "<pkl:pkl:", with: "<pkl:")
        XCTAssertNotNil(try? XMLDocument(data: Data(prefixed.utf8), options: []), "fixture is well-formed")
        try Data(prefixed.utf8).write(to: pklURL)
        try Data(originalMap(pklLength: prefixed.utf8.count).utf8).write(to: mapURL)

        try update()

        let pkl = try String(contentsOf: pklURL, encoding: .utf8)
        XCTAssertEqual(changedLines(prefixed, pkl).count, 2)
        XCTAssertFalse(pkl.contains("OLDHASHOLDHASHOLDHASHOLDHAS="))
        XCTAssertEqual(try statedLength(of: pklID), try size(pklURL))
    }

    /// A signed PKL cannot keep its bytes — the signature has to go — so it is
    /// written by the parser. It still must not come out declared standalone,
    /// and the ASSETMAP still has to learn its new size.
    func testAPKLThatHasToBeRewrittenIsStillDescribedCorrectly() throws {
        let signed = originalPKL().replacingOccurrences(
            of: "</PackingList>",
            with: """
                <Signer><X509SubjectName>CN=someone</X509SubjectName></Signer>
                <dsig:Signature xmlns:dsig="http://www.w3.org/2000/09/xmldsig#"><dsig:SignatureValue>AAAA</dsig:SignatureValue></dsig:Signature>
            </PackingList>
            """)
        try Data(signed.utf8).write(to: pklURL)
        try Data(originalMap(pklLength: signed.utf8.count).utf8).write(to: mapURL)

        try update()

        let pkl = try String(contentsOf: pklURL, encoding: .utf8)
        XCTAssertFalse(pkl.contains("SignatureValue"), "a signature over the old bytes is not kept")
        XCTAssertTrue(pkl.hasPrefix(#"<?xml version="1.0" encoding="UTF-8"?>"#), String(pkl.prefix(60)))
        XCTAssertTrue(pkl.hasSuffix("\n"))
        XCTAssertFalse(pkl.contains("OLDHASHOLDHASHOLDHASHOLDHAS="))
        XCTAssertEqual(try statedLength(of: pklID), try size(pklURL))
    }
}
