import Foundation
import AlphaSubDCPPlayback

// MARK: - Minimal MXF KLV reader
//
// SMPTE 429-5 wraps the 428-7 subtitle XML as ONE clip-wrapped essence
// element inside an MXF — the simplest possible MXF profile. Reading it
// back needs no MXF library: walk the KLV triplets (16-byte SMPTE UL key +
// BER length + value) and find the value that is the XML document. Fonts
// ride along as ancillary resources; the importer doesn't need them (DCP
// fonts aren't used for editing), so they are skipped.
//
// Encrypted (SMPTE 429-6) timed text wraps the same XML in an encrypted
// triplet instead; with the 16-byte MDSK content key those are decrypted
// in place via DCPEssenceDecryptor.
//
// Values can be large; the file is walked with a FileHandle, peeking only
// the first bytes of each value and seeking past non-candidates.

public enum MXFKLVReader {

    public enum KLVError: LocalizedError {
        case notMXF
        case noSubtitlePayload
        case encrypted
        case malformed(String)

        public var errorDescription: String? {
            switch self {
            case .notMXF:
                return String(localized: "This file is not an MXF (no KLV structure found).")
            case .noSubtitlePayload:
                return String(localized: "No subtitle XML found inside the MXF. If the DCP is encrypted, decrypt it first — encrypted packages are not supported yet.")
            case .encrypted:
                return String(localized: "The subtitle MXF is encrypted and no content key was provided.")
            case .malformed(let m):
                return String(localized: "The MXF is malformed: \(m)")
            }
        }
    }

    /// All SMPTE ULs start with this prefix.
    private static let ulPrefix: [UInt8] = [0x06, 0x0E, 0x2B, 0x34]

    /// The 428-7 document plus every ancillary essence clip (fonts, PNGs) a
    /// 429-5 MXF carries — what a timed-text rewrap needs. Passthrough copy
    /// keeps the source's asset identity; a rewrap needs the resources to
    /// build a new container around the same document.
    public struct TimedTextResources: Sendable, Equatable {
        public var xml: Data
        /// Ancillary clips in FILE order — the order the descriptor's
        /// resource list follows, so they pair with the document's
        /// LoadFont/Image references in document order.
        public var ancillaries: [Data]
    }

    /// 429-5 ancillary-resource clips (fonts, PNGs) carry the resource
    /// essence UL `…0d.01.05.09…` at bytes 8–11. Writers disagree on the
    /// key's registry bytes upstream of it (asdcplib emits `01 01 01 0c`,
    /// easyDCP `01 02 01 0c`), so the match is on the item designator alone.
    private static func isAncillaryResourceKey(_ key: Data) -> Bool {
        key.count == 16
            && key[key.startIndex + 8] == 0x0D && key[key.startIndex + 9] == 0x01
            && key[key.startIndex + 10] == 0x05 && key[key.startIndex + 11] == 0x09
    }

    /// True when `value` is an encrypted triplet whose SourceKey is an
    /// ancillary resource — a font or a PNG inside an encrypted track file.
    private static func isEncryptedAncillaryFrame(_ value: Data) -> Bool {
        guard let triplet = DCPEssenceDecryptor.parseTriplet(value, headerOnly: true) else {
            return false
        }
        return isAncillaryResourceKey(triplet.sourceKey)
    }

    /// Extracts the subtitle document AND its ancillary resources.
    /// `contentKey` — 16-byte AES MDSK for a 429-6 encrypted track; nil for
    /// plaintext.
    public static func extractTimedTextResources(from url: URL, contentKey: Data? = nil) throws -> TimedTextResources {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw KLVError.malformed("cannot open file")
        }
        defer { try? handle.close() }

        guard let first = try handle.read(upToCount: 4), Array(first) == ulPrefix else {
            throw KLVError.notMXF
        }
        try handle.seek(toOffset: 0)

