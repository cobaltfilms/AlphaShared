import Foundation
import AlphaSubCore

// MARK: - Screen PAC
//
// The binary subtitle file of Screen Systems' Polistream / WinCaps line. It is
// a playout format more than an exchange one: frame-labelled times with no
// frame rate, twelve display rows, three alignments, italics, and its own
// character page. Broadstream documents it only from WinCaps' side (the
// alignment codes, italics, subtitle zero); the byte layout is the one every
// PAC tool agrees on, Subtitle Edit's reader and writer being the reference.
//
//   File    01 · 00×19 · 00 00 00 60 · record · 00 nn nn 60 · record · … · footer
//   Record  start (4) · end (4) · length (2, LE) · body (length bytes)
//   Body    row (1) · [3 attribute bytes] · FE a 03 · text · [FE a 03 · text]…
//   Time    two little-endian UInt16 holding the DECIMAL numbers HHMM and SSFF:
//           10:00:01:12 is 1000 (E8 03) then 112 (70 00)
//   Footer  FF · 00×11 · 11 00 · "dummy end of file"
//
// `nn nn` is the record's number, little-endian, counted from 0. The record
// marker is 0x60; files in the wild also use 0x61–0x67. The three optional
// attribute bytes after the row are background type and style (0x80 = none,
// per Broadstream) — WinCaps writes them, Subtitle Edit does not; both are read.

public enum PAC {

    static let marker: UInt8 = 0x60
    static let markers: ClosedRange<UInt8> = 0x60...0x67
    static let lineStart: UInt8 = 0xFE
    static let lineAttribute: UInt8 = 0x03
    /// `<` turns italics on, `>` off; the end of a line ends them too. Both
    /// take a character cell on screen, so a writer drops the space next to
    /// one and a reader puts it back.
    static let italicOn: UInt8 = 0x3C
    static let italicOff: UInt8 = 0x3E
    /// Fill: WinCaps pads a centre-left block with it. Read as a space.
    static let fill: UInt8 = 0xFF

    /// Display rows, 0 at the top. A bottom subtitle ends on the last one.
    static let rows = 12
    static let topRow = 1
    static let middleRow = 5

    // MARK: Alignment byte (after FE)
    //
    // Bits 0–1: 0 right, 1 left, 2 centred. 0x08 selects the second font /
    // code page; 0x10 marks WinCaps' centre-left block.

    static func alignmentCode(for alignment: TextAlignment) -> UInt8 {
        switch alignment {
        case .left, .start: return 0x01
        case .right, .end:  return 0x00
        case .center:       return 0x02
        }
    }

    static func alignment(forCode code: UInt8) -> TextAlignment {
        switch code & 0x03 {
        case 0x00: return .right
        case 0x01: return .left
        default:   return .center
        }
    }

    // MARK: Time

    static func encodeTime(_ tc: Timecode) -> [UInt8] {
        let c = tc.components
        let high = UInt16(clamping: max(0, min(99, c.h)) * 100 + max(0, min(59, c.m)))
        let low = UInt16(clamping: max(0, min(59, c.s)) * 100 + max(0, min(99, c.f)))
        return [UInt8(high & 0xFF), UInt8(high >> 8), UInt8(low & 0xFF), UInt8(low >> 8)]
    }

    /// `nil` for anything that cannot be a PAC time — which is also how a
    /// record is told apart from bytes that merely contain a marker.
    static func decodeTime(_ b: [UInt8], at i: Int) -> (h: Int, m: Int, s: Int, f: Int)? {
        guard i + 3 < b.count else { return nil }
        let high = Int(b[i]) | Int(b[i + 1]) << 8
        let low = Int(b[i + 2]) | Int(b[i + 3]) << 8
        let h = high / 100, m = high % 100, s = low / 100, f = low % 100
        guard h < 24, m < 60, s < 60, low < 10_000 else { return nil }
        return (h, m, s, f)
    }

    // MARK: Latin character page
    //
    // ASCII, except where PAC put its own letters (# is £, | is æ …), plus
    // single bytes for the letters a diacritic cannot build, plus a diacritic
    // prefix (E0–EC) followed by the base letter for everything accented.

