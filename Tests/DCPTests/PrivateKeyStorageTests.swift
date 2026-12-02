import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// Signer keys, content keys and decrypted media are owner-only (security
/// review 2026-12-01, M4 / DCP-M2). Observed before: `DCPSigner/` 0755,
/// `leaf.key` 0644, every `.dcpdig` in `DCPKeys/` 0644.
final class PrivateKeyStorageTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("private-keys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        DCPKeyBundle.keystoreDirectoryOverride = nil
        DCPSigner.storeDirectoryOverride = nil
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func mode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func assertOwnerOnly(_ url: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let m = try mode(url)
        XCTAssertEqual(m & 0o077, 0, "\(url.lastPathComponent) is \(String(m, radix: 8))",
                       file: file, line: line)
    }

    private func bundle(_ name: String = "FILM_FTR") -> DCPKeyBundle {
        DCPKeyBundle(packageName: name, contentTitle: name, createdISO8601: "",
                     keys: [.init(keyID: UUID(), keyHex: "00112233445566778899aabbccddeeff",
                                  cplID: UUID(), assetID: UUID())])
    }

    // MARK: PrivateFiles

    func testWriteCreatesOwnerOnlyFileAndReplacesALinkWithoutFollowingIt() throws {
        let target = dir.appendingPathComponent("elsewhere.txt")
        try Data("untouched".utf8).write(to: target)
        let link = dir.appendingPathComponent("key.dcpdig")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        try PrivateFiles.write(Data("secret".utf8), to: link)
        XCTAssertEqual(try mode(link), 0o600)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "untouched")
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 2,
                       "no temporary file left behind")
    }

    func testRepairStripsGroupAndOtherWithoutFollowingLinks() throws {
        let store = dir.appendingPathComponent("Store")
        let sub = store.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let key = store.appendingPathComponent("leaf.key")
        let tool = sub.appendingPathComponent("tool")
        try Data("k".utf8).write(to: key)
        try Data("t".utf8).write(to: tool)
        let outside = dir.appendingPathComponent("outside.txt")
        try Data("o".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: store.appendingPathComponent("link"),
                                                   withDestinationURL: outside)
        for (url, m) in [(store, 0o755), (sub, 0o775), (key, 0o644), (tool, 0o755), (outside, 0o644)] {
            try FileManager.default.setAttributes([.posixPermissions: m], ofItemAtPath: url.path)
        }

        PrivateFiles.repair(store)
        XCTAssertEqual(try mode(store), 0o700)
        XCTAssertEqual(try mode(sub), 0o700)
        XCTAssertEqual(try mode(key), 0o600)
        XCTAssertEqual(try mode(tool), 0o700, "owner bits kept")
        XCTAssertEqual(try mode(outside), 0o644, "a link's target is not ours to change")
    }

    // MARK: Content-key store

    func testKeystoreIsCreatedOwnerOnlyAndAnOldOneIsRepaired() throws {
        let store = dir.appendingPathComponent("DCPKeys")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        let old = store.appendingPathComponent("OLD_FTR.dcpdig")
        try Data(bundle("OLD_FTR").dcpDigXML().utf8).write(to: old)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: old.path)
        DCPKeyBundle.keystoreDirectoryOverride = store

        XCTAssertEqual(DCPKeyBundle.allStored().count, 1)
        try assertOwnerOnly(store)
        try assertOwnerOnly(old)

        let saved = try bundle().saveToKeystore()
        try assertOwnerOnly(saved)
    }

    func testEveryKeyFileCopyIsOwnerOnly() throws {
        DCPKeyBundle.keystoreDirectoryOverride = dir.appendingPathComponent("Fresh/DCPKeys")
        let package = dir.appendingPathComponent("Out/FILM_FTR")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        let vault = dir.appendingPathComponent("Vault")
        let written = try bundle().write(
            besides: package,
            destinations: .init(besidePackage: true, folder: vault, alsoEasyDCPCompatible: true))
        XCTAssertEqual(written.count, 5)
        for url in written { try assertOwnerOnly(url) }
        try assertOwnerOnly(dir.appendingPathComponent("Fresh/DCPKeys"))
    }

    // MARK: Signer store

    func testGeneratedSignerChainIsOwnerOnlyAndAnOldStoreIsRepaired() throws {
        let store = dir.appendingPathComponent("DCPSigner")
        DCPSigner.storeDirectoryOverride = store
        let signer = try DCPSigner.shared(organization: "Test")
        try assertOwnerOnly(store)
        try assertOwnerOnly(signer.leafKey)
        // Every private key; the certificates are public, behind a 0700 folder.
        let keys = try FileManager.default.contentsOfDirectory(atPath: store.path)
            .filter { $0.hasSuffix(".key") }
        XCTAssertEqual(keys.count, 3)
        for name in keys { try assertOwnerOnly(store.appendingPathComponent(name)) }

        // A store left 0755 / 0644 by an older build, seen for the first time
        // in a run, is repaired when it is used.
        let older = dir.appendingPathComponent("OlderSigner")
        try FileManager.default.copyItem(at: store, to: older)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: older.path)
        for name in try FileManager.default.contentsOfDirectory(atPath: older.path) {
            try FileManager.default.setAttributes([.posixPermissions: 0o644],
                                                  ofItemAtPath: older.appendingPathComponent(name).path)
        }
        DCPSigner.storeDirectoryOverride = older
        _ = DCPSigner.storeDirectory
        try assertOwnerOnly(older)
        try assertOwnerOnly(older.appendingPathComponent("leaf.key"))
    }
}
