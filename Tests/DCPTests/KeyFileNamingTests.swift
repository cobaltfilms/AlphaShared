import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead

/// A key file never replaces another title's key file (security review
/// 2026-12-01, DCP-M3 and L4). The keystore was indexed by package name
/// alone, so a third-party key file named like one of this Mac's titles
/// overwrote the keystore copy of that title's keys, and a `packageName`
/// read from a `.keys.json` was used as a path.
final class KeyFileNamingTests: XCTestCase {

    private var dir: URL!
    private var store: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("key-naming-\(UUID().uuidString)")
        store = dir.appendingPathComponent("DCPKeys")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        DCPKeyBundle.keystoreDirectoryOverride = store
    }

    override func tearDown() {
        DCPKeyBundle.keystoreDirectoryOverride = nil
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func key(_ keyID: UUID = UUID(), _ hex: String = KeyFileNamingTests.randomHex(), cpl: UUID) -> DCPKeyBundle.Key {
        .init(keyID: keyID, keyHex: hex, cplID: cpl, assetID: UUID())
    }

    private static func randomHex() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    private func bundle(_ name: String, _ keys: [DCPKeyBundle.Key]) -> DCPKeyBundle {
        DCPKeyBundle(packageName: name, contentTitle: name, createdISO8601: "", keys: keys)
    }

    private func storedKeyHexes() -> Set<String> {
        Set(DCPKeyBundle.allStored().flatMap(\.keys).map(\.keyHex))
    }

    func testTwoTitlesWithOneNameKeepBothKeyFiles() throws {
        let ours = bundle("FILM_FTR", [key(cpl: UUID())])
        let theirs = bundle("FILM_FTR", [key(cpl: UUID())])
        let a = try ours.saveToKeystore()
        let b = try theirs.saveToKeystore()
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(storedKeyHexes(), Set((ours.keys + theirs.keys).map(\.keyHex)))
        XCTAssertEqual(DCPKeyBundle.storedFiles(forPackage: "FILM_FTR").count, 2)
    }

    func testSameCompositionWithADifferentKeyTakesANewNameAndLeavesTheOriginal() throws {
        let cpl = UUID(), keyID = UUID()
        let original = bundle("FILM_FTR", [key(keyID, "00112233445566778899aabbccddeeff", cpl: cpl)])
        let impostor = bundle("FILM_FTR", [key(keyID, "ffeeddccbbaa99887766554433221100", cpl: cpl)])
        let first = try original.saveToKeystore()
        let second = try impostor.saveToKeystore()
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try DCPKeyBundle.loadAny(from: first).keys.first?.keyHex,
                       "00112233445566778899aabbccddeeff")
        XCTAssertTrue(second.lastPathComponent.hasSuffix("-2.dcpdig"), second.lastPathComponent)
    }

    /// A stored file is never rewritten: keys that add to it go beside it
    /// (merging let any file add keys to a genuine title's file and replace
    /// its title — review of M-1), and saving keys it already holds is a
    /// no-op.
    func testAgreeingKeysForOneCompositionGoBesideTheStoredFileAndResavingIsIdempotent() throws {
        let cpl = UUID()
        let picture = key(cpl: cpl), sound = key(cpl: cpl)
        let first = try bundle("FILM_FTR", [picture]).saveToKeystore()
        let firstText = try String(contentsOf: first, encoding: .utf8)
        let second = try bundle("FILM_FTR", [sound]).saveToKeystore()
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), firstText)
        XCTAssertEqual(storedKeyHexes(), [picture.keyHex, sound.keyHex])
        XCTAssertEqual(try bundle("FILM_FTR", [picture]).saveToKeystore(), first)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.path).count, 2)
    }

    func testPackageNameFromAFileIsNotAPath() throws {
        let json = dir.appendingPathComponent("evil.keys.json")
        var crafted = bundle("../../../Library/LaunchAgents/evil", [key(cpl: UUID())])
        try JSONEncoder().encode(crafted).write(to: json)
        crafted = try DCPKeyBundle.loadAny(from: json)
        XCTAssertEqual(crafted.packageName, "evil")
        let saved = try crafted.saveToKeystore()
        XCTAssertEqual(saved.deletingLastPathComponent().standardizedFileURL, store.standardizedFileURL)

        for (name, expected) in [("..", "Untitled"), ("", "Untitled"), ("/", "Untitled"),
                                 ("a/b", "b"), ("FILM\n_FTR", "FILM_FTR"),
                                 ("FILM_FTR-1_F_EN-XX_51_2K_20261201_SMPTE_OV", "FILM_FTR-1_F_EN-XX_51_2K_20261201_SMPTE_OV")] {
            XCTAssertEqual(DCPKeyBundle.safePackageName(name), expected, name)
        }
    }

    func testKeyFileBesideThePackageMovesAnotherTitlesFileAsideInsteadOfReplacingIt() throws {
        let out = dir.appendingPathComponent("Out")
        let package = out.appendingPathComponent("FILM_FTR")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        let older = bundle("FILM_FTR", [key(cpl: UUID())])
        let canonical = out.appendingPathComponent("FILM_FTR.dcpdig")
        try Data(older.dcpDigXML().utf8).write(to: canonical)

        let newer = bundle("FILM_FTR", [key(cpl: UUID())])
        let written = try newer.write(besides: package)
        XCTAssertTrue(written.contains(canonical))
        XCTAssertEqual(try DCPKeyBundle.loadAny(from: canonical).keys.map(\.keyHex), newer.keys.map(\.keyHex))
        let aside = out.appendingPathComponent("FILM_FTR_\(older.identityTag).dcpdig")
        XCTAssertEqual(try DCPKeyBundle.loadAny(from: aside).keys.map(\.keyHex), older.keys.map(\.keyHex))

        // Writing the same keys again replaces nothing else.
        _ = try newer.write(besides: package)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path).sorted(),
                       ["FILM_FTR", "FILM_FTR.dcpdig", "FILM_FTR_\(older.identityTag).dcpdig"])
    }

    /// A digest carries no package name: the keystore's file name gives it,
    /// so the CPL id the keystore adds must not become part of it.
    func testStoredCopiesReadBackUnderTheirPackageName() throws {
        let cpl = UUID(), keyID = UUID()
        let first = try bundle("FILM_FTR", [key(keyID, "00112233445566778899aabbccddeeff", cpl: cpl)])
            .saveToKeystore()
        let second = try bundle("FILM_FTR", [key(keyID, "ffeeddccbbaa99887766554433221100", cpl: cpl)])
            .saveToKeystore()
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try DCPKeyBundle.loadAny(from: first).packageName, "FILM_FTR")
        XCTAssertEqual(try DCPKeyBundle.loadAny(from: second).packageName, "FILM_FTR")
        XCTAssertEqual(Set(DCPKeyBundle.allStored().map(\.packageName)), ["FILM_FTR"])
        // A name that merely looks similar is left alone.
        XCTAssertEqual(DCPKeyBundle.packageName(fromStoredStem: "FILM_FTR_OV",
                                                of: bundle("x", [key(cpl: cpl)])), "FILM_FTR_OV")
    }
}
