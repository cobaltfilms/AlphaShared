import Foundation
import CommonCrypto

// MARK: - SMPTE 429-6 encrypted-essence decryption
//
// A KDM-encrypted DCP wraps each essence frame in a "Cryptographic Framework"
// triplet (SMPTE 429-6): the plaintext essence element is replaced by an
// Encrypted KLV whose value is
//
//   BER + ContextID(16)  BER + PlaintextOffset(8)  BER + SourceKey(16)
//   BER + SourceLength(8) BER + ESV
//
// where SourceKey is the ORIGINAL essence element UL (byte[12] = 0x15 picture,
// 0x16 sound, 0x17 data/subtitle) and ESV = IV(16) ‖ AES-128-CBC( CheckValue(16)
// ‖ source ‖ padding ). CheckValue is the constant "CHUKCHUKCHUKCHUK". Cinema
// content uses PlaintextOffset = 0 (the whole frame is encrypted).
//
// Given the 16-byte AES content key (from a .keys.json / .dcpdig, or a KDM
// decrypted with our signer key), this recovers the original codestream/XML.
// Validated byte-for-byte against a real AlphaSub-authored encrypted DCP.

public enum DCPEssenceDecryptor {

    /// The 16-byte EKLV check value: ASCII "CHUKCHUKCHUKCHUK".
    static let checkValue = Data([0x43, 0x48, 0x55, 0x4b, 0x43, 0x48, 0x55, 0x4b,
                                  0x43, 0x48, 0x55, 0x4b, 0x43, 0x48, 0x55, 0x4b])

    public enum EssenceKind: UInt8 { case picture = 0x15, sound = 0x16, data = 0x17 }

    public enum DecryptError: LocalizedError {
        case malformedTriplet
        case checkValueMismatch
        case aesFailed(Int32)
        case badKey
        public var errorDescription: String? {
            switch self {
            case .malformedTriplet:  return "Malformed SMPTE 429-6 encrypted triplet."
            case .checkValueMismatch: return "Decryption failed — wrong content key (check value mismatch)."
            case .aesFailed(let s):  return "AES decryption failed (\(s))."
            case .badKey:            return "The content key is not a valid AES-128 key."
            }
        }
    }

    /// A parsed 429-6 encrypted triplet (header fields + the ESV blob).
    public struct Triplet: Sendable {
        public let plaintextOffset: Int
        public let sourceKey: Data       // 16-byte original essence element UL
        public let sourceLength: Int
        public let esv: Data
        /// Essence kind from SourceKey byte 12 (0x15 picture, 0x16 sound, …).
        public var kind: UInt8 { sourceKey.count > 12 ? sourceKey[sourceKey.startIndex + 12] : 0 }
    }

    /// True if `value` (a KLV essence-element value) is an encrypted triplet
    /// whose source is the given essence kind (peek is enough).
    public static func isEncryptedFrame(_ value: Data, kind: EssenceKind) -> Bool {
        guard let t = parseTriplet(value, headerOnly: true) else { return false }
        return t.kind == kind.rawValue
    }

    /// Parses the triplet header (and, unless `headerOnly`, the ESV).
    public static func parseTriplet(_ value: Data, headerOnly: Bool = false) -> Triplet? {
        guard let layout = tripletLayout(value) else { return nil }
        let esv: Data
        if headerOnly {
            esv = Data()
        } else {
            guard value.distance(from: layout.esvStart, to: value.endIndex) >= layout.esvLength else {
                return nil
            }
            esv = value.subdata(in: layout.esvStart..<value.index(layout.esvStart, offsetBy: layout.esvLength))
        }
        return Triplet(plaintextOffset: layout.plaintextOffset, sourceKey: layout.sourceKey,
                       sourceLength: layout.sourceLength, esv: esv)
    }

