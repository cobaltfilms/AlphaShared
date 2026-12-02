import Foundation
import AlphaSubCore

// MARK: - CEA caption transport primitives
//
// The shared layer under MCC (MacCaption), and the H.264 SEI / MXF ANC carriage
// built on it: cc_data triplets, the Caption Distribution Packet (CDP, SMPTE
// ST 334-2 / CEA-708 §11) that wraps them, and the MCC text compression.
// Nothing here knows about subtitles; CEA608Decoder / CEA708Decoder turn
// triplets into cues and CEACaptionEncoder turns cues into triplets.

/// One cc_data triplet: a validity flag, a type, and two data bytes.
/// Types: 0 = CEA-608 field 1, 1 = CEA-608 field 2, 2 = DTVCC packet
/// continuation, 3 = DTVCC packet start.
public struct CCTriplet: Equatable {
    public var valid: Bool
    public var type: UInt8
    public var d1: UInt8
    public var d2: UInt8

    public init(valid: Bool, type: UInt8, d1: UInt8, d2: UInt8) {
        self.valid = valid
        self.type = type
        self.d1 = d1
        self.d2 = d2
    }

    /// Idle 608 field 1 / field 2 (a null pair with parity), and unused DTVCC space.
    public static let field1Null = CCTriplet(valid: true, type: 0, d1: 0x80, d2: 0x80)
    public static let field2Null = CCTriplet(valid: true, type: 1, d1: 0x80, d2: 0x80)
    public static let padding    = CCTriplet(valid: false, type: 2, d1: 0, d2: 0)

    /// The marker bits, cc_valid and cc_type packed as transmitted (0xFC, 0xFD, 0xFE, 0xFF, 0xFA).
    public var headerByte: UInt8 { 0xF8 | (valid ? 0x04 : 0) | (type & 0x03) }
}

/// A parsed Caption Distribution Packet.
public struct CDPPacket {
    public var rateCode: UInt8
    public var sequence: UInt16
    /// The SMPTE time code section, when the CDP carries one.
    public var timecode: (h: Int, m: Int, s: Int, f: Int, drop: Bool)?
    public var triplets: [CCTriplet]
}

public enum CDP {

    // MARK: Frame rate codes (cdp_frame_rate)

    public static func rateCode(for rate: FrameRate) -> UInt8? {
        switch rate {
        case .fps23_976: return 1
        case .fps24: return 2
        case .fps25: return 3
        case .fps29_97_ndf, .fps29_97_df: return 4
        case .fps30: return 5
        case .fps50: return 6
        case .fps59_94_ndf, .fps59_94_df: return 7
        case .fps60: return 8
        case .fps47_952, .fps48: return nil
        }
    }

    public static func frameRate(forCode code: UInt8, dropFrame: Bool = false) -> FrameRate? {
        switch code {
        case 1: return .fps23_976
        case 2: return .fps24
        case 3: return .fps25
        case 4: return dropFrame ? .fps29_97_df : .fps29_97_ndf
        case 5: return .fps30
        case 6: return .fps50
        case 7: return dropFrame ? .fps59_94_df : .fps59_94_ndf
        case 8: return .fps60
        default: return nil
        }
    }

    /// cc_count a full CDP carries at this rate (CEA-708-D table 5): 600 / fps triplets.
    public static func tripletCount(forCode code: UInt8) -> Int {
        switch code {
        case 1, 2: return 25
        case 3: return 24
        case 4, 5: return 20
        case 6: return 12
        case 7, 8: return 10
        default: return 0
        }
    }

    // MARK: Build

