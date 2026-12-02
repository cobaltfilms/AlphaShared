import Foundation
import AlphaSubCore

// MARK: - CEA-608 caption encoder
//
// Shared word-pair generation for everything that speaks CEA-608: the SCC
// file exporter and the QuickTime closed-caption (c608) track author in the
// video export module. Extracted from SCCExporter so both stay bit-identical.
//
// Pairs are parity-LESS (bit 7 clear), matching the existing SCC output and
// SCCImporter. Transports that require odd parity (QuickTime c608 samples,
// real 608 line-21 injection) apply `withOddParity` per byte.

public enum CEA608Encoder {

    /// One caption event: the word pairs transmitted starting at `start`
    /// (one pair per frame), and the clear command sent at `end`.
    public struct Event {
        public let start: Timecode
        public let end: Timecode
        /// Byte pairs (hi byte, lo byte) transmitted one per frame from `start`.
        public let pairs: [(UInt8, UInt8)]
        /// Pairs transmitted at `end` to clear the caption.
        public let clearPairs: [(UInt8, UInt8)]
    }

    /// Encodes every non-empty cue of a track. Mirrors SCCExporter's stream:
    /// doubled preamble, RCL, row/style mid-row code, text bytes, caption-off;
    /// a resume code at the end time clears the display.
    public static func events(for track: Track) -> [Event] {
        track.subtitles.compactMap { sub in
            let plainText = sub.plainText
            guard !plainText.isEmpty else { return nil }
            return Event(start: sub.startTime,
                         end: sub.endTime,
                         pairs: pairs(for: sub),
                         clearPairs: [(0x14, 0x20)])
        }
    }

    /// The word-pair sequence for one cue (excluding the end-time clear).
    public static func pairs(for sub: Subtitle) -> [(UInt8, UInt8)] {
        var words: [(UInt8, UInt8)] = []

        words.append(preamble(channel: 0, row: 0x10))
        words.append(preamble(channel: 0, row: 0x10))

        words.append((0x14, 0x20))   // RCL — resume caption loading

        if sub.verticalPosition == .safeArea(.top) {
            words.append(midRow(channel: 0, style: .italic, row: 0x05))
        } else if sub.verticalPosition == .safeArea(.center) {
            words.append(midRow(channel: 0, style: nil, row: 0x08))
        } else {
            words.append(midRow(channel: 0, style: nil, row: 0x10))
        }

        let text = sub.textBlocks.map { $0.plainText }.joined(separator: " ")
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            if i + 1 < chars.count {
                words.append((charCode(chars[i]), charCode(chars[i + 1])))
                i += 2
            } else {
                words.append((charCode(chars[i]), 0x00))
                i += 1
            }
        }

        words.append((0x14, 0x2A))   // caption off

        return words
    }

    // MARK: Byte-level helpers

    public static func preamble(channel: Int, row: Int) -> (UInt8, UInt8) {
        let base: UInt8 = channel == 0 ? 0x14 : 0x15
        let data: UInt8 = UInt8(row & 0x07) << 4 | 0x40
        return (base, data)
    }

    public static func midRow(channel: Int, style: TextStyle?, row: Int) -> (UInt8, UInt8) {
        let base: UInt8 = channel == 0 ? 0x14 : 0x15
        let rowBits: UInt8 = UInt8((row >> 1) & 0x07)
        let prefix: UInt8 = base | (rowBits << 1) | 0x00
        if let s = style, s.contains(.italic) {
            return (prefix, 0x2D)
        }
        return (prefix, 0x20)
    }

    public static func charCode(_ ch: Character) -> UInt8 {
        switch ch {
        case "á": return 0x5B
        case "é": return 0x5C
        case "í": return 0x5D
        case "ó": return 0x5E
        case "ú": return 0x5F
        case "ç": return 0x7B
        case "Ñ": return 0x7D
        case "ñ": return 0x7E
        default:
            let scalar = ch.asciiValue ?? 0x20
            return (0x20...0x7F).contains(scalar) ? scalar : 0x20
        }
    }

    /// CEA-608 transmission requires odd parity on bit 7 of every byte.
    /// SCC files (and this encoder's pairs) carry parity-less bytes; apply
    /// this when writing transports that need it (QuickTime c608 samples).
    public static func withOddParity(_ byte: UInt8) -> UInt8 {
        var bits = byte & 0x7F
        var count = 0
        while bits != 0 { count += bits & 1 == 1 ? 1 : 0; bits >>= 1 }
        return count % 2 == 0 ? (byte & 0x7F) | 0x80 : byte & 0x7F
    }
}
