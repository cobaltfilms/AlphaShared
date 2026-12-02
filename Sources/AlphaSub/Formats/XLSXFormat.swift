import Foundation
import AlphaSubCore
import Compression

// MARK: - XLSX Importer

/// Microsoft Excel XLSX subtitle format importer.
/// Reads columns: Number, Timecode In, Timecode Out, Text (with &lt;i&gt; italic markers).
public struct XLSXImporter: FormatImporter {
    public static let formatID = FormatID.xlsx
    public static let formatName = String(localized: "Microsoft Excel (.xlsx)")
    public static let fileExtensions = ["xlsx"]

    public static func canImport(_ data: Data) -> Bool {
        guard data.count > 4 else { return false }
        return data[0] == 0x50 && data[1] == 0x4B && data[2] == 0x03
    }

    public static func `import`(_ data: Data, options: ImportOptions? = nil) throws -> [Track] {
        let opts = options ?? ImportOptions()
        let frameRate = opts.targetFrameRate ?? .fps25

        let entries = ZIPReader.read(data: data, only: ["xl/sharedStrings.xml", "xl/worksheets/sheet1.xml"])
        guard !entries.isEmpty else {
            throw FormatError.invalidData("Cannot open XLSX archive")
        }

        var sharedStrings: [String] = []
        if let ssData = entries["xl/sharedStrings.xml"] {
            sharedStrings = try parseSharedStrings(ssData)
        }

        guard let sheetData = entries["xl/worksheets/sheet1.xml"] else {
            throw FormatError.invalidData("No sheet1 found in XLSX")
        }

        let rows = try parseSheetRows(sheetData, sharedStrings: sharedStrings)
        guard rows.count > 1 else {
            throw FormatError.invalidData("XLSX has no data rows")
        }

        // Rows are sparse — column → value — so a cell at column XFD costs
        // one entry, not sixteen thousand (a 107 KB sheet of such rows was
        // 1 GB as arrays, L-1). `width` is what the array's count was.
        func width(_ row: [Int: String]) -> Int { (row.keys.max() ?? -1) + 1 }
        let headerRow = rows[0]
        let headerWidth = width(headerRow)
        let header = headerRow.mapValues { $0.lowercased().trimmingCharacters(in: .whitespaces) }
        let inCol: Int? = colIndex(for: ["timecode_in", "timecode in", "tc_in", "tc in", "in", "start", "begin"], in: header)
            ?? (headerWidth >= 2 ? 1 : nil)
        let outCol: Int? = colIndex(for: ["timecode_out", "timecode out", "tc_out", "tc out", "out", "end"], in: header)
            ?? (headerWidth >= 3 ? 2 : nil)
        let textCol: Int? = colIndex(for: ["text", "subtitle", "caption", "content", "dialogue"], in: header)
            ?? (headerWidth >= 4 ? 3 : (headerWidth >= 3 ? 2 : 1))

        var subtitles: [Subtitle] = []
        for row in rows.dropFirst() {
            let maxCol = [inCol, outCol, textCol].compactMap { $0 }.max() ?? -1
            guard width(row) > maxCol else { continue }
            guard let i = inCol, let o = outCol, let t = textCol else { continue }
            let inStr = row[i] ?? ""
            let outStr = row[o] ?? ""
            let textStr = row[t] ?? ""
            guard !inStr.isEmpty, !outStr.isEmpty else { continue }
            guard let startTC = parseTimecode(inStr, frameRate: frameRate),
                  let endTC = parseTimecode(outStr, frameRate: frameRate) else { continue }

            let segments = parseText(textStr)
            guard !segments.isEmpty else { continue }
            subtitles.append(Subtitle(
                startTime: startTC,
                endTime: endTC,
                textBlocks: [TextBlock(segments: segments)]
            ))
        }

        return [Track(
            name: opts.defaultLanguage?.rawValue ?? "XLSX Import",
            language: opts.defaultLanguage ?? LanguageCode(""),
            subtitles: subtitles,
            formatOrigin: "xlsx"
        )]
    }

    /// The leftmost column whose header is one of `names`, in their order.
    private static func colIndex(for names: [String], in header: [Int: String]) -> Int? {
        for name in names {
            if let idx = header.filter({ $0.value == name }).keys.min() { return idx }
        }
        return nil
    }