        var xml: Data? = nil
        var ancillaries: [Data] = []
        var sawEncrypted = false
        while true {
            guard let keyData = try handle.read(upToCount: 16), keyData.count == 16 else {
                break   // clean EOF
            }
            guard Array(keyData.prefix(4)) == ulPrefix else {
                throw KLVError.malformed("lost KLV sync at offset \(try handle.offset() - 16)")
            }
            let length = try readBERLength(handle)
            let valueStart = try handle.offset()
            guard length < 64 * 1024 * 1024 else {
                throw KLVError.malformed("essence clip larger than a timed-text resource can be")
            }

            // Candidates are recognised by their value head (XML document,
            // 429-6 triplet) or, for plaintext ancillary clips, by the key —
            // everything else (partition packs, header metadata, KLV fill) is
            // stepped over by its declared length.
            let peekCount = Int(min(length, 512))
            let peek = try handle.read(upToCount: peekCount) ?? Data()
            if isSubtitleXMLHead(peek) {
                try handle.seek(toOffset: valueStart)
                guard let value = try handle.read(upToCount: Int(length)),
                      value.count == Int(length) else {
                    throw KLVError.malformed("truncated subtitle essence")
                }
                if xml == nil { xml = trimTrailingPadding(value) }
                continue
            }
            // An encrypted asset wraps EVERY clip in a 429-6 triplet, and the
            // clip's real identity is the triplet's SourceKey — not the outer
            // KLV key, which is the crypto UL for all of them. Matching only
            // `kind: .data` therefore found the document and dropped the FONT,
            // whose SourceKey carries the ancillary designator (…0d.01.05.09…)
            // rather than the data-essence byte. A rewrap of an encrypted
            // timed-text asset lost its font that way, and the coverage audit
            // could not see the font it was meant to check.
            if DCPEssenceDecryptor.isEncryptedFrame(peek, kind: .data)
                || isEncryptedAncillaryFrame(peek) {
                sawEncrypted = true
                if let key = contentKey {
                    try handle.seek(toOffset: valueStart)
                    guard let value = try handle.read(upToCount: Int(length)),
                          value.count == Int(length) else {
                        throw KLVError.malformed("truncated encrypted subtitle essence")
                    }
                    let plain = try DCPEssenceDecryptor.decryptFrame(value, key: key)
                    if xml == nil, isSubtitleXMLHead(plain.prefix(512)) {
                        xml = trimTrailingPadding(plain)
                    } else {
                        ancillaries.append(trimTrailingPadding(plain))
                    }
                    continue
                }
            } else if isAncillaryResourceKey(keyData) {
                try handle.seek(toOffset: valueStart)
                guard let value = try handle.read(upToCount: Int(length)),
                      value.count == Int(length) else {
                    throw KLVError.malformed("truncated ancillary essence")
                }
                ancillaries.append(trimTrailingPadding(value))
                continue
            }
            try handle.seek(toOffset: valueStart + length)
        }
        guard let xml else {
            throw sawEncrypted && contentKey == nil ? KLVError.encrypted : KLVError.noSubtitlePayload
        }
        return TimedTextResources(xml: xml, ancillaries: ancillaries)
    }

    /// Extracts the SMPTE 428-7 subtitle XML from a 429-5 timed-text MXF.
    /// `contentKey` — 16-byte AES MDSK for a 429-6 encrypted track; nil for
    /// plaintext.
    public static func extractSubtitleXML(from url: URL, contentKey: Data? = nil) throws -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw KLVError.malformed("cannot open file")
        }
        defer { try? handle.close() }

        // First key must be a SMPTE UL (the header partition pack).
        guard let first = try handle.read(upToCount: 4), Array(first) == ulPrefix else {
            throw KLVError.notMXF
        }
        try handle.seek(toOffset: 0)

        var sawEncrypted = false
        while true {
            guard let keyData = try handle.read(upToCount: 16), keyData.count == 16 else {
                break   // clean EOF
            }
            guard Array(keyData.prefix(4)) == ulPrefix else {
                throw KLVError.malformed("lost KLV sync at offset \(try handle.offset() - 16)")
            }
            let length = try readBERLength(handle)

            // Peek the head of the value: is this the subtitle XML?
            let peekCount = Int(min(length, 512))
            let valueStart = try handle.offset()
            let peek = try handle.read(upToCount: peekCount) ?? Data()
            if isSubtitleXMLHead(peek) {
                // Read the full value (XML clips are at most a few MB).
                try handle.seek(toOffset: valueStart)
                guard length < 64 * 1024 * 1024,
                      let value = try handle.read(upToCount: Int(length)), value.count == Int(length) else {
                    throw KLVError.malformed("truncated subtitle essence")
                }
                return trimTrailingPadding(value)
            }
            // SMPTE 429-6 encrypted triplet whose SourceKey says data/timed
            // text (0x17): decrypt and check the plaintext for the XML. Fonts
            // ride in triplets of the same kind, so a non-XML plaintext just
            // means "keep walking".
            if DCPEssenceDecryptor.isEncryptedFrame(peek, kind: .data) {
                sawEncrypted = true
                if let key = contentKey {
                    try handle.seek(toOffset: valueStart)
                    guard length < 64 * 1024 * 1024,
                          let value = try handle.read(upToCount: Int(length)), value.count == Int(length) else {
                        throw KLVError.malformed("truncated encrypted subtitle essence")
                    }
                    let plain = try DCPEssenceDecryptor.decryptFrame(value, key: key)
                    if isSubtitleXMLHead(plain.prefix(512)) {
                        return trimTrailingPadding(plain)
                    }
                }
            }
            try handle.seek(toOffset: valueStart + length)
        }
        throw sawEncrypted && contentKey == nil ? KLVError.encrypted : KLVError.noSubtitlePayload
    }

    /// BER length: short form (< 0x80) or long form (0x80 | count, then
    /// count big-endian bytes — 429-5 mandates long-form support for fonts
    /// larger than 16 MB).
    static func readBERLength(_ handle: FileHandle) throws -> UInt64 {
        guard let firstByte = try handle.read(upToCount: 1)?.first else {
            throw KLVError.malformed("EOF in BER length")
        }
        if firstByte < 0x80 { return UInt64(firstByte) }
        let count = Int(firstByte & 0x7F)
        guard count > 0, count <= 8,
              let bytes = try handle.read(upToCount: count), bytes.count == count else {
            throw KLVError.malformed("bad BER length")
        }
        // Eight bytes can state 2^64 - 1, and offset + length then trapped on
        // overflow (security review 2026-12-01, L6). No MXF is 2^56 bytes.
        let length = bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard length < (1 << 56) else { throw KLVError.malformed("implausible BER length") }
        return length
    }

    /// The subtitle essence value is the 428-7 document: UTF-8/UTF-16 XML,
    /// optionally BOM-prefixed, containing a SubtitleReel root.
    static func isSubtitleXMLHead(_ head: Data) -> Bool {
        guard !head.isEmpty else { return false }
        var body = head
        // Strip UTF-8 BOM.
        if body.count >= 3, body[body.startIndex] == 0xEF { body = body.dropFirst(3) }
        // A fixed-size peek can split a multi-byte character at the cut —
        // retry on shorter prefixes before giving up.
        func decode(_ d: Data) -> String? {
            String(data: d, encoding: .utf8) ?? String(data: d, encoding: .utf16LittleEndian)
        }
        guard let text = decode(body) ?? decode(body.prefix(256)) ?? decode(body.prefix(64)) else {
            return false
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<?xml") || trimmed.hasPrefix("<SubtitleReel") else { return false }
        return trimmed.contains("SubtitleReel") || trimmed.hasPrefix("<?xml")
    }

    /// KLV values may carry trailing KAG fill; XML parsers reject trailing
    /// NULs, so trim them.
    private static func trimTrailingPadding(_ data: Data) -> Data {
        var end = data.endIndex
        while end > data.startIndex, data[data.index(before: end)] == 0 {
            end = data.index(before: end)
        }
        return data.subdata(in: data.startIndex..<end)
    }
}