    /// Single-byte characters that differ from ASCII. On writing, the first
    /// byte listed for a character wins.
    static let latinSingles: [(UInt8, Character)] = [
        (0x23, "£"), (0x5B, "¤"), (0x5C, "Æ"), (0x5D, "Ø"), (0x5E, "÷"), (0x5F, "–"),
        (0x7B, "ı"), (0x7C, "æ"), (0x7D, "ø"), (0x7E, "§"),
        // » and ³ have two codes each; the one Subtitle Edit writes comes first.
        (0xBB, "»"), (0xB3, "³"),
        (0x80, "#"), (0x81, "ß"), (0x82, "²"), (0x83, "³"), (0x85, "ŧ"), (0x86, "Ŧ"),
        (0x87, "þ"), (0x88, "Þ"), (0x89, "ð"), (0x8A, "«"), (0x8B, "»"), (0x8C, "Đ"),
        (0x8D, "ŋ"), (0x8E, "Ŋ"), (0x95, "Ħ"), (0x96, "ħ"), (0x9A, "Œ"), (0x9B, "¢"),
        (0x9C, "Ł"), (0x9D, "¥"), (0x9E, "€"), (0xA6, "ª"), (0xA7, "º"), (0xA8, "¿"),
        (0xA9, "°"), (0xAA, "¾"), (0xAB, "½"), (0xAC, "¼"), (0xAD, "¡"), (0xAE, "đ"),
        (0xB1, "±"), (0xB5, "µ"), (0xBA, "œ"), (0xBC, "ł"),
        (0xC0, "["), (0xC1, "]"), (0xD2, "®"), (0xD4, "©"),
    ]

    /// Read-only: typographic quotes and dashes some PAC writers put in the
    /// teletext control range. Never written — the bytes double as control
    /// codes on other systems, and a straight quote reads everywhere.
    static let latinReadOnly: [UInt8: Character] = [
        0x13: "–", 0x14: "—", 0x18: "‘", 0x19: "’", 0x1C: "“",
    ]

    /// Diacritic prefix → the combining mark it puts on the next letter.
    static let diacritics: [UInt8: Unicode.Scalar] = [
        0xE0: "\u{0303}",  // tilde        ã ñ õ
        0xE1: "\u{030A}",  // ring         å ů
        0xE2: "\u{0301}",  // acute        é á í ó ú ý ć ń ś ź
        0xE3: "\u{0300}",  // grave        è à ì ò ù
        0xE4: "\u{0302}",  // circumflex   ê â î ô û
        0xE5: "\u{0308}",  // diaeresis    ë ä ï ö ü ÿ
        0xE6: "\u{0327}",  // cedilla      ç ş ţ
        0xE7: "\u{030C}",  // caron        š ž č ř ě ň
        0xE8: "\u{0307}",  // dot above    ż ė İ
        0xE9: "\u{0304}",  // macron       ā ē ī ō ū
        0xEA: "\u{0306}",  // breve        ă ğ
        0xEB: "\u{0328}",  // ogonek       ą ę į ų
        0xEC: "\u{030B}",  // double acute ő ű
    ]

    private static let singleByCharacter: [Character: UInt8] = {
        var map: [Character: UInt8] = [:]
        for (byte, ch) in latinSingles where map[ch] == nil { map[ch] = byte }
        return map
    }()

    private static let singleByByte: [UInt8: Character] = {
        var map: [UInt8: Character] = [:]
        for (byte, ch) in latinSingles { map[byte] = ch }
        return map
    }()

    private static let prefixByMark: [Unicode.Scalar: UInt8] = {
        var map: [Unicode.Scalar: UInt8] = [:]
        for (byte, mark) in diacritics { map[mark] = byte }
        return map
    }()

    /// ASCII bytes PAC gave to other characters: the ASCII character itself
    /// cannot be written with them.
    private static let reassignedASCII: Set<UInt8> = [0x23, 0x5B, 0x5C, 0x5D, 0x5E, 0x5F, 0x7B, 0x7C, 0x7D, 0x7E]

    /// Typography the page has no code for, rewritten to what it does have.
    /// French spacing (no-break and narrow no-break spaces) is the case that
    /// matters: dropped, it would glue « and ! to their words.
    static func normalize(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text {
            switch ch {
            case "\u{00A0}", "\u{202F}", "\u{2007}", "\u{2009}", "\t": out.append(" ")
            case "’", "‘", "‚", "′": out.append("'")
            case "“", "”", "„", "″": out.append("\"")
            case "—", "‒", "―": out.append("–")
            case "…": out.append("...")
            default: out.append(ch)
            }
        }
        return out
    }