    private static func parseTimecode(_ str: String, frameRate: FrameRate) -> Timecode? {
        let s = str.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return nil }

        if s.contains(",") {
            let parts = s.components(separatedBy: ",")
            guard parts.count >= 2 else { return nil }
            let timePart = parts[0].trimmingCharacters(in: .whitespaces)
            let msPart = parts[1].trimmingCharacters(in: .whitespaces)
            let timeComps = timePart.components(separatedBy: ":")
            guard timeComps.count >= 3,
                  let h = Int(timeComps[0]),
                  let m = Int(timeComps[1]),
                  let sec = Int(timeComps[2]),
                  let ms = Int(msPart.prefix(3))
            else { return nil }
            return Timecode.fromSeconds(Timecode.clockSeconds(h: h, m: m, s: sec) + Double(ms) / 1000.0, frameRate: frameRate, rounding: .nearest)
        }

        if s.contains(":") {
            let parts = s.components(separatedBy: ":")
            if parts.count == 4 {
                guard let h = Int(parts[0]), let m = Int(parts[1]),
                      let sec = Int(parts[2]), let f = Int(parts[3])
                else { return nil }
                return Timecode(h: h, m: m, s: sec, f: f, frameRate: frameRate)
            }
            if parts.count == 3 {
                guard let h = Int(parts[0]), let m = Int(parts[1]),
                      let secFrac = Double(parts[2])
                else { return nil }
                return Timecode.fromSeconds(Timecode.clockSeconds(h: h, m: m, s: 0) + secFrac, frameRate: frameRate, rounding: .nearest)
            }
        }

