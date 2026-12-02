import XCTest
import AlphaSubCore
import AlphaSubDCPPlayback
@testable import AlphaSubDCPRead

/// Encrypted essence → playable media, against the real encrypted OV on this
/// machine (skipped elsewhere): keyed JPEG2000 frame decode and asdcp-unwrap
/// audio decryption.
final class EncryptedMediaTests: XCTestCase {

    private let encryptedOV = PrivateFixtures.fixture("short-encrypted-vf-fr")

    private var repoResources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../Sources/AlphaSub/App/Resources").standardized
    }

    override func setUpWithError() throws {
        try XCTSkipIf(!FileManager.default.fileExists(atPath: encryptedOV.path),
                      "encrypted OV not present on this machine")
    }

    /// The encrypted picture MXF indexes and decrypts: frame 0 must come back
    /// as a JPEG2000 codestream (SOC marker) with the right key.
    func testEncryptedPictureFrameDecrypts() throws {
        let result = try DCPPackageReader.read(packageURL: encryptedOV)
        let reel = result.composition.reels[0]
        let picURL = URL(fileURLWithPath: try XCTUnwrap(reel.picture?.filePath))
        let key = try XCTUnwrap(result.contentKey(for: reel.picture))

        let reader = try MXFPictureReader(url: picURL, pictureKey: key)
        XCTAssertGreaterThan(try reader.frameCount(), 0)
        let codestream = try reader.codestream(at: 0)
        // JPEG2000 codestream starts with the SOC marker FF 4F FF 51.
        XCTAssertEqual(Array(codestream.prefix(4)), [0xFF, 0x4F, 0xFF, 0x51],
                       "decrypted frame is not a J2K codestream")
    }

    /// Without the key the same frame must refuse, not return ciphertext.
    func testEncryptedPictureFrameWithoutKeyRefuses() throws {
        let result = try DCPPackageReader.read(packageURL: encryptedOV)
        let picURL = URL(fileURLWithPath:
            try XCTUnwrap(result.composition.reels[0].picture?.filePath))
        let reader = try MXFPictureReader(url: picURL)
        XCTAssertThrowsError(try reader.codestream(at: 0))
    }

    /// Encrypted sound MXF → stereo WAV through the extractor (asdcp-unwrap
    /// decrypt + bundled-ffmpeg downmix).
    func testEncryptedAudioExtracts() throws {
        let unwrap = repoResources.appendingPathComponent("asdcp/asdcp-unwrap").path
        let ffmpeg = repoResources.appendingPathComponent("ffmpeg/ffmpeg").path
        try XCTSkipIf(!FileManager.default.isExecutableFile(atPath: unwrap), "no repo asdcp-unwrap")
        try XCTSkipIf(!FileManager.default.isExecutableFile(atPath: ffmpeg), "no repo ffmpeg")

        let result = try DCPPackageReader.read(packageURL: encryptedOV)
        let extractor = DCPMediaExtractor()
        extractor.contentKeys = result.contentKeys
        extractor.asdcpUnwrapOverride = unwrap
        extractor.ffmpegOverride = ffmpeg
        // Fresh run — don't let a cached WAV from an earlier session pass this.
        try? FileManager.default.removeItem(
            at: DCPMediaExtractor.cacheDirectory(for: result.composition))

        let wav = try extractor.extractAudio(composition: result.composition)
        let size = (try FileManager.default.attributesOfItem(atPath: wav.path)[.size] as? Int) ?? 0
        XCTAssertGreaterThan(size, 10_000_000, "WAV suspiciously small — decrypt likely failed")
        let head = try FileHandle(forReadingFrom: wav).read(upToCount: 12) ?? Data()
        XCTAssertEqual(head.prefix(4), Data("RIFF".utf8))
        // The decrypted temp WAV must not linger next to the cache.
        let leftovers = (try? FileManager.default.contentsOfDirectory(
            atPath: DCPMediaExtractor.cacheDirectory(for: result.composition).path))?
            .filter { $0.hasPrefix("decrypt-") } ?? []
        XCTAssertTrue(leftovers.isEmpty, "decrypted essence left on disk: \(leftovers)")
    }
}