    /// A complete CDP, 0x9669 header through checksum.
    public static func build(triplets: [CCTriplet], rate: FrameRate, sequence: UInt16,
                             timecode: Timecode?) -> [UInt8] {
        let code = rateCode(for: rate) ?? 4
        var b: [UInt8] = [0x96, 0x69, 0x00, (code << 4) | 0x0F]
        var flags: UInt8 = 0x43          // ccdata_present, caption_service_active, reserved
        if timecode != nil { flags |= 0x80 }
        b.append(flags)
        b.append(UInt8(sequence >> 8))
        b.append(UInt8(sequence & 0xFF))
        if let tc = timecode {
            let c = tc.components
            var frames = c.f
            var field = false
            if tc.frameRate.nominalFPS > 30 { field = frames % 2 == 1; frames /= 2 }
            b.append(0x71)
            // The time is a cue's, which an imported file chose: 200 hours
            // overflowed UInt8 and a negative time trapped the conversion
            // (security review 2026-12-02, L-1). The field holds a 24-hour
            // clock, so hours wrap like one.
            func bcd(_ v: Int) -> UInt8 { let v = ((v % 100) + 100) % 100; return UInt8(v / 10) << 4 | UInt8(v % 10) }
            b.append(0xC0 | bcd(((c.h % 24) + 24) % 24))
            b.append(0x80 | bcd(c.m))
            b.append((field ? 0x80 : 0) | bcd(c.s))
            b.append((tc.frameRate.isDropFrame ? 0x80 : 0) | 0x40 | bcd(frames))
        }
        b.append(0x72)
        b.append(0xE0 | UInt8(triplets.count & 0x1F))
        for t in triplets {
            b.append(t.headerByte)
            b.append(t.d1)
            b.append(t.d2)
        }
        b.append(0x74)
        b.append(UInt8(sequence >> 8))
        b.append(UInt8(sequence & 0xFF))
        b.append(0x00)
        b[2] = UInt8(truncatingIfNeeded: b.count)
        let sum = b.dropLast().reduce(0) { $0 &+ Int($1) }
        b[b.count - 1] = UInt8((256 - sum % 256) % 256)
        return b
    }

    // MARK: Parse

    public static func parse(_ b: [UInt8]) -> CDPPacket? {
        guard b.count >= 11, b[0] == 0x96, b[1] == 0x69 else { return nil }
        let code = b[3] >> 4
        let flags = b[4]
        let seq = UInt16(b[5]) << 8 | UInt16(b[6])
        var i = 7
        var tc: (h: Int, m: Int, s: Int, f: Int, drop: Bool)?
        if flags & 0x80 != 0 {
            guard i + 5 <= b.count, b[i] == 0x71 else { return nil }
            let h = Int((b[i + 1] >> 4) & 0x03) * 10 + Int(b[i + 1] & 0x0F)
            let m = Int((b[i + 2] >> 4) & 0x07) * 10 + Int(b[i + 2] & 0x0F)
            let s = Int((b[i + 3] >> 4) & 0x07) * 10 + Int(b[i + 3] & 0x0F)
            var f = Int((b[i + 4] >> 4) & 0x03) * 10 + Int(b[i + 4] & 0x0F)
            if code >= 6 { f = f * 2 + (b[i + 3] & 0x80 != 0 ? 1 : 0) }
            tc = (h, m, s, f, b[i + 4] & 0x80 != 0)
            i += 5
        }
        var triplets: [CCTriplet] = []
        if flags & 0x40 != 0 {
            guard i + 2 <= b.count, b[i] == 0x72 else { return nil }
            let n = Int(b[i + 1] & 0x1F)
            i += 2
            guard i + 3 * n <= b.count else { return nil }
            for _ in 0..<n {
                let h = b[i]
                triplets.append(CCTriplet(valid: h & 0x04 != 0, type: h & 0x03, d1: b[i + 1], d2: b[i + 2]))
                i += 3
            }
        }
        return CDPPacket(rateCode: code, sequence: seq, timecode: tc, triplets: triplets)
    }

    // MARK: ANC framing (SMPTE 334-1 user data, DID 0x61 / SDID 0x01)

    public static func ancPayload(_ cdp: [UInt8]) -> [UInt8] {
        [0x61, 0x01, UInt8(truncatingIfNeeded: cdp.count)] + cdp
    }