    /// The bytes for one character, or `nil` when the page cannot write it.
    static func encodeCharacter(_ ch: Character) -> [UInt8]? {
        if let byte = singleByCharacter[ch] { return [byte] }
        if let ascii = ch.asciiValue {
            // `<` and `>` are the italic switches; a literal one would turn
            // the rest of the line italic.
            guard ascii >= 0x20, ascii < 0x7F, !reassignedASCII.contains(ascii),
                  ascii != italicOn, ascii != italicOff
            else { return nil }
            return [ascii]
        }
        // An accented letter: base letter plus one mark the page has a prefix for.
        let scalars = Array(String(ch).decomposedStringWithCanonicalMapping.unicodeScalars)
        if scalars.count == 2, scalars[0].isASCII,
           let prefix = prefixByMark[scalars[1]] {
            return [prefix, UInt8(scalars[0].value)]
        }
        return nil
    }

    /// `text` as the page writes it. A character it has no code for keeps its
    /// base letter when it has one (ẞ aside, accents the page lacks are the
    /// only case) and is otherwise left out.
    static func encodeLatin(_ text: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(text.utf8.count)
        for ch in normalize(text) {
            if let bytes = encodeCharacter(ch) {
                out.append(contentsOf: bytes)
            } else if let base = String(ch).decomposedStringWithCanonicalMapping.unicodeScalars.first,
                      base.isASCII, let bytes = encodeCharacter(Character(base)) {
                out.append(contentsOf: bytes)
            }
        }
        return out
    }

    /// Characters in `text` the Latin page cannot carry, after `normalize`.
    public static func unrepresentable(in text: String) -> [Character] {
        var seen = Set<Character>()
        var out: [Character] = []
        for ch in normalize(text) where ch != "\n" && encodeCharacter(ch) == nil {
            if seen.insert(ch).inserted { out.append(ch) }
        }
        return out
    }

    /// Decodes one character at `i` and returns how many bytes it used, or
    /// `nil` for a byte that is not text.
    static func decodeCharacter(_ b: [UInt8], at i: Int) -> (String, Int)? {
        let byte = b[i]
        if let mark = diacritics[byte] {
            guard i + 1 < b.count else { return nil }
            let base = b[i + 1]
            guard base >= 0x41, base <= 0x7A, base != 0x5B, base != 0x5C, base != 0x5D,
                  base != 0x5E, base != 0x5F, base != 0x60
            else { return ("", 2) }   // a spacing accent or a broken pair: nothing to show
            var s = String.UnicodeScalarView()
            s.append(Unicode.Scalar(base))
            s.append(mark)
            return (String(s).precomposedStringWithCanonicalMapping, 2)
        }
        if let ch = singleByByte[byte] { return (String(ch), 1) }
        if let ch = latinReadOnly[byte] { return (String(ch), 1) }
        if byte == 0x09 { return (" ", 1) }
        if byte >= 0x20 && byte < 0x7F { return (String(UnicodeScalar(byte)), 1) }
        if byte >= 0xA0 { return (String(UnicodeScalar(byte)), 1) }   // ISO 8859-1 for the rest
        return nil
    }

    // MARK: Colour
    //
    // Mid-line 0x01–0x07 switch the foreground the way teletext does: red,
    // green, yellow, blue, magenta, cyan, white. Read; not written (the 03
    // after each FE shows the byte values also serve as line attributes).

    static func color(forCode code: UInt8) -> TextColor? {
        switch code {
        case 0x01: return .red
        case 0x02: return .green
        case 0x03: return .yellow
        case 0x04: return .blue
        case 0x05: return .magenta
        case 0x06: return .cyan
        default:   return nil
        }
    }

    // MARK: Records

    struct Record {
        var start: (h: Int, m: Int, s: Int, f: Int)
        var end: (h: Int, m: Int, s: Int, f: Int)
        var row: Int
        /// Lines: alignment code and the text bytes after `FE a 03`.
        var lines: [(alignment: UInt8, bytes: [UInt8])]
        /// Index just past the record.
        var next: Int
    }

    /// The record whose marker is at `m`, if the bytes there are one.
    static func record(in b: [UInt8], markerAt m: Int) -> Record? {
        guard m + 11 < b.count, markers.contains(b[m]),
              let start = decodeTime(b, at: m + 1),
              let end = decodeTime(b, at: m + 5)
        else { return nil }
        let length = Int(b[m + 9]) | Int(b[m + 10]) << 8
        let bodyStart = m + 11
        guard length >= 4, length <= 2048, bodyStart + length <= b.count else { return nil }
        let body = Array(b[bodyStart ..< bodyStart + length])
        var p: Int
        if body[1] == lineStart {
            p = 1
        } else if body.count > 4, body[4] == lineStart {
            p = 4                                   // row · 3 attribute bytes · FE
        } else {
            return nil
        }

        var lines: [(alignment: UInt8, bytes: [UInt8])] = []
        while p < body.count {
            if body[p] == lineStart {
                let alignment = p + 1 < body.count ? body[p + 1] : 0x02
                lines.append((alignment, []))
                p += 3
                continue
            }
            lines[lines.count - 1].bytes.append(body[p])
            p += 1
        }
        return Record(start: start, end: end, row: Int(body[0]), lines: lines,
                      next: bodyStart + length)
    }