    /// The triplet header fields and where the ESV starts in `value` (an
    /// index of `value`) — the ESV itself may lie beyond a truncated peek.
    private static func tripletLayout(_ value: Data)
        -> (plaintextOffset: Int, sourceKey: Data, sourceLength: Int, esvStart: Data.Index, esvLength: Int)? {
        var o = value.startIndex
        let end = value.endIndex
        func ber() -> Int? {
            guard o < end else { return nil }
            let first = value[o]; o = value.index(after: o)
            if first < 0x80 { return Int(first) }
            let count = Int(first & 0x7F)
            guard count > 0, count <= 8, value.distance(from: o, to: end) >= count else { return nil }
            var v = 0
            for _ in 0..<count { v = (v << 8) | Int(value[o]); o = value.index(after: o) }
            // Eight bytes shift into the sign bit: a negative length became a
            // reversed range and a crash (security review 2026-12-01, L6).
            return v >= 0 ? v : nil
        }
        func bytes(_ n: Int) -> Data? {
            guard n >= 0, value.distance(from: o, to: end) >= n else { return nil }
            let sub = value.subdata(in: o..<value.index(o, offsetBy: n))
            o = value.index(o, offsetBy: n)
            return sub
        }
        func beUInt(_ n: Int) -> Int? {
            // 429-6 states these as 8-byte unsigned values; one past Int.max
            // used to come back negative.
            guard n <= 8, let b = bytes(n) else { return nil }
            let v = b.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            return v <= UInt64(Int.max) ? Int(v) : nil
        }

        guard let cidLen = ber(), cidLen == 16, bytes(16) != nil else { return nil }
        guard let poLen = ber(), let po = beUInt(poLen) else { return nil }
        guard let skLen = ber(), skLen == 16, let sk = bytes(16) else { return nil }
        guard let slLen = ber(), let sl = beUInt(slLen) else { return nil }
        guard let esvLen = ber() else { return nil }
        return (po, sk, sl, o, esvLen)
    }

    /// Decrypts a triplet's ESV with the 16-byte AES content key → the original
    /// source essence bytes.
    public static func decrypt(triplet: Triplet, key: Data) throws -> Data {
        guard key.count == 16 else { throw DecryptError.badKey }
        guard triplet.plaintextOffset == 0, triplet.esv.count >= 32,
              (triplet.esv.count - 16) % 16 == 0 else { throw DecryptError.malformedTriplet }
        let iv = triplet.esv.prefix(16)
        let ct = triplet.esv.suffix(from: triplet.esv.index(triplet.esv.startIndex, offsetBy: 16))
        let plain = try aesCBCDecryptNoPadding(Data(ct), key: key, iv: Data(iv))
        guard triplet.sourceLength >= 0, triplet.sourceLength <= plain.count - 16,
              plain.prefix(16) == checkValue else { throw DecryptError.checkValueMismatch }
        let start = plain.index(plain.startIndex, offsetBy: 16)
        return plain.subdata(in: start..<plain.index(start, offsetBy: triplet.sourceLength))
    }

    /// Convenience: parse + decrypt an encrypted essence-element value.
    public static func decryptFrame(_ value: Data, key: Data) throws -> Data {
        guard let t = parseTriplet(value) else { throw DecryptError.malformedTriplet }
        return try decrypt(triplet: t, key: key)
    }

    // MARK: Which of two keys is the right one

    /// Whether `key` is the content key of the encrypted track file at `url`:
    /// true when it decrypts the file's first encrypted triplet to the
    /// check value, false when it does not, nil when the file cannot answer
    /// (unreadable, not an MXF, no encrypted triplet near its start).
    ///
    /// The check value is 16 known bytes encrypted under the content key
    /// ahead of every frame, so a wrong key fails it except with
    /// probability 2⁻¹²⁸. Reading one triplet's first 64 bytes is enough —
    /// this is how two key files that disagree about a KeyId are settled
    /// (security review 2026-12-02, M-1) instead of by which one a directory
    /// listing happened to return first.
    public static func keyOpens(fileAt url: URL, key: Data) -> Bool? {
        guard let head = firstEncryptedTripletHead(in: url) else { return nil }
        return checkValueMatches(tripletHead: head, key: key)
    }