    /// The CDP inside an ANC payload. Also accepts a bare CDP.
    public static func cdp(fromANCPayload p: [UInt8]) -> [UInt8]? {
        if p.count > 3, p[0] == 0x61, p[1] == 0x01 { return Array(p.dropFirst(3)) }
        if p.count > 2, p[0] == 0x96, p[1] == 0x69 { return p }
        return nil
    }
}

// MARK: - MCC text compression
//
// An MCC line is the ANC payload as hex with single-letter aliases for the
// byte runs that dominate a CDP. G…O = FA0000 repeated 1…9, P/Q/R = FB/FC/FD
// 8080, S = 9669, T = 6101, U = E1000000, Z = 00. (Aliases U…Y are not
// written: writers disagree on U's length, and V…Y are unassigned.)

public enum MCCCodec {

    public static func encode(_ bytes: [UInt8]) -> String {
        var out = ""
        var i = 0
        while i < bytes.count {
            if i + 2 < bytes.count, bytes[i] == 0xFA, bytes[i + 1] == 0, bytes[i + 2] == 0 {
                var run = 0
                while run < 9, i + 3 * run + 2 < bytes.count,
                      bytes[i + 3 * run] == 0xFA, bytes[i + 3 * run + 1] == 0, bytes[i + 3 * run + 2] == 0 {
                    run += 1
                }
                out.append(Character(UnicodeScalar(UInt8(ascii: "G") + UInt8(run - 1))))
                i += 3 * run
                continue
            }
            if i + 2 < bytes.count, bytes[i + 1] == 0x80, bytes[i + 2] == 0x80,
               let a = [0xFB: "P", 0xFC: "Q", 0xFD: "R"][Int(bytes[i])] {
                out += a
                i += 3
                continue
            }
            if i + 1 < bytes.count, bytes[i] == 0x96, bytes[i + 1] == 0x69 { out += "S"; i += 2; continue }
            if i + 1 < bytes.count, bytes[i] == 0x61, bytes[i + 1] == 0x01 { out += "T"; i += 2; continue }
            if bytes[i] == 0 { out += "Z"; i += 1; continue }
            out += String(format: "%02X", bytes[i])
            i += 1
        }
        return out
    }

    /// nil when the text holds an unassigned alias or a dangling hex digit.
    public static func decode(_ text: String) -> [UInt8]? {
        var out: [UInt8] = []
        var pending: UInt8?
        for ch in text.utf8 {
            let nibble: UInt8
            switch ch {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): nibble = ch - UInt8(ascii: "0")
            case UInt8(ascii: "A")...UInt8(ascii: "F"): nibble = ch - UInt8(ascii: "A") + 10
            case UInt8(ascii: "a")...UInt8(ascii: "f"): nibble = ch - UInt8(ascii: "a") + 10
            case UInt8(ascii: "G")...UInt8(ascii: "O"):
                guard pending == nil else { return nil }
                for _ in 0...(Int(ch - UInt8(ascii: "G"))) { out += [0xFA, 0, 0] }
                continue
            case UInt8(ascii: "P"), UInt8(ascii: "Q"), UInt8(ascii: "R"):
                guard pending == nil else { return nil }
                out += [0xFB + (ch - UInt8(ascii: "P")), 0x80, 0x80]
                continue
            case UInt8(ascii: "S"): guard pending == nil else { return nil }; out += [0x96, 0x69]; continue
            case UInt8(ascii: "T"): guard pending == nil else { return nil }; out += [0x61, 0x01]; continue
            case UInt8(ascii: "U"): guard pending == nil else { return nil }; out += [0xE1, 0, 0, 0]; continue
            case UInt8(ascii: "Z"): guard pending == nil else { return nil }; out.append(0); continue
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r"), UInt8(ascii: "\n"): continue
            default: return nil
            }
            if let hi = pending { out.append(hi << 4 | nibble); pending = nil } else { pending = nibble }
        }
        return pending == nil ? out : nil
    }
}

// MARK: - Character sets

