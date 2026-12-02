import XCTest
import AlphaSubCore
@testable import AlphaSubDCPWrite

// MARK: - Rewrapping essence that is already encrypted
//
// The fault: exporting a package built on an encrypted OV, with media mode
// "rewrap", died with
//
//     MXF writing failed: ReadFrame: The given buffer is too small.
//
// Reading an encrypted 429-6 track file with no decryption context hands back
// the ciphertext triplet — IV, check value, padded essence — which does not fit
// a frame buffer sized for the plaintext. The message named the buffer, so the
// missing key was invisible; the package that exposed it had one reel replaced
// with plaintext essence, so the export got partway through before failing on
// the first reel that was still encrypted.
//
// Self-contained: writes its own encrypted sound MXF rather than depending on
// a package that happens to be on one machine.

final class EncryptedRewrapTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-rewrap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// One second of encrypted 5.1 silence.
    private func writeEncryptedSource() throws -> (url: URL, crypto: SMPTEMXFWriter.Crypto) {
        let crypto = SMPTEMXFWriter.Crypto.random()
        let url = scratch.appendingPathComponent("source_audio.mxf")
        _ = try SMPTEMXFWriter.writeSilence(channels: 6,
                                            editRateNum: 24,
                                            durationFrames: 24,
                                            interOpLabels: false,
                                            assetUUID: UUID(),
                                            crypto: crypto,
                                            to: url)
        return (url, crypto)
    }

    func testRewrappingEncryptedSoundWithItsKeySucceeds() throws {
        let (source, crypto) = try writeEncryptedSource()
        let out = scratch.appendingPathComponent("rewrapped.mxf")

        _ = try SMPTEMXFWriter.rewrap(source: source, to: out,
                                      newAssetUUID: UUID(),
                                      interOpLabels: false,
                                      sourceKeyHex: crypto.keyHex) { _, _ in true }

        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
        let data = try Data(contentsOf: out)
        XCTAssertGreaterThan(data.count, 100_000, "rewrapped file has no essence in it")
        // The source is digital SILENCE, so decrypted essence is a run of
        // zeros and ciphertext is high entropy. Without a decryption context
        // the reader hands back the ciphertext triplet, and a buffer with
        // headroom would happily write it — a file that exists, is the right
        // size, and contains noise. This is the assertion that tells the two
        // apart.
        let zeros = data.reduce(0) { $0 + ($1 == 0 ? 1 : 0) }
        XCTAssertGreaterThan(Double(zeros) / Double(data.count), 0.9,
                             "essence is not silence — the source was copied without being decrypted")
    }

    /// Re-keying: decrypt with the source's key on the way in, encrypt with a
    /// new one on the way out. Both contexts live at once, which is the case
    /// the single-context design could not express at all.
    func testRewrappingEncryptedSoundCanRekeyIt() throws {
        let (source, crypto) = try writeEncryptedSource()
        let out = scratch.appendingPathComponent("rekeyed.mxf")

        _ = try SMPTEMXFWriter.rewrap(source: source, to: out,
                                      newAssetUUID: UUID(),
                                      interOpLabels: false,
                                      crypto: .random(),
                                      sourceKeyHex: crypto.keyHex) { _, _ in true }

        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
    }

    /// Without the key the rewrap must say THAT, not "the given buffer is too
    /// small" — the whole point of the fix is that the message names the fault.
    func testRewrappingEncryptedSoundWithoutItsKeySaysSo() throws {
        let (source, _) = try writeEncryptedSource()
        let out = scratch.appendingPathComponent("nokey.mxf")

        XCTAssertThrowsError(
            try SMPTEMXFWriter.rewrap(source: source, to: out,
                                      newAssetUUID: UUID(),
                                      interOpLabels: false) { _, _ in true }
        ) { error in
            let text = error.localizedDescription.lowercased()
            XCTAssertTrue(text.contains("content key"),
                          "unhelpful message for a missing key: \(error.localizedDescription)")
        }
    }

    /// The plaintext path must be untouched by all of this.
    func testRewrappingPlaintextSoundStillWorks() throws {
        let source = scratch.appendingPathComponent("plain_audio.mxf")
        _ = try SMPTEMXFWriter.writeSilence(channels: 6,
                                            editRateNum: 24,
                                            durationFrames: 24,
                                            interOpLabels: false,
                                            assetUUID: UUID(),
                                            to: source)
        let out = scratch.appendingPathComponent("plain_rewrapped.mxf")
        _ = try SMPTEMXFWriter.rewrap(source: source, to: out,
                                      newAssetUUID: UUID(),
                                      interOpLabels: false) { _, _ in true }
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
    }

    /// Widening to the Bv2.1 16-slot container has the same read side, and had
    /// the same fault.
    func testWideningAnEncryptedSoundTrackWithItsKeySucceeds() throws {
        let (source, crypto) = try writeEncryptedSource()
        let out = scratch.appendingPathComponent("widened.mxf")

        _ = try SMPTEMXFWriter.relayChannels(source: source, to: out,
                                             newAssetUUID: UUID(),
                                             targetChannels: 16,
                                             interOpLabels: false,
                                             sourceKeyHex: crypto.keyHex) { _, _ in true }

        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
    }
}
