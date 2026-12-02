import XCTest
import AlphaSubCore
import AlphaSubDCPPlayback
@testable import AlphaSubDCPRead

/// SMPTE 429-6 encrypted-essence import: .dcpdig key parsing + decrypting the
/// timed-text MXF on read. The fixtures (`encrypted_dcp/` in
/// ALPHASHARED_PRIVATE_SAMPLES) come from a real encrypted OV and are not
/// distributed: they hold its content keys.
final class EncryptedImportTests: XCTestCase {

    private var samplesDir: URL { PrivateFixtures.sample("encrypted_dcp") }
    private var mxfURL: URL { samplesDir.appendingPathComponent("encrypted_sub.mxf") }
    private var digURL: URL { samplesDir.appendingPathComponent("test.dcpdig") }

    override func setUpWithError() throws {
        try XCTSkipIf(!FileManager.default.fileExists(atPath: mxfURL.path),
                      PrivateFixtures.skipMessage("encrypted_dcp/encrypted_sub.mxf",
                                                  in: PrivateFixtures.samplesVariable))
    }

    func testDCPDigParsesAllThreeKeyTypes() throws {
        let bundle = try DCPKeyBundle.loadAny(from: digURL)
        XCTAssertEqual(bundle.keys.count, 3)
        XCTAssertNotNil(bundle.firstAESKey(keyType: "MDIK"))
        XCTAssertNotNil(bundle.firstAESKey(keyType: "MDAK"))
        XCTAssertNotNil(bundle.firstAESKey(keyType: "MDSK"))
        // KeyId-based resolution (what the CPL references), by the urn form.
        let mdsk = try XCTUnwrap(bundle.keys.first { $0.keyType == "MDSK" })
        XCTAssertTrue(mdsk.keyID.hasPrefix("urn:uuid:"))
        XCTAssertEqual(bundle.aesKey(forKeyID: mdsk.keyID),
                       bundle.firstAESKey(keyType: "MDSK"))
    }

    func testEncryptedSubtitleMXFDecryptsToXML() throws {
        let bundle = try DCPKeyBundle.loadAny(from: digURL)
        let key = try XCTUnwrap(bundle.firstAESKey(keyType: "MDSK"))
        let xml = try MXFKLVReader.extractSubtitleXML(from: mxfURL, contentKey: key)
        let text = try XCTUnwrap(String(data: xml, encoding: .utf8))
        XCTAssertTrue(text.contains("SubtitleReel"), "decrypted payload is not 428-7 XML")
        XCTAssertTrue(text.contains("<Subtitle "), "no subtitle cues in decrypted XML")
    }

    /// The whole standalone-MXF import in two calls: unwrap, then parse. This
    /// is what "Import Subtitles…" does with a bare subtitle MXF, and the only
    /// part of it that is not AppKit.
    func testUnwrappedSubtitleMXFParsesIntoATrack() throws {
        let bundle = try DCPKeyBundle.loadAny(from: digURL)
        let key = try XCTUnwrap(bundle.firstAESKey(keyType: "MDSK"))
        let xml = try MXFKLVReader.extractSubtitleXML(from: mxfURL, contentKey: key)
        let tracks = try DCPPackageReader.subtitleTracks(fromXML: xml)
        let track = try XCTUnwrap(tracks.first)
        XCTAssertGreaterThan(track.subtitles.count, 0)
        XCTAssertNotNil(track.frameRate, "a DCP declares its edit rate; no rate prompt should be needed")
    }

    /// Trying keys until one fits is how a standalone MXF gets unlocked — it
    /// carries no CPL, so there is no key ID to look up. A wrong key must fail
    /// cleanly rather than yielding plausible garbage.
    func testWrongKeysAreRejectedSoTryingThemIsSafe() throws {
        let bundle = try DCPKeyBundle.loadAny(from: digURL)
        let picture = try XCTUnwrap(bundle.firstAESKey(keyType: "MDIK"))
        XCTAssertNil(try? MXFKLVReader.extractSubtitleXML(from: mxfURL, contentKey: picture))
        let subtitle = try XCTUnwrap(bundle.firstAESKey(keyType: "MDSK"))
        XCTAssertNotNil(try? MXFKLVReader.extractSubtitleXML(from: mxfURL, contentKey: subtitle))
    }

    func testEncryptedSubtitleMXFWithoutKeyThrowsEncrypted() {
        XCTAssertThrowsError(try MXFKLVReader.extractSubtitleXML(from: mxfURL)) { error in
            guard case MXFKLVReader.KLVError.encrypted = error else {
                return XCTFail("expected .encrypted, got \(error)")
            }
        }
    }

    func testEncryptedSubtitleMXFWithWrongKeyThrowsCheckValue() {
        let wrongKey = Data(repeating: 0xAB, count: 16)
        XCTAssertThrowsError(try MXFKLVReader.extractSubtitleXML(from: mxfURL, contentKey: wrongKey)) { error in
            guard case DCPEssenceDecryptor.DecryptError.checkValueMismatch = error else {
                return XCTFail("expected checkValueMismatch, got \(error)")
            }
        }
    }

    // MARK: Full encrypted package (private fixture, sibling .dcpdig)

    private let encryptedOV = PrivateFixtures.fixture("short-encrypted-vf-fr")

    /// The sibling `<package>.dcpdig` must be discovered automatically: keys
    /// resolve, the subtitle track decrypts and imports, no throw.
    func testEncryptedPackageOpensViaSiblingDCPDig() throws {
        try XCTSkipIf(!FileManager.default.fileExists(atPath: encryptedOV.path),
                      "encrypted OV not present on this machine")
        let result = try DCPPackageReader.read(packageURL: encryptedOV)
        XCTAssertEqual(result.contentKeys.count, 3, "picture+sound+subtitle keys expected")
        XCTAssertEqual(result.tracks.count, 1, "encrypted subtitle track should import")
        XCTAssertGreaterThan(result.tracks.first?.subtitles.count ?? 0, 0)
        // Every encrypted asset's key must resolve through the convenience.
        let reel = result.composition.reels[0]
        XCTAssertNotNil(result.contentKey(for: reel.picture))
        XCTAssertNotNil(result.contentKey(for: reel.sound))
        XCTAssertNotNil(result.contentKey(for: reel.subtitle))
    }

    /// Same package via an explicit bundle (the unlock-prompt path).
    func testEncryptedPackageOpensViaExplicitBundle() throws {
        try XCTSkipIf(!FileManager.default.fileExists(atPath: encryptedOV.path),
                      "encrypted OV not present on this machine")
        let bundle = try DCPKeyBundle.loadAny(from: digURL)
        let result = try DCPPackageReader.read(packageURL: encryptedOV, keyBundle: bundle)
        XCTAssertEqual(result.contentKeys.count, 3)
        XCTAssertEqual(result.tracks.count, 1)
    }
}