enum CEACharset {
    static let colors: [TextColor?] = [
        nil, TextColor(r: 0, g: 255, b: 0), TextColor(r: 0, g: 0, b: 255), TextColor(r: 0, g: 255, b: 255),
        TextColor(r: 255, g: 0, b: 0), TextColor(r: 255, g: 255, b: 0), TextColor(r: 255, g: 0, b: 255),
    ]

    /// The 608 colour index (0 = white) nearest to `c`.
    static func nearestColorIndex(_ c: TextColor?) -> Int {
        guard let c = c else { return 0 }
        var best = 0
        var bestD = Int.max
        for (i, k) in colors.enumerated() {
            let kr = Int(k?.r ?? 255), kg = Int(k?.g ?? 255), kb = Int(k?.b ?? 255)
            let d = (kr - Int(c.r)) * (kr - Int(c.r)) + (kg - Int(c.g)) * (kg - Int(c.g)) + (kb - Int(c.b)) * (kb - Int(c.b))
            if d < bestD { bestD = d; best = i }
        }
        return best
    }

    // CEA-608 basic set (0x20…0x7F): ASCII with ten substitutions.
    static func basic608(_ b: UInt8) -> Character? {
        switch b {
        case 0x2A: return "á"
        case 0x5C: return "é"
        case 0x5E: return "í"
        case 0x5F: return "ó"
        case 0x60: return "ú"
        case 0x7B: return "ç"
        case 0x7C: return "÷"
        case 0x7D: return "Ñ"
        case 0x7E: return "ñ"
        case 0x7F: return "█"
        case 0x20...0x7E: return Character(UnicodeScalar(b))
        default: return nil
        }
    }

    static let special608: [Character] = ["®", "°", "½", "¿", "™", "¢", "£", "♪", "à", " ", "è", "â", "ê", "î", "ô", "û"]
    static let extended608A: [Character] = ["Á", "É", "Ó", "Ú", "Ü", "ü", "‘", "¡", "*", "’", "—", "©", "℠", "•", "“", "”",
                                            "À", "Â", "Ç", "È", "Ê", "Ë", "ë", "Î", "Ï", "ï", "Ô", "Ù", "ù", "Û", "«", "»"]
    static let extended608B: [Character] = ["Ã", "ã", "Í", "Ì", "ì", "Ò", "ò", "Õ", "õ", "{", "}", "\\", "^", "_", "|", "~",
                                            "Ä", "ä", "Ö", "ö", "ß", "¥", "¤", "│", "Å", "å", "Ø", "ø", "┌", "┐", "└", "┘"]

    /// How a character is written in 608: one basic byte, a special-character
    /// pair, or an extended-character pair (which must follow a placeholder).
    enum Code608 {
        case basic(UInt8)
        case special(UInt8)
        case extended(hi: UInt8, lo: UInt8)
    }

    static let reverse608: [Character: Code608] = {
        var m: [Character: Code608] = [:]
        for b in UInt8(0x20)...UInt8(0x7E) { if let c = basic608(b) { m[c] = .basic(b) } }
        m["÷"] = .basic(0x7C)
        for (i, c) in special608.enumerated() where m[c] == nil { m[c] = .special(UInt8(0x30 + i)) }
        for (i, c) in extended608A.enumerated() where m[c] == nil { m[c] = .extended(hi: 0x12, lo: UInt8(0x20 + i)) }
        for (i, c) in extended608B.enumerated() where m[c] == nil { m[c] = .extended(hi: 0x13, lo: UInt8(0x20 + i)) }
        m["\u{00A0}"] = .basic(0x20)
        return m
    }()

