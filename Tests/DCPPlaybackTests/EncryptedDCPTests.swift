import XCTest
@testable import AlphaSubDCPPlayback

/// End-to-end validation of SMPTE 429-6 decryption against a REAL encrypted DCP
/// (AlphaSub-authored) using its .keys.json content key. Skips when absent (CI).
final class EncryptedDCPTests: XCTestCase {

    /// The picture track of that package, and its sidecar keys.
    private let videoMXF = PrivateFixtures.fixture("short-encrypted-smpte-picture.mxf").path
    private let keysJSON = PrivateFixtures.fixture("short-encrypted-smpte-ov.keys.json").path

    /// The MDIK (picture) content key from the sidecar .keys.json.
    private func pictureKey() throws -> Data {
        let data = try Data(contentsOf: URL(fileURLWithPath: keysJSON))
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let keys = obj["keys"] as! [[String: Any]]
        let mdik = keys.first { ($0["keyType"] as? String) == "MDIK" }!
        return Data(hexString: mdik["keyHex"] as! String)!
    }

    func testDecryptEncryptedPicture() throws {
        guard FileManager.default.fileExists(atPath: keysJSON),
              FileManager.default.fileExists(atPath: videoMXF)
        else { throw XCTSkip("No encrypted DCP + keys on this machine.") }

        let key = try pictureKey()
        XCTAssertEqual(key.count, 16, "AES-128 content key")

        let reader = try MXFPictureReader(url: URL(fileURLWithPath: videoMXF),
                                          pictureKey: key)
        let n = try reader.frameCount()
        XCTAssertGreaterThan(n, 24, "should index the encrypted picture frames")

        // Decrypted frames must be valid J2K codestreams (SOC…EOC).
        for i in [0, n / 2, n - 1] {
            let cs = try reader.codestream(at: i)
            XCTAssertEqual(Array(cs.prefix(2)), [0xFF, 0x4F], "frame \(i) SOC after decrypt")
            XCTAssertEqual(Array(cs.suffix(2)), [0xFF, 0xD9], "frame \(i) EOC after decrypt")
        }

        // And Grok must decode a decrypted frame.
        let decoder = GrokDecoder()
        if decoder.isAvailable {
            let mid = try reader.codestream(at: n / 2)
            let info = try J2KCodestreamInfo(codestream: mid)
            XCTAssertEqual(info.width, 2048)
        }
    }

    /// A wrong key must be caught by the check-value, not produce garbage.
    func testWrongKeyRejected() throws {
        guard FileManager.default.fileExists(atPath: videoMXF) else {
            throw XCTSkip("No encrypted DCP.")
        }
        let wrong = Data(repeating: 0xAB, count: 16)
        let reader = try MXFPictureReader(url: URL(fileURLWithPath: videoMXF),
                                          pictureKey: wrong)
        XCTAssertThrowsError(try reader.codestream(at: 0))
    }
}

private extension Data {
    init?(hexString: String) {
        let s = hexString.hasPrefix("0x") ? String(hexString.dropFirst(2)) : hexString
        guard s.count % 2 == 0 else { return nil }
        var d = Data(capacity: s.count / 2)
        var idx = s.startIndex
        while idx < s.endIndex {
            let next = s.index(idx, offsetBy: 2)
            guard let b = UInt8(s[idx..<next], radix: 16) else { return nil }
            d.append(b); idx = next
        }
        self = d
    }
}