        if let secs = Double(s) {
            return Timecode.fromSeconds(secs, frameRate: frameRate, rounding: .nearest)
        }
        return nil
    }

    private static func parseText(_ input: String) -> [TextSegment] {
        let trimmed: String = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var segments: [TextSegment] = []
        let nsTrimmed = trimmed as NSString

        // `<i>…</i>` runs, found the way the lazy pattern `<i>(.*?)</i>`
        // found them but in one pass: the pattern scanned to the end of the
        // cell from every unclosed `<i>`, minutes for one long cell (L-1).
        // An opener with no closer after it ends the search.
        var matches: [(range: NSRange, inner: NSRange)] = []
        var position = 0
        while position < nsTrimmed.length {
            let open = nsTrimmed.range(of: "<i>", options: .literal,
                                       range: NSRange(location: position, length: nsTrimmed.length - position))
            guard open.location != NSNotFound else { break }
            let innerStart = open.location + open.length
            let close = nsTrimmed.range(of: "</i>", options: .literal,
                                        range: NSRange(location: innerStart, length: nsTrimmed.length - innerStart))
            guard close.location != NSNotFound else { break }
            matches.append((NSRange(location: open.location, length: close.location + close.length - open.location),
                            NSRange(location: innerStart, length: close.location - innerStart)))
            position = close.location + close.length
        }

        if matches.isEmpty {
            return [TextSegment(text: trimmed, style: [])]
        }

        var lastEnd: Int = 0
        for match in matches {
            let beforeEnd = match.range.location
            if lastEnd < beforeEnd {
                let beforeText = nsTrimmed.substring(with: NSRange(location: lastEnd, length: beforeEnd - lastEnd))
                    .trimmingCharacters(in: .whitespaces)
                if !beforeText.isEmpty {
                    segments.append(TextSegment(text: beforeText, style: []))
                }
            }
            let italicText = nsTrimmed.substring(with: match.inner)
                .trimmingCharacters(in: .whitespaces)
            if !italicText.isEmpty {
                segments.append(TextSegment(text: italicText, style: [.italic]))
            }
            lastEnd = match.range.location + match.range.length
        }

        if lastEnd < nsTrimmed.length {
            let remaining = nsTrimmed.substring(from: lastEnd)
                .trimmingCharacters(in: .whitespaces)
            if !remaining.isEmpty {
                segments.append(TextSegment(text: remaining, style: []))
            }
        }

        return segments.isEmpty ? [TextSegment(text: trimmed, style: [])] : segments
    }

    // Both parts are read with a streaming parser rather than patterns. The
    // patterns read `t="s"` only when it came first among a cell's
    // attributes — the app's own export writes it after `r` — took each rich
    // text run for a string of its own, and left `&lt;i&gt;` escaped, so the
    // importer never read back what the exporter wrote. Linear in the input
    // whatever it holds; DTDs are refused first, as for every untrusted XML.

    private static func parseSharedStrings(_ xml: Data) throws -> [String] {
        let reader = SharedStringsReader()
        try run(reader, on: xml)
        return reader.strings
    }

    private static func parseSheetRows(_ xml: Data, sharedStrings: [String]) throws -> [[Int: String]] {
        let reader = SheetReader(sharedStrings: sharedStrings)
        do {
            try run(reader, on: xml)
        } catch where reader.overBudget {
            throw FormatError.invalidData("The XLSX sheet has more than \(maxCells) cells")
        }
        // The rows that exist, in order. `1...maxRow` trapped on a sheet
        // whose only row was A0 and walked a billion empty rows for one
        // numbered 1 000 000 000 (L-1).
        return reader.cellsByRow.keys.sorted().compactMap { reader.cellsByRow[$0] }
    }

    /// The most cells one sheet may hold: two hundred and fifty thousand
    /// four-column subtitles.
    static let maxCells = 1_000_000

    private static func run(_ delegate: XMLParserDelegate, on xml: Data) throws {
        try UntrustedXML.check(xml)
        let parser = XMLParser(data: xml)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else {
            throw FormatError.invalidData("Cannot read the XLSX sheet: \(parser.parserError?.localizedDescription ?? "malformed XML")")
        }
    }

    /// `<si>` items in order; an item's text is all its `<t>` runs, except
    /// the phonetic guides (`<rPh>`) Excel stores beside East Asian text.
    private final class SharedStringsReader: NSObject, XMLParserDelegate {
        var strings: [String] = []
        private var current: String?
        private var inText = false
        private var phonetic = 0

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            switch name {
            case "si": current = ""
            case "rPh": phonetic += 1
            case "t": inText = current != nil && phonetic == 0
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inText { current? += string }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch name {
            case "si":
                strings.append(current ?? "")
                current = nil
            case "rPh": phonetic = max(0, phonetic - 1)
            case "t": inText = false
            default: break
            }
        }
    }

    /// Cell values by row: a shared string, an inline string or the raw value.
    private final class SheetReader: NSObject, XMLParserDelegate {
        let sharedStrings: [String]
        var cellsByRow: [Int: [Int: String]] = [:]
        private(set) var overBudget = false
        private var cells = 0
        private var cell: (row: Int, col: Int, type: String)?
        private var text = ""
        private var inValue = false

        init(sharedStrings: [String]) { self.sharedStrings = sharedStrings }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            switch name {
            case "c":
                cell = nil
                text = ""
                // Excel stops at column XFD and row 1 048 576. A cell named
                // past either is not one this importer reads — and a row
                // array as wide as "ZZZZZZZZ" was a multi-gigabyte allocation
                // (L-1).
                guard let ref = attributes["r"],
                      let split = ref.firstIndex(where: { $0.isNumber }),
                      let row = Int(ref[split...]), row >= 1, row <= maxRows,
                      let col = columnLetterToIndex(String(ref[..<split])), col >= 0
                else { return }
                cell = (row, col, attributes["t"] ?? "")
            case "v", "t":
                inValue = cell != nil
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inValue { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch name {
            case "v", "t":
                inValue = false
            case "c":
                guard let c = cell else { return }
                let value: String
                if c.type == "s", let idx = Int(text.trimmingCharacters(in: .whitespaces)),
                   idx >= 0, idx < sharedStrings.count {
                    value = sharedStrings[idx]
                } else {
                    value = text
                }
                cellsByRow[c.row, default: [:]][c.col] = value
                cell = nil
                cells += 1
                if cells > XLSXImporter.maxCells {
                    overBudget = true
                    parser.abortParsing()
                }
            default: break
            }
        }
    }

    /// Excel's last row and column (XFD).
    static let maxRows = 1_048_576
    static let maxColumns = 16_384

    /// "A" → 0, "AB" → 27; nil past Excel's last column, before the sum can
    /// overflow (fifteen letters did, L-1).
    static func columnLetterToIndex(_ letters: String) -> Int? {
        var result = 0
        for char in letters.uppercased() {
            if let val = char.asciiValue, val >= 65 {
                result = result * 26 + Int(val - 64)
                if result > maxColumns { return nil }
            }
        }
        return result - 1
    }
}

// MARK: - XLSX Exporter