    /// The first record at or after `from`.
    static func nextRecord(in b: [UInt8], from: Int) -> Record? {
        var i = max(0, from)
        while i + 11 < b.count {
            if markers.contains(b[i]), let r = record(in: b, markerAt: i) { return r }
            i += 1
        }
        return nil
    }

    /// One record line as styled segments. `<` and `>` switch italics and
    /// take a cell each, so a space is put back where one stood between two
    /// words — but not before closing punctuation.
    static func segments(of bytes: [UInt8]) -> [TextSegment] {
        var segments: [TextSegment] = []
        var italic = false
        var color: TextColor?
        var gap = false          // a switch stood here
        var closedHere = false   // …and it was `>`
        var lastCharacter: Character?

        func append(_ text: String, style: TextStyle) {
            guard !text.isEmpty else { return }
            if let last = segments.last, last.style == style, last.color == color {
                segments[segments.count - 1].text += text
            } else {
                segments.append(TextSegment(text: text, style: style, color: color))
            }
        }

        var i = 0
        while i < bytes.count {
            let byte = bytes[i]
            switch byte {
            case italicOn, italicOff:
                italic = byte == italicOn
                gap = true
                closedHere = byte == italicOff
                i += 1
                continue
            case fill:
                append(" ", style: italic ? .italic : [])
                lastCharacter = " "
                i += 1
                continue
            case 0x01...0x07:
                color = PAC.color(forCode: byte)
                i += 1
                continue
            default:
                break
            }
            guard let decoded = decodeCharacter(bytes, at: i) else {
                i += 1              // padding, 00 terminator, an unknown control
                continue
            }
            let (text, used) = decoded
            i += used
            guard let first = text.first else { continue }
            if gap {
                let punctuation: Set<Character> = [".", ",", "!", "?", ";", ":", "\"", ")", "»"]
                if let last = lastCharacter, last != " ", first != " ",
                   !(closedHere && punctuation.contains(first)) {
                    append(" ", style: [])
                }
                gap = false
            }
            append(text, style: italic ? .italic : [])
            lastCharacter = text.last
        }

        // Trim the line: fill and padding at either end are layout, not text.
        while let first = segments.first, first.text.hasPrefix(" ") {
            let trimmed = String(first.text.drop(while: { $0 == " " }))
            if trimmed.isEmpty { segments.removeFirst() } else { segments[0].text = trimmed }
        }
        while let last = segments.last, last.text.hasSuffix(" ") {
            var t = last.text
            while t.hasSuffix(" ") { t.removeLast() }
            if t.isEmpty { segments.removeLast() } else { segments[segments.count - 1].text = t }
        }
        return segments
    }

    /// Subtitle zero: the programme block WinCaps writes first, lines of
    /// `TITLE:`, `STORY:`, `LANG:`, `TRANS:`. Returns its fields, or `nil`
    /// when the record is a subtitle.
    static func programmeFields(_ lines: [String]) -> [String: String]? {
        let keys = ["TITLE:", "STORY:", "LANG:", "TRANS:"]
        var fields: [String: String] = [:]
        for line in lines {
            let upper = line.uppercased()
            guard let key = keys.first(where: { upper.hasPrefix($0) }) else { continue }
            fields[String(key.dropLast()).lowercased()] =
                String(line.dropFirst(key.count)).trimmingCharacters(in: .whitespaces)
        }
        return fields.isEmpty ? nil : fields
    }
}

// MARK: - Importer

public struct PACImporter: FormatImporter {
    public static let formatID = FormatID.pac
    public static let formatName = "PAC (Screen)"   // a name: the same in every language
    public static let fileExtensions = ["pac"]