    // CEA-708 G2 (via EXT1) characters.
    static let g2: [UInt8: Character] = [
        0x20: " ", 0x21: " ", 0x25: "…", 0x2A: "Š", 0x2C: "Œ", 0x30: "█", 0x31: "‘", 0x32: "’",
        0x33: "“", 0x34: "”", 0x35: "•", 0x39: "™", 0x3A: "š", 0x3C: "œ", 0x3D: "℠", 0x3F: "Ÿ",
        0x76: "⅛", 0x77: "⅜", 0x78: "⅝", 0x79: "⅞", 0x7A: "│", 0x7B: "┐", 0x7C: "└", 0x7D: "─",
        0x7E: "┘", 0x7F: "┌",
    ]
    static let g2Reverse: [Character: UInt8] = {
        var m: [Character: UInt8] = [:]
        for (k, v) in g2 where k != 0x20 && k != 0x21 { m[v] = k }
        return m
    }()
}

// MARK: - Snapshots and cue assembly

struct CaptionCell: Equatable {
    var ch: Character
    var italic = false
    var underline = false
    var color: TextColor?
}

struct CaptionRow: Equatable {
    /// 0 = top of the picture, 1 = bottom.
    var y: Double
    var cells: [CaptionCell]
}

/// What is on screen at one instant, trimmed of blank rows and edge spaces.
struct CaptionSnapshot: Equatable {
    var rows: [CaptionRow]
    var isEmpty: Bool { rows.isEmpty }

    init(rows raw: [(y: Double, cells: [CaptionCell])]) {
        var out: [CaptionRow] = []
        for r in raw {
            var cells = r.cells
            while let l = cells.last, l.ch == " " { cells.removeLast() }
            var lead = 0
            while lead < cells.count, cells[lead].ch == " " { lead += 1 }
            cells.removeFirst(lead)
            if !cells.isEmpty { out.append(CaptionRow(y: r.y, cells: cells)) }
        }
        rows = out.sorted { $0.y < $1.y }
    }
}

/// Turns "what was on screen, from when to when" into cues. A cue is closed
/// only by a visible change; a repeated command that changes nothing (a window
/// redefined every second, a second EDM) does not chop one caption into two.
final class CaptionCueBuilder {
    private(set) var subtitles: [Subtitle] = []
    private var since: Timecode?

    /// The screen went from `pre` to `post` at `now`.
    func transition(_ now: Timecode, from pre: CaptionSnapshot, to post: CaptionSnapshot) {
        if pre == post {
            if since == nil, !post.isEmpty { since = now }
            return
        }
        if let s = since, !pre.isEmpty { emit(s, now, pre) }
        since = post.isEmpty ? nil : now
    }

    /// Text appeared on a screen that was already live.
    func appended(_ now: Timecode, _ snap: CaptionSnapshot) {
        if since == nil, !snap.isEmpty { since = now }
    }

    func finish(_ now: Timecode, _ snap: CaptionSnapshot) {
        if let s = since, !snap.isEmpty { emit(s, now, snap) }
        since = nil
    }

    private func emit(_ start: Timecode, _ end: Timecode, _ snap: CaptionSnapshot) {
        guard end > start else { return }
        let blocks: [TextBlock] = snap.rows.map { row in
            var segs: [TextSegment] = []
            var run = ""
            var cur = row.cells[0]
            for cell in row.cells {
                if cell.italic != cur.italic || cell.underline != cur.underline || cell.color != cur.color {
                    segs.append(TextSegment(text: run, style: Self.style(cur), color: cur.color))
                    run = ""
                    cur = cell
                }
                run.append(cell.ch)
            }
            segs.append(TextSegment(text: run, style: Self.style(cur), color: cur.color))
            return TextBlock(segments: segs)
        }
        let y = snap.rows.map(\.y).reduce(0, +) / Double(snap.rows.count)
        let position: VerticalPosition = y < 0.34 ? .safeArea(.top) : (y < 0.6 ? .safeArea(.center) : .safeArea(.bottom))
        var sub = Subtitle(startTime: start, endTime: end, textBlocks: blocks, verticalPosition: position)
        if sub.plainText.contains("♪") { sub.isMusic = true }
        subtitles.append(sub)
    }

    private static func style(_ c: CaptionCell) -> TextStyle {
        var s: TextStyle = []
        if c.italic { s.insert(.italic) }
        if c.underline { s.insert(.underline) }
        return s
    }
}