/// Microsoft Excel XLSX subtitle format exporter.
/// Creates a spreadsheet with columns: Number, Timecode In, Timecode Out, Text.
public struct XLSXExporter: FormatExporter {
    public static let formatID = FormatID.xlsx
    public static let formatName = String(localized: "Microsoft Excel (.xlsx)")
    public static let fileExtension = "xlsx"

    public static func export(_ tracks: [Track], options: ExportOptions? = nil) throws -> Data {
        guard let track = tracks.first else {
            throw FormatError.invalidData("No tracks to export")
        }

        var rows: [[String]] = [
            ["Number", "Timecode In", "Timecode Out", "Text"]
        ]

        for (index, sub) in track.subtitles.enumerated() {
            let inTC = formatTime(sub.startTime)
            let outTC = formatTime(sub.endTime)
            let text = formatText(sub.textBlocks)
            rows.append(["\(index + 1)", inTC, outTC, text])
        }

        return try buildXLSX(rows: rows)
    }

    private static func formatTime(_ tc: Timecode) -> String {
        let (h, m, s, _) = tc.components
        let ms = tc.milliseconds % 1000
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
    }

    private static func formatText(_ blocks: [TextBlock]) -> String {
        return blocks.map { block in
            block.segments.map { segment in
                if segment.style.contains(.italic) {
                    return "<i>\(segment.text)</i>"
                }
                return segment.text
            }.joined()
        }.joined(separator: "\n")
    }

    private static func buildXLSX(rows: [[String]]) throws -> Data {
        var sharedStrings: [String] = []
        var sharedIndex: [String: Int] = [:]

        func getOrCreateIndex(_ str: String) -> Int {
            if let idx = sharedIndex[str] { return idx }
            let idx = sharedStrings.count
            sharedStrings.append(str)
            sharedIndex[str] = idx
            return idx
        }

        var sheetXML = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        sheetXML += "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
        sheetXML += "<sheetData>"

        for (rowIdx, row) in rows.enumerated() {
            sheetXML += "<row r=\"\(rowIdx + 1)\">"
            for (colIdx, cell) in row.enumerated() {
                let colLetter = columnIndexToLetter(colIdx)
                let cellRef = "\(colLetter)\(rowIdx + 1)"
                if let _ = Int(cell) {
                    sheetXML += "<c r=\"\(cellRef)\"><v>\(cell)</v></c>"
                } else {
                    let idx = getOrCreateIndex(cell)
                    sheetXML += "<c r=\"\(cellRef)\" t=\"s\"><v>\(idx)</v></c>"
                }
            }
            sheetXML += "</row>"
        }
        sheetXML += "</sheetData></worksheet>"

        var ssXML = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        ssXML += "<sst xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" count=\"\(sharedStrings.count)\" uniqueCount=\"\(sharedStrings.count)\">"
        for str in sharedStrings {
            let escaped = str
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            ssXML += "<si><t>\(escaped)</t></si>"
        }
        ssXML += "</sst>"

        let contentTypes = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/><Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/><Override PartName=\"/xl/sharedStrings.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml\"/><Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/></Types>"

        let rels = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"

        let workbook = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets><sheet name=\"Subtitles\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>"

        let wbRels = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet1.xml\"/><Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings\" Target=\"sharedStrings.xml\"/><Relationship Id=\"rId3\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/></Relationships>"

        let styles = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><styleSheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><fonts count=\"2\"><font><sz val=\"11\"/></font><font><sz val=\"11\"/><i/></font></fonts><fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills><borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs><cellXfs count=\"2\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/><xf numFmtId=\"0\" fontId=\"1\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyFont=\"1\"/></cellXfs></styleSheet>"

        let entries: [(String, Data)] = [
            ("[Content_Types].xml", contentTypes.data(using: .utf8)!),
            ("_rels/.rels", rels.data(using: .utf8)!),
            ("xl/workbook.xml", workbook.data(using: .utf8)!),
            ("xl/_rels/workbook.xml.rels", wbRels.data(using: .utf8)!),
            ("xl/worksheets/sheet1.xml", sheetXML.data(using: .utf8)!),
            ("xl/sharedStrings.xml", ssXML.data(using: .utf8)!),
            ("xl/styles.xml", styles.data(using: .utf8)!),
        ]

        return try ZIPWriter.write(entries)
    }