    /// How many KLV items `firstEncryptedTripletHead` walks before giving up.
    /// Real track files reach their first frame within a handful (partition
    /// pack, header metadata, index); a file that needs more cannot answer,
    /// and a conflict about its key is then reported, not settled.
    public static let defaultScanLimit = 20_000

    /// The first bytes of the first 429-6 encrypted triplet's value in the
    /// MXF at `url` — header, IV and the encrypted check value. Walks the KLV
    /// structure from the start and gives up after `maxKLVs` items.
    public static func firstEncryptedTripletHead(in url: URL, maxKLVs: Int = defaultScanLimit) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var offset: UInt64 = 0
        for _ in 0..<maxKLVs {
            guard (try? handle.seek(toOffset: offset)) != nil,
                  let raw = try? handle.read(upToCount: 25) else { return nil }
            let head = [UInt8](raw)
            guard head.count >= 17, Array(head[0..<4]) == [0x06, 0x0E, 0x2B, 0x34] else { return nil }
            let first = head[16]
            var length: UInt64 = 0
            var berSize = 1
            if first < 0x80 {
                length = UInt64(first)
            } else {
                let n = Int(first & 0x7F)
                guard n >= 1, n <= 8, head.count >= 17 + n else { return nil }
                for i in 0..<n { length = (length << 8) | UInt64(head[17 + i]) }
                berSize = 1 + n
            }
            let valueStart = offset + 16 + UInt64(berSize)
            if isEncryptedTripletKey(head) {
                guard (try? handle.seek(toOffset: valueStart)) != nil,
                      let value = try? handle.read(upToCount: Int(min(length, 512))) else { return nil }
                return Data(value)
            }
            let (next, overflow) = valueStart.addingReportingOverflow(length)
            guard !overflow else { return nil }
            offset = next
        }
        return nil
    }

    /// ST 429-6 encrypted triplet key (asdcplib's "CryptEssence"),
    /// 06.0e.2b.34.02.04.01.__.0d.01.03.01.02.7e.__.__, compared without the
    /// registry-version and trailing bytes.
    private static func isEncryptedTripletKey(_ key: [UInt8]) -> Bool {
        key.count >= 16
            && key[4] == 0x02 && key[5] == 0x04 && key[6] == 0x01
            && Array(key[8..<14]) == [0x0D, 0x01, 0x03, 0x01, 0x02, 0x7E]
    }

    /// Decrypts the first cipher block of a triplet with `key` and compares
    /// it with the check value. nil when `head` is not a triplet long enough
    /// to hold an IV and one block.
    public static func checkValueMatches(tripletHead head: Data, key: Data) -> Bool? {
        guard key.count == 16, let layout = tripletLayout(head),
              layout.esvLength >= 32,
              head.distance(from: layout.esvStart, to: head.endIndex) >= 32 else { return nil }
        let iv = head.subdata(in: layout.esvStart..<head.index(layout.esvStart, offsetBy: 16))
        let block = head.subdata(in: head.index(layout.esvStart, offsetBy: 16)..<head.index(layout.esvStart, offsetBy: 32))
        guard let plain = try? aesCBCDecryptNoPadding(block, key: key, iv: iv) else { return nil }
        return plain.prefix(16) == checkValue
    }

    // MARK: AES-128-CBC (no padding; asdcplib uses a custom zero-marker pad)

    static func aesCBCDecryptNoPadding(_ data: Data, key: Data, iv: Data) throws -> Data {
        let outCapacity = data.count + kCCBlockSizeAES128
        var out = Data(count: outCapacity)
        var moved = 0
        let status: Int32 = out.withUnsafeMutableBytes { op in
            data.withUnsafeBytes { ip in
                key.withUnsafeBytes { kp in
                    iv.withUnsafeBytes { vp in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                                0,   // CBC, NO PKCS7 padding
                                kp.baseAddress, key.count,
                                vp.baseAddress,
                                ip.baseAddress, data.count,
                                op.baseAddress, outCapacity, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw DecryptError.aesFailed(status) }
        out.removeSubrange(moved..<out.count)
        return out
    }
}
