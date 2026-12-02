import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPWrite
@testable import AlphaSubDCPRead

// MARK: - Encrypting a Version File
//
// "When we make a Version File, we can't encrypt it." The writer refused any
// encryption unless the media was being rewrapped, on the grounds that
// encryption covers ALL essence. That is true of an OV. A VF writes no media at
// all — its picture and sound live in the OV it references — so the rule
// removed a delivery that is entirely ordinary: a subtitle VF with encrypted
// subtitle track files.
//
// What must stay refused is COPY mode, which puts the source picture and sound
// in the package byte for byte. A package advertised as encrypted whose feature
// can be read straight off the drive is a lie about the essence.

final class EncryptedVersionFileTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-vf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        // The encrypted export's durable key copy goes to a keystore inside
        // the scratch folder, never the operator's Application Support.
        DCPKeyBundle.keystoreDirectoryOverride = scratch.appendingPathComponent("DCPKeys")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
        // The encrypted export also writes its key file into the keystore
        // (redirected into the scratch folder above). Sweep it regardless, so
        // no run can leave a "VFTest" package in the key lists both apps show.
        for url in DCPKeyBundle.storedFiles(forPackage: "VFTest") {
            try? FileManager.default.removeItem(at: url)
        }
        DCPKeyBundle.keystoreDirectoryOverride = nil
    }

    private func track() -> Track {
        var t = Track(name: "EN", language: LanguageCode("en"))
        t.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                                endTime: Timecode.fromSeconds(2, frameRate: .fps24),
                                textBlocks: [TextBlock(plainText: "Hello")])]
        return t
    }

    /// An OV as the reader hands one over. `encryptedMedia` gives its picture
    /// and sound KeyIds, as a KDM-locked package would have.
    private func sourceOV(encryptedMedia: Bool) -> (DCPComposition, [UUID: String]) {
        var picture = DCPAssetRef(kind: .picture, editRateNum: 24,
                                  intrinsicDuration: 48, duration: 48)
        picture.frameRateRaw = "24 1"
        picture.aspectRaw = "2048 858"
        picture.hashB64 = "Houan/+cVAEaIgSUTv1qWl6jLxo="
        var sound = DCPAssetRef(kind: .sound, editRateNum: 24,
                                intrinsicDuration: 48, duration: 48)
        sound.hashB64 = "Houan/+cVAEaIgSUTv1qWl6jLxo="

        var keys: [UUID: String] = [:]
        if encryptedMedia {
            let pictureKey = UUID(), soundKey = UUID()
            picture.keyID = pictureKey
            sound.keyID = soundKey
            keys[pictureKey] = String(repeating: "a1", count: 16)
            keys[soundKey] = String(repeating: "b2", count: 16)
        }

        var ov = DCPComposition(standard: .smpte, title: "OV", editRateNum: 24, editRateDen: 1)
        ov.reels = [DCPReel(picture: picture, sound: sound)]
        return (ov, keys)
    }

    private func request(mediaMode: DCPPackageWriter.MediaMode,
                         encrypt: Bool,
                         source: DCPComposition?,
                         sourceKeys: [UUID: String] = [:]) -> DCPPackageWriter.Request {
        var r = DCPPackageWriter.Request(
            packageName: "VFTest", standard: .smpte,
            sourceComposition: source,
            mediaMode: mediaMode,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "VFTest",
                reels: [DCPPackageWriter.ReelSubtitles(track: track())])],
            frameRate: .fps24,
            metadata: DCPPackageWriter.CompositionMetadata(
                fullContentTitle: "T", pictureWidth: 2048, pictureHeight: 858),
            encrypt: encrypt)
        r.sourceContentKeys = sourceKeys
        return r
    }

    // MARK: The change

    func testAVersionFileCanBeEncrypted() throws {
        let (ov, keys) = sourceOV(encryptedMedia: true)
        let result = try DCPPackageWriter.write(
            request(mediaMode: .reference, encrypt: true, source: ov, sourceKeys: keys),
            into: scratch)
        XCTAssertFalse(result.contentKeys.isEmpty,
                       "an encrypted VF must produce at least its subtitle key")
    }

    /// The key bundle has to describe every encrypted asset the CPL REFERENCES,
    /// not just the ones this package wrote — a KDM issued from it must unlock
    /// the picture too, and those keys only exist in the source package.
    func testTheKeyBundleCarriesTheReferencedOVKeys() throws {
        let (ov, keys) = sourceOV(encryptedMedia: true)
        let result = try DCPPackageWriter.write(
            request(mediaMode: .reference, encrypt: true, source: ov, sourceKeys: keys),
            into: scratch)

        let bundle = try XCTUnwrap(
            FileManager.default.subpaths(atPath: scratch.path)?
                .first { $0.hasSuffix(".dcpdig") || $0.hasSuffix(".keys.json") },
            "an encrypted export writes a key file beside the package")
        let text = try String(contentsOf: scratch.appendingPathComponent(bundle), encoding: .utf8)
        for keyID in keys.keys {
            XCTAssertTrue(text.lowercased().contains(keyID.uuidString.lowercased()),
                          "the OV's \(keyID) is referenced by this CPL and missing from its key file")
        }
        XCTAssertFalse(result.warnings.contains { $0.contains("aren't loaded") })
    }

    /// Loaded keys are the operator's to supply; without them the package is
    /// still written, but the omission is stated rather than discovered when a
    /// KDM fails to unlock the picture.
    func testAnUnkeyedEncryptedOVIsReported() throws {
        let (ov, _) = sourceOV(encryptedMedia: true)
        let result = try DCPPackageWriter.write(
            request(mediaMode: .reference, encrypt: true, source: ov),
            into: scratch)
        XCTAssertTrue(result.warnings.contains { $0.contains("aren't loaded") },
                      "silently shipping a key file that cannot unlock the picture is the fault")
    }

    /// A VF over a PLAINTEXT OV encrypts its own subtitles; the referenced
    /// media stays as the OV has it, and that is said out loud.
    func testAVersionFileOverAPlaintextOVSaysWhatIsNotEncrypted() throws {
        let (ov, _) = sourceOV(encryptedMedia: false)
        let result = try DCPPackageWriter.write(
            request(mediaMode: .reference, encrypt: true, source: ov),
            into: scratch)
        XCTAssertTrue(result.warnings.contains { $0.contains("stay in the clear") },
                      "an operator must not assume 'encrypted' covered the feature")
    }

    // MARK: What stays refused

    func testCopyModeStillRefusesEncryption() {
        let (ov, _) = sourceOV(encryptedMedia: false)
        XCTAssertThrowsError(
            try DCPPackageWriter.write(
                request(mediaMode: .copy, encrypt: true, source: ov), into: scratch)
        ) { error in
            XCTAssertTrue("\(error)".contains("encryptionRequiresRewrap")
                          || error.localizedDescription.contains("rewrap"),
                          "copy mode ships the source essence unencrypted: \(error)")
        }
    }

    func testRewrapIsUnaffected() throws {
        let (ov, _) = sourceOV(encryptedMedia: false)
        // The refs carry no file on disk, so the rewrap pass has nothing to do
        // and says so — what matters is that the guard let it through and the
        // package was written.
        let result = try DCPPackageWriter.write(
            request(mediaMode: .rewrap, encrypt: true, source: ov), into: scratch)
        XCTAssertFalse(result.contentKeys.isEmpty,
                       "rewrap must never be refused for encrypting")
    }
}