    /// The header byte, then a well-formed record starting in the first 64
    /// bytes. Strict on purpose: the text importer takes anything that decodes,
    /// so this one runs before it and must not claim what it cannot read.
    public static func canImport(_ data: Data) -> Bool {
        guard data.count >= 36, data.first == 0x01 else { return false }
        let head = [UInt8](data.prefix(64 + 11 + 2048))
        return (1..<64).contains { PAC.record(in: head, markerAt: $0) != nil }
    }

    public static func `import`(_ data: Data, options: ImportOptions? = nil) throws -> [Track] {
        let opts = options ?? ImportOptions()
        // PAC states no rate. The labels are frames at whatever rate the file
        // was made for; 25 is the placeholder the app asks the user to replace.
        let frameRate = opts.targetFrameRate ?? .fps25
        let bytes = [UInt8](data)

        var subtitles: [Subtitle] = []
        var metadata: FormatMetadata = [:]
        var index = 0
        var isFirst = true
        while let record = PAC.nextRecord(in: bytes, from: index) {
            index = record.next
            defer { isFirst = false }

            var blocks: [TextBlock] = []
            for line in record.lines {
                let segments = PAC.segments(of: line.bytes)
                if !segments.isEmpty { blocks.append(TextBlock(segments: segments)) }
            }
            if isFirst, let fields = PAC.programmeFields(blocks.map(\.plainText)) {
                for (key, value) in fields { metadata["pac_\(key)"] = value }
                continue
            }
            guard !blocks.isEmpty else { continue }

            func tc(_ t: (h: Int, m: Int, s: Int, f: Int)) -> Timecode {
                Timecode(h: t.h, m: t.m, s: t.s, f: t.f, frameRate: frameRate)
            }
            let alignment = PAC.alignment(forCode: record.lines.first?.alignment ?? 0x02)

            // Bottom: the last line on one of the two lowest rows (WinCaps can
            // be set to fewer display rows). Higher, the row is kept, on the
            // 23-row grid the model uses for teletext positions.
            let lastRow = record.row + blocks.count - 1
            let position: VerticalPosition
            if lastRow >= PAC.rows - 2 {
                position = .bottom
            } else if record.row <= PAC.topRow {
                position = .top
            } else {
                position = .row(1 + 2 * record.row)
            }

            subtitles.append(Subtitle(
                startTime: tc(record.start),
                endTime: tc(record.end),
                textBlocks: blocks,
                verticalPosition: position,
                horizontalPosition: .centered,
                alignment: alignment,
                useCustomPosition: position != .bottom || alignment != .center
            ))
        }

        guard !subtitles.isEmpty else {
            throw FormatError.invalidData("No PAC subtitle records found")
        }
        let title = metadata["pac_title"] ?? metadata["pac_story"] ?? ""
        let track = Track(
            name: title.isEmpty ? "PAC Import" : title,
            language: opts.defaultLanguage ?? "",
            subtitles: subtitles,
            formatOrigin: "pac",
            metadata: metadata,
            frameRate: opts.targetFrameRate
        )
        return [track]
    }
}

// MARK: - Exporter

public struct PACExporter: FormatExporter {
    public static let formatID = FormatID.pac
    public static let formatName = "PAC (Screen)"   // a name: the same in every language
    public static let fileExtension = "pac"

    public static func export(_ tracks: [Track], options: ExportOptions? = nil) throws -> Data {
        guard let track = tracks.first else {
            throw FormatError.invalidData("No track to export")
        }
        let frameRate = options?.sourceFrameRate
            ?? track.frameRate
            ?? track.subtitles.first?.startTime.frameRate
            ?? .fps25

        var out: [UInt8] = [0x01]
        out.append(contentsOf: [UInt8](repeating: 0, count: 19))

        var number = 0
        for subtitle in track.subtitles {
            let lines = Self.lines(of: subtitle)
            guard !lines.isEmpty else { continue }   // PAC has no blank subtitle unless asked

            // 00 nn nn 60 — the header carries the first one.
            out.append(0x00)
            out.append(UInt8(number & 0xFF))
            out.append(UInt8((number >> 8) & 0xFF))
            out.append(PAC.marker)
            number += 1

            func at(_ tc: Timecode) -> Timecode {
                tc.frameRate == frameRate ? tc : tc.converted(to: frameRate)
            }
            out.append(contentsOf: PAC.encodeTime(at(subtitle.startTime)))
            out.append(contentsOf: PAC.encodeTime(at(subtitle.endTime)))

            let alignment = PAC.alignmentCode(for: subtitle.alignment)
            var body: [UInt8] = [UInt8(row(for: subtitle, lineCount: lines.count))]
            for line in lines {
                body.append(PAC.lineStart)
                body.append(alignment)
                body.append(PAC.lineAttribute)
                body.append(contentsOf: line)
            }
            let length = UInt16(clamping: body.count)
            out.append(UInt8(length & 0xFF))
            out.append(UInt8(length >> 8))
            out.append(contentsOf: body)
        }

        guard number > 0 else {
            throw FormatError.invalidData("No subtitle with text to export")
        }

        out.append(PAC.fill)
        out.append(contentsOf: [UInt8](repeating: 0, count: 11))
        out.append(contentsOf: [0x11, 0x00])
        out.append(contentsOf: Array("dummy end of file".utf8))
        return Data(out)
    }