    private static func columnIndexToLetter(_ index: Int) -> String {
        var result = ""
        var n = index
        repeat {
            result = String(UnicodeScalar(65 + (n % 26))!) + result
            n = (n / 26) - 1
        } while n >= 0
        return result
    }
}

// MARK: - Minimal ZIP Writer

/// Minimal ZIP archive writer using stored (no compression) entries.
/// Sufficient for XLSX/DOCX which are just ZIP containers of XML files.
enum ZIPWriter {
    static func write(_ entries: [(String, Data)]) throws -> Data {
        var out = Data()
        var centralEntries: [(offset: UInt32, name: String, size: UInt32, crc: UInt32)] = []

        for (name, data) in entries {
            let nameData = name.data(using: .utf8)!
            let crc = data.crc32
            let size = UInt32(data.count)
            let nameLen = UInt16(nameData.count)
            let localStart = UInt32(out.count)

            // Local file header
            out.append(contentsOf: pack32(0x04034b50)) // signature
            out.append(contentsOf: pack16(20))          // version needed
            out.append(contentsOf: pack16(0))           // flags
            out.append(contentsOf: pack16(0))            // compression: stored
            out.append(contentsOf: pack16(0))           // mod time
            out.append(contentsOf: pack16(0))           // mod date
            out.append(contentsOf: pack32(crc))
            out.append(contentsOf: pack32(size))         // compressed size
            out.append(contentsOf: pack32(size))         // uncompressed size
            out.append(contentsOf: pack16(nameLen))
            out.append(contentsOf: pack16(0))            // extra field len
            out.append(nameData)
            out.append(data)

            centralEntries.append((offset: localStart, name: name, size: size, crc: crc))
        }

        let centralStart = UInt32(out.count)

        for entry in centralEntries {
            let nameData = entry.name.data(using: .utf8)!
            let nameLen = UInt16(nameData.count)

            out.append(contentsOf: pack32(0x02014b50))   // signature
            out.append(contentsOf: pack16(20))            // version made by
            out.append(contentsOf: pack16(20))            // version needed
            out.append(contentsOf: pack16(0))             // flags
            out.append(contentsOf: pack16(0))              // compression: stored
            out.append(contentsOf: pack16(0))              // mod time
            out.append(contentsOf: pack16(0))              // mod date
            out.append(contentsOf: pack32(entry.crc))
            out.append(contentsOf: pack32(entry.size))     // compressed size
            out.append(contentsOf: pack32(entry.size))     // uncompressed size
            out.append(contentsOf: pack16(nameLen))
            out.append(contentsOf: pack16(0))               // extra field len
            out.append(contentsOf: pack16(0))               // file comment len
            out.append(contentsOf: pack16(0))               // disk number
            out.append(contentsOf: pack16(0))               // internal attrs
            out.append(contentsOf: pack32(0))               // external attrs
            out.append(contentsOf: pack32(entry.offset))    // local header offset
            out.append(nameData)
        }

        let centralSize = UInt32(out.count) - centralStart
        let entryCount = UInt16(centralEntries.count)

        // End of central directory
        out.append(contentsOf: pack32(0x06054b50))
        out.append(contentsOf: pack16(0))                 // disk number
        out.append(contentsOf: pack16(0))                 // disk with central dir
        out.append(contentsOf: pack16(entryCount))        // entries on this disk
        out.append(contentsOf: pack16(entryCount))        // total entries
        out.append(contentsOf: pack32(centralSize))        // central dir size
        out.append(contentsOf: pack32(centralStart))       // central dir offset
        out.append(contentsOf: pack16(0))                  // comment len

        return out
    }

    private static func pack16(_ value: UInt16) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)]
    }

    private static func pack32(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)]
    }
}

// MARK: - CRC32

private extension Data {
    var crc32: UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in self {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if crc & 1 != 0 {
                    crc = (crc >> 1) ^ 0xEDB88320
                } else {
                    crc >>= 1
                }
            }
        }
        return crc ^ 0xFFFFFFFF
    }
}

// MARK: - ZIP Reader