    /// The cue's lines, encoded. Lines are the text blocks' own line breaks
    /// and the breaks between blocks.
    static func lines(of subtitle: Subtitle) -> [[UInt8]] {
        var lines: [[(text: String, italic: Bool)]] = [[]]
        for (k, block) in subtitle.textBlocks.enumerated() {
            if k > 0 { lines.append([]) }
            for segment in block.segments {
                let italic = segment.style.contains(.italic)
                let parts = segment.text.components(separatedBy: "\n")
                for (n, part) in parts.enumerated() {
                    if n > 0 { lines.append([]) }
                    if !part.isEmpty { lines[lines.count - 1].append((part, italic)) }
                }
            }
        }
        return lines
            .map(encodeLine)
            .filter { !$0.isEmpty }
    }

    /// One line with its italic switches. A wholly italic line is `<text`, the
    /// end of the line closing it. A run inside a line is `<run>`, each
    /// switch taking the place of the space beside it — the switches take a
    /// cell on screen, so keeping both would show double spaces.
    static func encodeLine(_ runs: [(text: String, italic: Bool)]) -> [UInt8] {
        // A run of spaces carries no style worth a switch.
        var merged: [(text: String, italic: Bool)] = []
        for run in runs {
            let italic = run.italic && !run.text.allSatisfy({ $0 == " " })
            if let last = merged.last, last.italic == italic {
                merged[merged.count - 1].text += run.text
            } else {
                merged.append((run.text, italic))
            }
        }
        // Trim the line's ends.
        while let first = merged.first, first.text.hasPrefix(" ") {
            merged[0].text = String(first.text.drop(while: { $0 == " " }))
            if merged[0].text.isEmpty { merged.removeFirst() }
        }
        while let last = merged.last, last.text.hasSuffix(" ") {
            var t = last.text
            while t.hasSuffix(" ") { t.removeLast() }
            if t.isEmpty { merged.removeLast() } else { merged[merged.count - 1].text = t }
        }
        guard !merged.isEmpty else { return [] }

        if merged.count == 1, merged[0].italic {
            let text = PAC.encodeLatin(merged[0].text)
            return text.isEmpty ? [] : [PAC.italicOn] + text
        }

        var out: [UInt8] = []
        for (k, run) in merged.enumerated() {
            var text = run.text
            if run.italic {
                // `<` replaces the space before it, `>` the space after.
                while out.last == 0x20 { out.removeLast() }
                text = String(text.drop(while: { $0 == " " }))
                while text.hasSuffix(" ") { text.removeLast() }
                out.append(PAC.italicOn)
                out.append(contentsOf: PAC.encodeLatin(text))
                if k < merged.count - 1 { out.append(PAC.italicOff) }
            } else {
                if k > 0 { text = String(text.drop(while: { $0 == " " })) }
                out.append(contentsOf: PAC.encodeLatin(text))
            }
        }
        // A line can encode to nothing but switches when its text is all
        // characters the page lacks.
        return out.contains(where: { $0 != PAC.italicOn && $0 != PAC.italicOff }) ? out : []
    }

    /// The display row the cue's first line goes on.
    static func row(for subtitle: Subtitle, lineCount: Int) -> Int {
        let bottom = max(0, PAC.rows - lineCount)
        guard subtitle.useCustomPosition else { return bottom }
        let row: Int
        switch subtitle.verticalPosition {
        case .safeArea(.bottom):  row = bottom
        case .safeArea(.top):     row = PAC.topRow
        case .safeArea(.center):  row = PAC.middleRow
        case .row(let r):         row = Int((Double(r - 1) / 2).rounded())
        case .lineShift(let s):   row = bottom - s
        case .percentage(let p):  row = p >= 66 ? PAC.topRow : (p >= 33 ? PAC.middleRow : bottom)
        }
        return max(0, min(bottom, row))
    }
}