/// Minimal ZIP archive reader for stored and deflated entries.
/// Sufficient for XLSX/DOCX files where the central directory is at the end of the file.
enum ZIPReader {
    /// The entries of `data` by name — only those named in `only`, when given.
    ///
    /// Everything read counts against `maxTotalSize`, stored or inflated:
    /// entries may share one compressed stream, and a 33 KB archive whose
    /// entries each inflated to the 256 MB per-entry cap held gigabytes
    /// (security review 2026-12-02, L-1). Reading stops at the budget.
    static func read(data: Data, only names: Set<String>? = nil) -> [String: Data] {
        var entries: [String: Data] = [:]
        guard data.count >= 22 else { return entries }
        let bytes = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func u32(_ i: Int) -> Int {
            Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24
        }

        // The end record is the LAST signature in the file (only a comment,
        // at most 64 KB, may follow it): a stored entry can hold the same
        // four bytes, and the first match was not necessarily the record.
        var eocd = -1
        var i = bytes.count - 22
        while i >= max(0, bytes.count - 22 - 0xFFFF) {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4B, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { return entries }

        let totalEntries = u16(eocd + 10)
        // The directory's OFFSET is at 16; 12 holds its size. Reading the size
        // as the offset found no entry in any real file, the app's own export
        // included.
        var pos = u32(eocd + 16)
        var budget = maxTotalSize
        var seen = Set<String>()

        for _ in 0..<totalEntries {
            guard pos + 46 <= bytes.count,
                  bytes[pos] == 0x50, bytes[pos + 1] == 0x4B, bytes[pos + 2] == 0x01, bytes[pos + 3] == 0x02
            else { break }
            let compMethod = u16(pos + 10)
            let compSize = u32(pos + 20)
            let uncompSize = u32(pos + 24)
            let nameLen = u16(pos + 28)
            let extraLen = u16(pos + 30)
            let commentLen = u16(pos + 32)
            let localHeaderOffset = u32(pos + 42)
            guard pos + 46 + nameLen <= bytes.count else { break }
            let name = String(bytes: bytes[(pos + 46)..<(pos + 46 + nameLen)], encoding: .utf8)
            pos += 46 + nameLen + extraLen + commentLen

            // Each name once: a directory repeating one name 65 535 times,
            // each copy failing to inflate, was read (and its stream copied)
            // 65 535 times — 15 minutes for a 4.8 MB file (L-1).
            guard let name, names?.contains(name) ?? true, seen.insert(name).inserted else { continue }
            // The data follows the LOCAL header, whose own name and extra
            // field lengths may differ from the central directory's.
            let lho = localHeaderOffset
            guard lho + 30 <= bytes.count,
                  bytes[lho] == 0x50, bytes[lho + 1] == 0x4B, bytes[lho + 2] == 0x03, bytes[lho + 3] == 0x04
            else { continue }
            let fileDataStart = lho + 30 + u16(lho + 26) + u16(lho + 28)
            guard fileDataStart + compSize <= bytes.count else { continue }

            // Charged before the work, whether or not it succeeds: the bytes
            // copied, plus the buffer an inflation allocates.
            guard compMethod == 0 || compMethod == 8 else { continue }
            let cost = compSize + (compMethod == 8 ? max(uncompSize, 1024) : 0)
            guard cost <= budget else { break }
            budget -= cost
            let entryData = Data(bytes[fileDataStart..<(fileDataStart + compSize)])
            if compMethod == 0 {
                entries[name] = entryData
            } else if let decompressed = inflateDeflate(entryData, uncompressedSize: uncompSize) {
                entries[name] = decompressed
            }
        }

        return entries
    }

    /// The largest sheet part inflated. The size is the archive's own claim,
    /// and 4 GB of it was an allocation (security review 2026-12-01, L6).
    static let maxInflatedSize = 256 * 1024 * 1024

    /// The most one archive may hand back, all entries together (L-1).
    static let maxTotalSize = 256 * 1024 * 1024

    private static func inflateDeflate(_ data: Data, uncompressedSize: Int) -> Data? {
        guard uncompressedSize >= 0, uncompressedSize <= maxInflatedSize else { return nil }
        let bufferSize = max(uncompressedSize, 1024)
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }

        let resultCount = data.withUnsafeBytes { src -> Int in
            guard let srcBase = src.baseAddress else { return 0 }
            return compression_decode_buffer(
                buffer,
                bufferSize,
                srcBase.assumingMemoryBound(to: UInt8.self),
                data.count,
                nil,
                COMPRESSION_ZLIB
            )
        }

        guard resultCount > 0 else { return nil }
        return Data(bytes: buffer, count: resultCount)
    }
}